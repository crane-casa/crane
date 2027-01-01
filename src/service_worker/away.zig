//! Service workers where each page has a process of its own (GitHub #691, docs/research/a-process-for-each-page.md). The browser's process has the
//! one Manager of the browser context: the registrations, the jobs, the clients, which worker runs. It has no engine. The realms are in the pages'
//! processes, and the workers in one more for each site (html.worker_processes; away_host.zig is the Manager's `Host` that asks for them there). Here
//! are the two ends between them, one pair for each process:
//!
//! - `ServiceWorkerChannel` stands in the process for the Manager's own steps (`Manager.away`). What a realm does is said and not waited for. What the
//!   registry hands to a realm is heard, and is a task of the realm's loop, as in one process.
//! - `ServiceWorkerRelay`, in the browser's, does the process's part with the Manager: a realm there is an environment here, whose `Endpoint` says each
//!   `Delivery` over the channel.
//!
//! A process numbers its environments itself, and gives a new client its id, so that a document is made without a word from the browser. Which service
//! worker controls the client as it begins the process knows as well - from the answer to its navigation's fetch, or from its creator - and says so; the
//! browser hands the realm another one if it is another by then.
//!
//! What a script stands still for, in a service worker alone, is asked and waited for: its registration as its script has run, importScripts().
//!
//! A process that goes takes its clients with it (Handle Service Worker Client Unload), and nothing else: registrations are the browser's.
//!
//! Chrome's ServiceWorkerContextCore is in the browser process, which has a ServiceWorkerClient for each client, whose id it gives itself, and tells the
//! renderer's container its controller (content/browser/service_worker/, third_party/blink/public/mojom/service_worker/service_worker_container.mojom);
//! Firefox's ServiceWorkerManager is in the parent process, each client an actor (dom/serviceworkers/, dom/clients/manager/ClientManagerService.cpp). In
//! WebKit the SWServer is in the networking process, and a web process registers its clients there under identifiers that it made (Source/WebCore/
//! workers/service/server/SWServer.cpp registerServiceWorkerClient; Source/WebKit/WebProcess/Storage/WebSWClientConnection.cpp): the way taken here,
//! for it costs a new document no turn to the browser and back.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ipc = @import("ipc");
const platform = @import("platform");
const runtime = @import("runtime");
const dom = @import("dom");
const html = @import("html");
const fetch = @import("fetch");
const cookiestore = @import("cookiestore");
const messages = @import("away_messages.zig");
const manager_mod = @import("manager.zig");
const registry_mod = @import("registry.zig");
const run_mod = @import("run.zig");
const ServiceWorkerProcesses = @import("away_host.zig").ServiceWorkerProcesses;
const Fetches = @import("away_fetches.zig").Fetches;
const away_fetch = @import("away_fetch.zig");
const Outgoing = away_fetch.Outgoing;
const service_worker_fetch = fetch.internal.service_worker_fetch;
const BodyRelay = service_worker_fetch.BodyRelay;
const Call = service_worker_fetch.Call;
const WireRule = @import("away_routes.zig").WireRule;
const pattern_ops = @import("add_routes.zig").pattern_ops;
const PortLink = dom.port_links.PortLink;
const WireMessage = dom.port_links.WireMessage;
const PortMessage = dom.port_channels.PortMessage;
const functional_event = @import("functional_event.zig");
const FunctionalEvent = functional_event.FunctionalEvent;
const WorkerMessage = manager_mod.WorkerMessage;
const ClientMessage = manager_mod.ClientMessage;
const SharedWorkerRelay = html.shared_workers_away.SharedWorkerRelay;
const Manager = manager_mod.Manager;
const Endpoint = manager_mod.Endpoint;
const Delivery = manager_mod.Delivery;
const DeliveryTask = manager_mod.DeliveryTask;
const WorkerInfo = manager_mod.WorkerInfo;
const RegistrationInfo = manager_mod.RegistrationInfo;
const WindowData = manager_mod.WindowData;
const ReservedClient = manager_mod.ReservedClient;
const Registry = registry_mod.Registry;
const Number = messages.Number;
const ClientId = messages.ClientId;
const Controller = messages.Controller;
const FromProcess = messages.FromProcess;
const ToProcess = messages.ToProcess;
const Question = messages.Question;
const Answer = messages.Answer;

const log = std.log.scoped(.service_worker);

fn lock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexLockUncancelable(mutex);
}

fn unlock(mutex: *std.Io.Mutex) void {
    std.Io.Threaded.mutexUnlock(mutex);
}

// ============================================================================
// The process's end
// ============================================================================

/// The end of a page's process, or of a home: for its Manager, on whatever thread that is asked.
pub const ServiceWorkerChannel = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// The Manager's, of whatever a realm or a worker's thread is given here, or gives. Thread-safe too.
    memory: Allocator,
    /// BORROWED: the process's, both.
    channel: *ipc.Channel,
    ports: *PortLink,
    /// The Browser's, once it has one (`serve`). BORROWED: it is there as long as the channel runs.
    manager: std.atomic.Value(?*Manager) = .init(null),
    /// Whether any page could have a service worker: with no registration in the browser context no fetch is asked about.
    has_registrations: std.atomic.Value(bool) = .init(false),
    /// Whether a service worker has moved any client of the process (`WindowClient.navigate()`).
    navigates_clients: std.atomic.Value(bool) = .init(false),
    mutex: std.Io.Mutex = .init,
    // -- Under `mutex` ---------------------------------------------------------
    environments: std.AutoArrayHashMapUnmanaged(Number, *Here) = .empty,
    /// What the answers to their fetches said of its reserved clients, by their numbers.
    reserved: std.AutoArrayHashMapUnmanaged(Number, Reserved) = .empty,
    /// What controls those of its reserved clients whose owner is another process's, and whose controller they inherit.
    inherited: std.AutoArrayHashMapUnmanaged(Number, Controller) = .empty,
    last: Number = 0,
    /// The threads that stand still in a fetch, and the window data of theirs that a service worker's matchAll() or get() can have meanwhile.
    blocked: std.ArrayListUnmanaged(Manager.BlockedThread) = .empty,
    /// The window data that the browser wants, and has not.
    wanted: std.ArrayListUnmanaged(struct { environment: Number, query: u64, slot: usize }) = .empty,
    // --------------------------------------------------------------------------
    fetches: Fetches,

    const Reserved = struct {
        client_id: ClientId,
        /// OWNED, both.
        storage_key: []u8,
        controller: ?Controller,

        fn deinit(self: *Reserved, allocator: Allocator) void {
            allocator.free(self.storage_key);
            if (self.controller) |*its| its.deinit(allocator);
        }
    };

    /// One of its environments.
    const Here = struct {
        kind: registry_mod.EnvironmentKind,
        client_id: ClientId,
        /// BORROWED, until it is removed.
        endpoint: *Endpoint,
        /// OWNED, both. What controls it is as the browser last said it: its realm hears so in a task of its own.
        storage_key: []u8,
        controller: ?Controller = null,

        fn destroy(self: *Here, allocator: Allocator) void {
            allocator.free(self.storage_key);
            if (self.controller) |*its| its.deinit(allocator);
            allocator.destroy(self);
        }
    };

    /// Before `channel` runs.
    pub fn create(allocator: Allocator, ports: *PortLink, channel: *ipc.Channel) Allocator.Error!*ServiceWorkerChannel {
        const self = try allocator.create(ServiceWorkerChannel);
        self.* = .{ .allocator = allocator, .memory = allocator, .channel = channel, .ports = ports, .fetches = .{ .allocator = allocator, .channel = self } };
        channel.listen(.service_workers, .{ .context = self, .heard = heard });
        return self;
    }

    /// `channel` runs no more, and the Browser has ended.
    pub fn destroy(self: *ServiceWorkerChannel) void {
        self.fetches.deinit();
        for (self.reserved.values()) |*its| its.deinit(self.allocator);
        self.reserved.deinit(self.allocator);
        for (self.inherited.values()) |*its| its.deinit(self.allocator);
        self.inherited.deinit(self.allocator);
        for (self.environments.values()) |here| here.destroy(self.allocator);
        self.environments.deinit(self.allocator);
        for (self.blocked.items) |*thread| thread.deinit(self.memory);
        self.blocked.deinit(self.allocator);
        self.wanted.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    /// `manager`, the Browser's of this process, asks here from now on. Before there is a realm. (Its workers, in a home, have the Browser's cookies.)
    pub fn serve(self: *ServiceWorkerChannel, manager: *Manager, scope: *runtime.BrowserScope) Allocator.Error!void {
        self.memory = manager.allocator;
        manager.away = self;
        manager.scope = scope;
        manager.cookie_jar = try scope.of(cookiestore.CookieJar);
        self.manager.store(manager, .release);
    }

    pub fn tell(self: *ServiceWorkerChannel, said: FromProcess) void {
        // (Nobody hears it: the browser has gone, and this process ends.)
        _ = self.channel.tell(.service_workers, FromProcess, said);
    }

    /// `tell` of what nobody waits for: which clients there are. The browser hears it with the next word, or as the turn of the Browser's thread
    /// ends (Channel.tellInTurn).
    fn tellInTurn(self: *ServiceWorkerChannel, said: FromProcess) void {
        _ = self.channel.tellInTurn(.service_workers, FromProcess, said);
    }

    /// `tell` of a `FromProcess` that is written already.
    pub fn send(self: *ServiceWorkerChannel, bytes: []const u8) void {
        _ = self.channel.send(.service_workers, bytes);
    }

    // ------------------------------------------------------------------
    // The Manager's steps
    // ------------------------------------------------------------------

    fn newNumber(self: *ServiceWorkerChannel) Number {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        self.last += 1;
        return self.last;
    }

    /// `Manager.addEnvironment`.
    pub fn addEnvironment(self: *ServiceWorkerChannel, values: Registry.EnvironmentInit) Allocator.Error!u64 {
        const storage_key = values.storage_key orelse values.origin;
        const number = self.newNumber();
        const client_id = newClientId();
        try self.add(number, values.kind, client_id, @ptrCast(@alignCast(values.endpoint.?)), storage_key, null);
        self.tellInTurn(.{ .environment = .{
            .number = number,
            .client_id = client_id,
            .kind = values.kind,
            .origin = values.origin,
            .storage_key = storage_key,
            .creation_url = values.creation_url,
            .secure_context = values.secure_context,
            .frame_type = values.frame_type,
            .service_worker = values.service_worker_id,
            .created = null,
        } });
        return number;
    }

    /// It is there for what the browser says of it, before that hears of it. `controller` is taken where this succeeds.
    fn add(self: *ServiceWorkerChannel, number: Number, kind: registry_mod.EnvironmentKind, client_id: ClientId, endpoint: *Endpoint, storage_key: []const u8, controller: ?Controller) Allocator.Error!void {
        const here = try self.allocator.create(Here);
        errdefer self.allocator.destroy(here);
        here.* = .{ .kind = kind, .client_id = client_id, .endpoint = endpoint, .storage_key = try self.allocator.dupe(u8, storage_key), .controller = controller };
        errdefer self.allocator.free(here.storage_key);
        lock(&self.mutex);
        defer unlock(&self.mutex);
        try self.environments.putNoClobber(self.allocator, number, here);
    }

    fn newClientId() ClientId {
        var bytes: [16]u8 = undefined;
        platform.fillRandom(&bytes);
        return registry_mod.uuidOf(bytes);
    }

    /// `Manager.removeEnvironment`.
    pub fn removeEnvironment(self: *ServiceWorkerChannel, number: Number) void {
        const here = here: {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            break :here (self.environments.fetchSwapRemove(number) orelse return).value;
        };
        here.destroy(self.allocator);
        self.tellInTurn(.{ .left = number });
    }

    pub fn environmentCached(self: *ServiceWorkerChannel, number: Number, cached: bool) void {
        self.tellInTurn(.{ .cached = .{ .environment = number, .cached = cached } });
    }

    pub fn environmentMadeContainer(self: *ServiceWorkerChannel, number: Number) void {
        self.tellInTurn(.{ .made_container = number });
    }

    pub fn environmentFocused(self: *ServiceWorkerChannel, number: Number, at_ns: u64) void {
        self.tellInTurn(.{ .focused = .{ .environment = number, .at_ns = at_ns } });
    }

    /// `Manager.endpointOfId`.
    pub fn endpointOf(self: *ServiceWorkerChannel, number: Number) ?*Endpoint {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const here = self.environments.get(number) orelse return null;
        return here.endpoint;
    }

    /// `Manager.endpointOf`.
    pub fn endpointOfRealm(self: *ServiceWorkerChannel, realm: *const anyopaque) ?*Endpoint {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        for (self.environments.values()) |here| if (here.endpoint.realm == realm) return here.endpoint;
        return null;
    }

    /// The client whose realm is `realm`, if a service worker controls it (`Manager.routeForRealm`).
    pub fn controlledOfRealm(self: *ServiceWorkerChannel, realm: *const anyopaque) ?Number {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        for (self.environments.keys(), self.environments.values()) |number, here| {
            if (here.endpoint.realm == realm) return if (here.controller == null) null else number;
        }
        return null;
    }

    pub fn clientIdOf(self: *ServiceWorkerChannel, number: Number) ?ClientId {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const here = self.environments.get(number) orelse return null;
        return here.client_id;
    }

    /// `Manager.deliverLater`: what this process found itself. Taken.
    pub fn deliverLater(self: *ServiceWorkerChannel, manager: *Manager, number: Number, delivery: Delivery) void {
        var owned = delivery;
        const sink = sink: {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            const here = self.environments.get(number) orelse break :sink null;
            break :sink here.endpoint.sink.?.retain();
        } orelse return owned.deinit(self.memory);
        defer sink.release();
        DeliveryTask.post(manager, number, sink, owned, .dom_manipulation, 0);
    }

    // -- Clients at their creation

    /// `Manager.reserveClient`. The caller has set what it was given. `owner`: `Manager.reserveFor`'s.
    pub fn reserve(self: *ServiceWorkerChannel, reserved: *ReservedClient, owner: ?*const messages.OwnerFacts) void {
        reserved.number = self.newNumber();
        if (owner) |its| if (its.controller) |*controller| self.noteInherited(reserved.number, controller) catch {
            // (It begins without, and hears of it from the browser.)
        };
        self.tellInTurn(.{ .reserve = .{
            .number = reserved.number,
            .kind = reserved.kind,
            .creator = reserved.creator,
            .creator_client = if (owner) |its| its.client_id else null,
            .inherited_worker = reserved.inherited_worker,
            .nested_key = reserved.storage_key,
            .top_level_key = reserved.top_level_storage_key,
        } });
    }

    fn noteInherited(self: *ServiceWorkerChannel, number: Number, controller: *const Controller) Allocator.Error!void {
        var own = try controller.clone(self.allocator);
        errdefer own.deinit(self.allocator);
        lock(&self.mutex);
        defer unlock(&self.mutex);
        try self.inherited.put(self.allocator, number, own);
    }

    fn takeInherited(self: *ServiceWorkerChannel, number: Number) ?Controller {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return (self.inherited.fetchSwapRemove(number) orelse return null).value;
    }

    /// `Manager.ownerFacts`. OWNED.
    pub fn ownerFacts(self: *ServiceWorkerChannel, allocator: Allocator, number: Number, inherited_worker: u64, storage_key: ?[]const u8) Allocator.Error!?[]u8 {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const here = self.environments.get(number) orelse return null;
        const controller: ?Controller = if (here.controller) |its| (if (inherited_worker != 0 and its.worker.id == inherited_worker) its else null) else null;
        return try ipc.wire.encode(allocator, messages.OwnerFacts, .{ .client_id = here.client_id, .storage_key = storage_key, .controller = controller });
    }

    /// `Manager.releaseReserved`.
    pub fn releaseReserved(self: *ServiceWorkerChannel, reserved: *const ReservedClient) void {
        var heard_of = self.takeReserved(reserved.number);
        if (heard_of) |*its| its.deinit(self.allocator);
        var inherited = self.takeInherited(reserved.number);
        if (inherited) |*its| its.deinit(self.allocator);
        self.tellInTurn(.{ .unreserve = reserved.number });
    }

    /// What an answer to its fetch says of the reserved client `number`.
    pub fn noteReserved(self: *ServiceWorkerChannel, number: Number, said: *const messages.ReservedFacts) Allocator.Error!void {
        const storage_key = try self.allocator.dupe(u8, said.storage_key);
        errdefer self.allocator.free(storage_key);
        var controller: ?Controller = if (said.controller) |*its| try its.clone(self.allocator) else null;
        errdefer if (controller) |*its| its.deinit(self.allocator);
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const place = try self.reserved.getOrPut(self.allocator, number);
        if (place.found_existing) place.value_ptr.deinit(self.allocator);
        place.value_ptr.* = .{ .client_id = said.client_id, .storage_key = storage_key, .controller = controller };
    }

    fn takeReserved(self: *ServiceWorkerChannel, number: Number) ?Reserved {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        return (self.reserved.fetchSwapRemove(number) orelse return null).value;
    }

    /// `Manager.createClientControlled`: the client is there, controlled as this process has heard it, and the browser hears of it.
    pub fn createClient(self: *ServiceWorkerChannel, values: Manager.ClientValues) Allocator.Error!Manager.CreatedClient {
        const storage_key = values.storage_key orelse values.origin;
        const number = self.newNumber();
        // The one that was reserved, if a service worker's registration matched its fetch and it is what it was reserved for.
        var reserved = if (values.reserved) |its| self.takeReserved(its.number) else null;
        defer if (reserved) |*its| its.deinit(self.allocator);
        var inherited = if (values.reserved) |its| self.takeInherited(its.number) else null;
        defer if (inherited) |*its| its.deinit(self.allocator);
        const is_reserved = if (reserved) |*its| std.mem.eql(u8, its.storage_key, storage_key) else false;
        const client_id = if (is_reserved) reserved.?.client_id else newClientId();
        // One for its realm, and one for whoever inherits it here.
        var shown: ?WorkerInfo = null;
        errdefer if (shown) |*its| its.deinit(self.memory);
        {
            var begins: ?Controller = if (is_reserved) begins: {
                defer reserved.?.controller = null;
                break :begins reserved.?.controller;
            } else if (inherited) |its| begins: {
                inherited = null;
                break :begins its;
            } else try self.controllerAtCreation(&values, storage_key);
            errdefer if (begins) |*its| its.deinit(self.allocator);
            if (begins) |*its| shown = try its.worker.clone(self.memory);
            try self.add(number, values.kind, client_id, values.endpoint, storage_key, begins);
        }
        self.tellInTurn(.{ .environment = .{
            .number = number,
            .client_id = client_id,
            .kind = values.kind,
            .origin = values.origin,
            .storage_key = storage_key,
            .creation_url = values.creation_url,
            .secure_context = values.secure_context,
            .frame_type = values.frame_type,
            .service_worker = 0,
            .created = .{
                .reserved = if (values.reserved) |its| its.number else 0,
                .creator = values.creator,
                .navigable = @intCast(values.navigable),
                .controller = if (shown) |its| its.id else 0,
            },
        } });
        return .{ .id = number, .controller = shown };
    }

    /// What `Manager.createClientControlled` finds for a client that no fetch went through HTTP for: its creator's, or the worker's owner's. OWNED.
    fn controllerAtCreation(self: *ServiceWorkerChannel, values: *const Manager.ClientValues, storage_key: []const u8) Allocator.Error!?Controller {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const from: Number, const worker: u64 = if (values.reserved) |reserved| .{ reserved.creator, reserved.inherited_worker } else .{ values.creator, 0 };
        if (values.reserved != null and worker == 0) return null;
        const creator = self.environments.get(from) orelse return null;
        const controller = &(creator.controller orelse return null);
        if (values.reserved == null and !std.mem.eql(u8, creator.storage_key, storage_key)) return null;
        if (worker != 0 and controller.worker.id != worker) return null;
        return try controller.clone(self.allocator);
    }

    /// `Manager.controllerOfSameOrigin`.
    pub fn controllerOfSameOrigin(self: *ServiceWorkerChannel, number: Number, origin: []const u8) u64 {
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const here = self.environments.get(number) orelse return 0;
        if (!std.mem.eql(u8, registry_mod.storageKeyOrigin(here.storage_key), origin)) return 0;
        return if (here.controller) |*its| its.worker.id else 0;
    }

    /// Whether the browser is asked for what the client `number` fetches (Handle Fetch steps 10 to 13, Create Fetch Event and Dispatch step 11): it has a
    /// service worker with a listener for that, or with router rules. `kind`: what the client has to be.
    pub fn asksItsWorker(self: *ServiceWorkerChannel, number: Number, kind: ?registry_mod.EnvironmentKind) bool {
        const is_stale = is_stale: {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            const here = self.environments.get(number) orelse return false;
            if (kind) |its| if (here.kind != its) return false;
            const controller = &(here.controller orelse return false);
            if (controller.is_asked) return true;
            // 11.1: a registration that is stale is updated all the same. (The browser looks when that was; once is enough.)
            if (platform.wallMillis() <= controller.stale_at_ms orelse return false) return false;
            controller.stale_at_ms = null;
            break :is_stale true;
        };
        if (is_stale) self.tell(.{ .stale = number });
        return false;
    }

    /// `Manager.navigatedToOpaque`.
    pub fn navigatedToOpaque(self: *ServiceWorkerChannel, navigable: usize) void {
        self.tellInTurn(.{ .opaque_document = navigable });
    }

    // -- What members ask

    /// `Manager.schedule`: a register or an unregister job. Its fetch client is taken.
    pub fn schedule(self: *ServiceWorkerChannel, values: Registry.JobInit) Allocator.Error!void {
        const client = values.client.?;
        try self.sayJob(client.environment, client.promise, client.fetch_client, values.referrer, switch (values.job_type) {
            .register => .{ .register = .{ .scope_url = values.scope_url, .script_url = values.script_url, .worker_type = values.worker_type, .update_via_cache = values.update_via_cache } },
            .unregister => .{ .unregister = .{ .scope_url = values.scope_url } },
            // (`update`; a soft update has no client.)
            .update => @import("invariant").fail(@src(), "an update names its registration"),
        });
    }

    /// `Manager.update`.
    pub fn update(self: *ServiceWorkerChannel, number: Number, registration: u64, promise: u64, fetch_client: ?*anyopaque, referrer: []const u8) Allocator.Error!void {
        try self.sayJob(number, promise, fetch_client, referrer, .{ .update = registration });
    }

    fn sayJob(self: *ServiceWorkerChannel, number: Number, promise: u64, fetch_client: ?*anyopaque, referrer: ?[]const u8, what: @FieldType(messages.NewJob, "what")) Allocator.Error!void {
        const client: ?*run_mod.FetchClient = if (fetch_client) |its| @ptrCast(@alignCast(its)) else null;
        defer if (client) |its| its.destroy();
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        self.tell(.{ .job = .{
            .environment = number,
            .promise = promise,
            .what = what,
            .client = if (client) |its| try .of(arena.allocator(), its) else null,
            .referrer = referrer,
        } });
    }

    pub fn getRegistration(self: *ServiceWorkerChannel, number: Number, url: []const u8, promise: u64) void {
        self.tell(.{ .get_registration = .{ .environment = number, .promise = promise, .url = url } });
    }

    pub fn getRegistrations(self: *ServiceWorkerChannel, number: Number, promise: u64) void {
        self.tell(.{ .get_registrations = .{ .environment = number, .promise = promise } });
    }

    pub fn getReady(self: *ServiceWorkerChannel, number: Number) void {
        self.tell(.{ .get_ready = number });
    }

    pub fn navigationPreload(self: *ServiceWorkerChannel, number: Number, registration: u64, op: Manager.PreloadOp, promise: u64) void {
        self.tell(.{ .navigation_preload = .{ .environment = number, .promise = promise, .registration = registration, .op = op } });
    }

    /// `Manager.cookieSubscriptions`. Taken.
    pub fn cookieSubscriptions(self: *ServiceWorkerChannel, call: *Manager.CookieSubscriptionsCall) void {
        defer call.destroy();
        self.tell(.{ .cookie_subscriptions = .{ .environment = call.environment, .promise = call.promise, .registration = call.registration_id, .op = call.op, .entries = call.entries.items, .failure = call.failure } });
    }

    /// `Manager.postToWorker`. Taken.
    fn postMessage(self: *ServiceWorkerChannel, worker: u64, message: *WorkerMessage) void {
        defer message.destroy();
        var parcel = self.ports.parcel();
        defer parcel.close();
        const wired = pack(&parcel, &message.message) catch return parcel.giveUp();
        self.tell(.{ .post_message = .{
            .worker = worker,
            .from = switch (message.source) {
                .client => |*client| .{ .client = .{ .environment = client.environment, .window = client.window } },
                .service_worker => |*own| .{ .service_worker = own.id },
            },
            .message = wired,
        } });
    }

    /// `Manager.postToClient`. Taken.
    pub fn postToClient(self: *ServiceWorkerChannel, client: u64, worker: u64, message: *ClientMessage) void {
        defer message.destroy();
        var parcel = self.ports.parcel();
        defer parcel.close();
        const wired = pack(&parcel, &message.message) catch return parcel.giveUp();
        self.tell(.{ .post_to_client = .{ .worker = worker, .client = client, .message = wired } });
    }

    pub fn matchAll(self: *ServiceWorkerChannel, number: Number, include_uncontrolled: bool, client_type: Manager.ClientType, promise: u64) void {
        self.tell(.{ .match_all = .{ .environment = number, .promise = promise, .include_uncontrolled = include_uncontrolled, .client_type = client_type } });
    }

    pub fn getClient(self: *ServiceWorkerChannel, number: Number, id: []const u8, promise: u64) void {
        self.tell(.{ .get_client = .{ .environment = number, .promise = promise, .id = id } });
    }

    pub fn navigateClient(self: *ServiceWorkerChannel, number: Number, id: []const u8, url: []const u8, promise: u64) void {
        self.tell(.{ .navigate_client = .{ .environment = number, .promise = promise, .id = id, .url = url } });
    }

    /// `Manager.windowDataFound`. Taken.
    pub fn windowDataFound(self: *ServiceWorkerChannel, number: Number, query: u64, slot: usize, data: ?WindowData) void {
        var said = data;
        defer if (said) |*its| its.deinit(self.memory);
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            const at = for (self.wanted.items, 0..) |its, i| {
                if (its.environment == number and its.query == query and its.slot == slot) break i;
            } else return;
            _ = self.wanted.swapRemove(at);
        }
        self.tell(.{ .window_data = .{ .environment = number, .query = query, .slot = slot, .data = data } });
    }

    pub fn navigateBegins(self: *ServiceWorkerChannel, id: u64) void {
        self.navigates_clients.store(true, .monotonic);
        self.tell(.{ .navigate_begins = id });
    }

    pub fn navigateEnded(self: *ServiceWorkerChannel, id: u64) void {
        self.tell(.{ .navigate_ended = id });
    }

    /// (A page goes to a fragment of its own as often as it likes: nobody waits for that until a service worker has moved a client of the process.)
    pub fn navigateOver(self: *ServiceWorkerChannel, navigable: usize, environment: ?Number) void {
        if (self.navigates_clients.load(.monotonic)) self.tell(.{ .navigate_over = .{ .navigable = navigable, .environment = environment orelse 0 } });
    }

    // -- A service worker's thread, in a home

    /// `Manager.report`. Taken.
    pub fn report(self: *ServiceWorkerChannel, from: Manager.Report) void {
        var owned = from;
        if (ipc.wire.partOf(messages.Reported, owned)) |said| return self.tell(.{ .report = said });
        switch (owned) {
            .skip_waiting => |its| self.tell(.{ .skip_waiting = .{ .environment = its.environment, .promise = its.promise } }),
            .claim => |its| self.tell(.{ .claim = .{ .environment = its.environment, .promise = its.promise } }),
            .window_data_missing => |its| self.windowDataFound(its.environment, its.query, its.slot, null),
            .post_message => |its| self.postMessage(its.worker, its.message),
            .script_fetched => |its| {
                defer owned.deinit();
                var arena: std.heap.ArenaAllocator = .init(self.allocator);
                defer arena.deinit();
                const box: ?*run_mod.PolicyBox = if (its.outcome.policy) |policy| @ptrCast(@alignCast(policy)) else null;
                self.tell(.{ .script_fetched = .{
                    .worker = its.worker,
                    .failure = its.outcome.failure,
                    .detail = its.outcome.detail,
                    .script = if (its.outcome.resources.items.len != 0) its.outcome.resources.items[0] else null,
                    .policy = if (box) |policy| fetch.internal.WirePolicyContainer.of(arena.allocator(), &policy.container) catch return self.channel.close() else null,
                    .checked_network = its.outcome.checked_network,
                } });
            },
            .add_routes => |its| {
                defer owned.deinit();
                var arena: std.heap.ArenaAllocator = .init(self.allocator);
                defer arena.deinit();
                const rules = WireRule.allOf(arena.allocator(), its.rules) catch return self.channel.close();
                self.tell(.{ .add_routes = .{ .environment = its.environment, .promise = its.promise, .rules = rules } });
            },
            else => {
                log.warn("a {s} is not said to the browser's process", .{@tagName(owned)});
                owned.deinit();
            },
        }
    }

    pub fn workerEnded(self: *ServiceWorkerChannel, worker: u64) void {
        self.tell(.{ .ended = worker });
    }

    /// `Manager.addImportedScript` and `addModuleScript`. Taken.
    pub fn addScript(self: *ServiceWorkerChannel, worker: u64, resource: registry_mod.Resource, imported: ?struct { checked_network: bool }) void {
        self.tell(if (imported) |its|
            .{ .imported = .{ .worker = worker, .resource = resource, .checked_network = its.checked_network } }
        else
            .{ .module_script = .{ .worker = worker, .resource = resource } });
        var said = resource;
        said.deinit(self.memory);
    }

    pub fn setDevToolsAttached(self: *ServiceWorkerChannel, worker: u64, attached: bool) void {
        self.tell(.{ .devtools_attached = .{ .worker = worker, .attached = attached } });
    }

    // -- Asked, and waited for

    /// Null: the browser has gone, and this process ends.
    fn ask(self: *ServiceWorkerChannel, question: Question) Allocator.Error!?Answer {
        var writer: ipc.wire.Writer = .init(self.allocator);
        defer writer.deinit();
        try writer.put(Question, question);
        const bytes = self.channel.call(.service_workers, writer.bytes.items, self.allocator) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.Gone, error.Refused => null,
        };
        defer self.allocator.free(bytes);
        return ipc.wire.decodeOwned(bytes, self.memory, Answer) catch |err| switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.Malformed => null,
        };
    }

    /// `Manager.workerInfo`. OWNED (`memory`).
    pub fn workerInfo(self: *ServiceWorkerChannel, worker: u64) Allocator.Error!?WorkerInfo {
        return if (try self.ask(.{ .worker = worker })) |answer| answer.worker else null;
    }

    /// `Manager.registrationOfWorker`. OWNED (`memory`).
    pub fn registrationOfWorker(self: *ServiceWorkerChannel, worker: u64) Allocator.Error!?RegistrationInfo {
        return if (try self.ask(.{ .registration_of_worker = worker })) |answer| answer.registration else null;
    }

    pub fn workerHandlesFetch(self: *ServiceWorkerChannel, worker: u64) bool {
        const answer = self.ask(.{ .handles_fetch = worker }) catch null;
        return if (answer) |its| its.yes else false;
    }

    pub fn importStep(self: *ServiceWorkerChannel, worker: u64, url: []const u8) Allocator.Error!Registry.ImportStep {
        return if (try self.ask(.{ .import = .{ .worker = worker, .url = url } })) |answer| answer.import else .network_error;
    }

    // -- A thread that stands still in a fetch (`Manager.beforeBlockingWait`)

    pub fn beforeBlockingWait(context: *anyopaque, number: u64) void {
        const manager: *Manager = @ptrCast(@alignCast(context));
        const self = manager.away.?;
        var windows: std.ArrayListUnmanaged(Manager.BlockedThread.Window) = .empty;
        defer windows.deinit(self.allocator);
        const sink = sink: {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            const sink = (self.environments.get(number) orelse return).endpoint.sink.?;
            for (self.blocked.items) |*thread| if (thread.sink == sink) {
                thread.depth += 1;
                return;
            };
            for (self.environments.keys(), self.environments.values()) |its, here| {
                if (here.kind == .window and here.endpoint.sink == sink) windows.append(self.allocator, .{ .id = its, .endpoint = here.endpoint }) catch return;
            }
            break :sink sink;
        };
        var thread: Manager.BlockedThread = .of(self.memory, sink, windows.items);
        lock(&self.mutex);
        defer unlock(&self.mutex);
        self.blocked.append(self.allocator, thread) catch return thread.deinit(self.memory);
        // What was wanted of its windows meanwhile.
        var i: usize = self.wanted.items.len;
        while (i > 0) {
            i -= 1;
            const its = self.wanted.items[i];
            const data = thread.dataOf(its.environment) orelse continue;
            _ = self.wanted.swapRemove(i);
            self.tell(.{ .window_data = .{ .environment = its.environment, .query = its.query, .slot = its.slot, .data = data.* } });
        }
    }

    pub fn afterBlockingWait(context: *anyopaque, number: u64) void {
        const manager: *Manager = @ptrCast(@alignCast(context));
        const self = manager.away.?;
        lock(&self.mutex);
        defer unlock(&self.mutex);
        const sink = (self.environments.get(number) orelse return).endpoint.sink.?;
        for (self.blocked.items, 0..) |*thread, i| {
            if (thread.sink != sink) continue;
            thread.depth -= 1;
            if (thread.depth > 0) return;
            thread.deinit(self.memory);
            _ = self.blocked.swapRemove(i);
            return;
        }
    }

    /// The window data of the client `number` are wanted: a task of its realm's loop finds them, unless its thread stands still.
    fn findWindowData(self: *ServiceWorkerChannel, manager: *Manager, number: Number, query: u64, slot: usize) Allocator.Error!void {
        const sink = sink: {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            const data = for (self.blocked.items) |*thread| {
                if (thread.dataOf(number)) |data| break data;
            } else null;
            const here = self.environments.get(number);
            if (data != null or here == null) return self.tell(.{ .window_data = .{ .environment = number, .query = query, .slot = slot, .data = if (data) |its| its.* else null } });
            try self.wanted.append(self.allocator, .{ .environment = number, .query = query, .slot = slot });
            break :sink here.?.endpoint.sink.?.retain();
        };
        defer sink.release();
        try manager_mod.WindowDataTask.post(manager, number, sink, query, slot);
    }

    // ------------------------------------------------------------------
    // Hearing: the channel's thread
    // ------------------------------------------------------------------

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *ServiceWorkerChannel = @ptrCast(@alignCast(context));
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        // (But for the first, nothing comes before there is a page, or a worker is asked for: the Browser is there.)
        const manager: ?*Manager = self.manager.load(.acquire);
        if (try ipc.wire.tagOf(ToProcess, message.bytes) == .hand) {
            const its = (try ipc.wire.decodeOwned(message.bytes, self.memory, ToProcess)).hand;
            return self.hear(manager.?, its.environment, ipc.wire.wholeOf(Delivery, its.what));
        }
        switch (try ipc.wire.decode(message.bytes, arena.allocator(), ToProcess)) {
            .has_registrations => |any| self.has_registrations.store(any, .release),
            .hand => {},
            .client_message => |*its| {
                var source: ?WorkerInfo = if (its.source) |*source| try source.clone(self.memory) else null;
                errdefer if (source) |*own| own.deinit(self.memory);
                const ported = try unpack(self.ports, &its.message);
                errdefer if (ported) |port_message| port_message.destroy();
                const said = try ClientMessage.create(self.memory, ported, its.origin);
                said.source = source;
                self.hear(manager.?, its.environment, .{ .client_message = said });
            },
            .controller => |its| {
                const known: ?Controller = if (its.controller) |*controller| try controller.clone(self.allocator) else null;
                self.controlled(manager.?, its.environment, known);
            },
            .window_data => |its| try self.findWindowData(manager.?, its.environment, its.query, its.slot),
            .start => |*start| try manager.?.startHere(start),
            .terminate => |worker| manager.?.terminateHere(worker),
            .lifecycle => |its| manager.?.giveHere(its.worker, .{ .lifecycle = .{ .event = its.event, .op = its.op } }),
            .message => |*its| {
                const ported = try unpack(self.ports, &its.message);
                errdefer if (ported) |port_message| port_message.destroy();
                var source = try its.source.clone(self.memory);
                errdefer source.deinit(self.memory);
                manager.?.giveHere(its.worker, .{ .message = .{ .message = try .create(self.memory, ported, its.origin, source), .generation = its.generation } });
            },
            .cookie_change => |its| {
                var lists: functional_event.CookieChangeLists = .{};
                errdefer lists.deinit(self.memory);
                lists.changed = try ownItems(self.memory, its.changed);
                lists.deleted = try ownItems(self.memory, its.deleted);
                manager.?.giveHere(its.worker, .{ .functional = .{ .event = try .create(self.memory, its.registration, .{ .cookie_change = lists }), .generation = its.generation } });
            },
            .fetch_answer => |*its| try self.fetches.answered(its.number, if (its.reserved) |*facts| facts else null, &its.answer),
            .fetch_races => |number| self.fetches.races(number),
            .fetch => |*its| try self.fetches.serve(manager.?, its),
            .body => |*its| try self.fetches.heardPiece(manager.?, its),
            .body_taken => |its| self.fetches.heardTaken(its.of, its.bytes),
            .fetch_cancelled => |of| self.fetches.heardCancel(manager.?, of),
        }
    }

    fn ownItems(allocator: Allocator, items: []const messages.CookieItem) Allocator.Error![]cookiestore.CookieListItem {
        const own = try allocator.alloc(cookiestore.CookieListItem, items.len);
        var made: usize = 0;
        errdefer {
            for (own[0..made]) |*item| item.deinit();
            allocator.free(own);
        }
        for (own, items) |*item, its| {
            item.* = try .init(allocator, its.name, its.value);
            item.has_value = its.has_value;
            made += 1;
        }
        return own;
    }

    /// `delivery`, taken, is a task of the environment's realm.
    fn hear(self: *ServiceWorkerChannel, manager: *Manager, number: Number, delivery: Delivery) void {
        var owned = delivery;
        lock(&self.mutex);
        const here = self.environments.get(number) orelse {
            unlock(&self.mutex);
            return owned.deinit(self.memory);
        };
        if (owned == .worker_state) if (here.controller) |*its| {
            if (its.worker.id == owned.worker_state.worker) its.worker.state = owned.worker_state.state;
        };
        const sink = here.endpoint.sink.?.retain();
        unlock(&self.mutex);
        defer sink.release();
        DeliveryTask.post(manager, number, sink, owned, owned.taskSource(), owned.heldBytes());
    }

    /// `controller`, taken, controls the client from now on; null: none does.
    fn controlled(self: *ServiceWorkerChannel, manager: *Manager, number: Number, controller: ?Controller) void {
        var now = controller;
        const shown: ?WorkerInfo = if (now) |*its| its.worker.clone(self.memory) catch {
            its.deinit(self.allocator);
            return self.channel.close();
        } else null;
        var was: ?Controller = null;
        {
            lock(&self.mutex);
            defer unlock(&self.mutex);
            if (self.environments.get(number)) |here| {
                was = here.controller;
                here.controller = now;
                now = null;
            }
        }
        if (was) |*its| its.deinit(self.allocator);
        if (now) |*its| its.deinit(self.allocator);
        self.hear(manager, number, .{ .controller_change = shown });
    }
};

/// A message's port message as the other process has it: `its` is taken, whatever happens. OutOfMemory: `Parcel.giveUp`.
fn pack(parcel: *dom.port_links.Parcel, its: *?*PortMessage) Allocator.Error!?WireMessage {
    const message = its.* orelse return null;
    its.* = null;
    return try parcel.message(message);
}

/// OWNED.
fn unpack(ports: *PortLink, wired: *const ?WireMessage) ipc.wire.Error!?*PortMessage {
    return if (wired.*) |*its| try ports.unpack(its) else null;
}

// ============================================================================
// The browser's end
// ============================================================================

/// The browser's end for one process: on the thread that reads its channel, but where it says so.
pub const ServiceWorkerRelay = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// BORROWED: the browser context's, both, there after every relay.
    manager: *Manager,
    processes: *ServiceWorkerProcesses,
    /// The process's. BORROWED: there as long as its channel runs, and this.
    shared: *SharedWorkerRelay,
    ports: *PortLink,
    channel: *ipc.Channel,
    /// As fetch.network.NetworkRelay's: a tab's next page is another process's to ask for.
    is_left: std.atomic.Value(bool) = .init(false),
    /// The process's environments, by its own numbers for them. (Its realms and its reserved clients have their numbers from one count.)
    environments: std.AutoArrayHashMapUnmanaged(Number, *There) = .empty,
    reserved: std.AutoArrayHashMapUnmanaged(Number, *ReservedClient) = .empty,
    /// The bodies on their way to the process that no worker answered with, but the browser's own cache (`sayCached`), by its numbers for their fetches.
    cached: std.AutoArrayHashMapUnmanaged(u64, *Outgoing) = .empty,

    /// An environment whose realm is in the process: what the registry's has for its endpoint.
    const There = struct {
        endpoint: Endpoint,
        relay: *ServiceWorkerRelay,
        number: Number,
        /// The registry's.
        id: u64 = 0,
        /// OWNED, both.
        origin: []u8,
        storage_key: []u8,

        fn destroy(self: *There, allocator: Allocator) void {
            allocator.free(self.origin);
            allocator.free(self.storage_key);
            allocator.destroy(self);
        }

        /// (`Endpoint.Elsewhere`: any thread, the Manager's lock held.)
        fn deliver(context: *anyopaque, delivery: *Delivery) void {
            const self: *There = @ptrCast(@alignCast(context));
            if (ipc.wire.partOf(messages.Handed, delivery.*)) |what| return self.relay.tell(.{ .hand = .{ .environment = self.number, .what = what } });
            switch (delivery.*) {
                .controller_change => |info| self.relay.tell(.{ .controller = .{ .environment = self.number, .controller = if (info) |its| self.relay.manager.controllerFacts(its) else null } }),
                .client_message => |maybe| {
                    const message = maybe orelse return;
                    var parcel = self.relay.ports.parcel();
                    defer parcel.close();
                    const wired = pack(&parcel, &message.message) catch return parcel.giveUp();
                    self.relay.tell(.{ .client_message = .{ .environment = self.number, .message = wired, .origin = message.origin, .source = message.source } });
                },
                else => log.warn("a {s} is not said to a page's process", .{@tagName(delivery.*)}),
            }
        }

        fn askWindowData(context: *anyopaque, query: u64, slot: usize) void {
            const self: *There = @ptrCast(@alignCast(context));
            self.relay.tell(.{ .window_data = .{ .environment = self.number, .query = query, .slot = slot } });
        }
    };

    /// Before `channel` runs.
    pub fn create(allocator: Allocator, manager: *Manager, processes: *ServiceWorkerProcesses, shared: *SharedWorkerRelay, ports: *PortLink, channel: *ipc.Channel) Allocator.Error!*ServiceWorkerRelay {
        const self = try allocator.create(ServiceWorkerRelay);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .manager = manager, .processes = processes, .shared = shared, .ports = ports, .channel = channel };
        channel.listen(.service_workers, .{ .context = self, .heard = heard });
        try manager.useProcesses(processes, self);
        return self;
    }

    /// Its process has gone: its clients with it.
    pub fn destroy(self: *ServiceWorkerRelay) void {
        self.processes.remove(self);
        for (self.cached.values()) |body| {
            body.cancel();
            body.release();
        }
        self.cached.deinit(self.allocator);
        for (self.environments.values()) |there| {
            self.manager.removeEnvironment(there.id);
            self.manager.windowDataLost(there.id);
            there.destroy(self.allocator);
        }
        self.environments.deinit(self.allocator);
        for (self.reserved.values()) |reserved| self.manager.releaseReserved(reserved);
        self.reserved.deinit(self.allocator);
        self.allocator.destroy(self);
    }

    /// The process's number among those of the browser context.
    pub fn processNumber(self: *const ServiceWorkerRelay) u64 {
        return self.shared.number;
    }

    /// Any thread.
    pub fn tell(self: *ServiceWorkerRelay, said: ToProcess) void {
        _ = self.channel.tell(.service_workers, ToProcess, said);
    }

    /// To a home: fire a message event at `worker` (`Host.post_message`). Any thread. `message` is the caller's still, but for its port message.
    pub fn tellMessage(self: *ServiceWorkerRelay, worker: u64, message: *WorkerMessage, generation: u64) void {
        var parcel = self.ports.parcel();
        defer parcel.close();
        const wired = pack(&parcel, &message.message) catch return parcel.giveUp();
        self.tell(.{ .message = .{ .worker = worker, .generation = generation, .message = wired, .origin = message.origin, .source = message.source } });
    }

    fn strange(what: []const u8) error{Malformed} {
        log.warn("a page's process speaks of {s}", .{what});
        return error.Malformed;
    }

    fn there_(self: *ServiceWorkerRelay, number: Number) error{Malformed}!*There {
        return self.environments.get(number) orelse strange("an environment that it has not");
    }

    /// `worker` runs in this process, which is its home.
    fn checkRunsHere(self: *ServiceWorkerRelay, worker: u64) error{Malformed}!void {
        if (!self.processes.runsIn(worker, self.processNumber())) return strange("a service worker that it does not run");
    }

    /// Any thread: a client ends `worker` (Target.closeTarget), and its process hears so later. A number that is no
    /// worker's of this process is nobody's here: it came from there.
    pub fn closes(self: *ServiceWorkerRelay, worker: u64) void {
        if (self.processes.runsIn(worker, self.processNumber())) self.manager.report(.{ .stopping = .{ .worker = worker } });
    }

    /// The service worker whose global the environment is.
    fn workerOf(self: *ServiceWorkerRelay, number: Number) error{Malformed}!struct { there: *There, worker: u64 } {
        const there = try self.there_(number);
        const worker = self.manager.workerOfEnvironment(there.id) orelse return strange("a service worker that an environment is not");
        return .{ .there = there, .worker = worker };
    }

    fn heard(context: *anyopaque, channel: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *ServiceWorkerRelay = @ptrCast(@alignCast(context));
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        if (message.call) |call| return self.answer(channel, call, try ipc.wire.decode(message.bytes, arena, Question));
        const manager = self.manager;
        switch (try ipc.wire.decode(message.bytes, arena, FromProcess)) {
            .environment => |*its| try self.addEnvironment(its),
            .left => |number| {
                const there = (self.environments.fetchSwapRemove(number) orelse return strange("an environment that it has not")).value;
                manager.removeEnvironment(there.id);
                manager.windowDataLost(there.id);
                there.destroy(self.allocator);
            },
            .cached => |its| manager.environmentCached((try self.there_(its.environment)).id, its.cached),
            .made_container => |number| manager.environmentMadeContainer((try self.there_(number)).id),
            .focused => |its| manager.environmentFocused((try self.there_(its.environment)).id, its.at_ns),
            .reserve => |*its| try self.reserve(its),
            .unreserve => |number| manager.releaseReserved((self.reserved.fetchSwapRemove(number) orelse return strange("a reserved client that it has not")).value),
            .opaque_document => |navigable| manager.navigatedToOpaque(self.navigableOf(navigable)),

            .job => |*its| try self.job(its),
            .get_registration => |its| try manager.getRegistration((try self.there_(its.environment)).id, its.url, its.promise),
            .get_registrations => |its| try manager.getRegistrations((try self.there_(its.environment)).id, its.promise),
            .get_ready => |number| try manager.getReady((try self.there_(number)).id),
            .navigation_preload => |its| manager.navigationPreload((try self.speaksOf(its.environment, its.registration)).id, its.registration, its.op, its.promise),
            .cookie_subscriptions => |*its| {
                const there = try self.speaksOf(its.environment, its.registration);
                const call = try Manager.CookieSubscriptionsCall.create(manager.allocator, its.op, its.registration, there.id, its.promise);
                errdefer call.destroy();
                for (its.entries) |entry| try call.append(entry.name, entry.url);
                call.failure = its.failure;
                manager.cookieSubscriptions(call);
            },
            .post_message => |*its| {
                const ported = try unpack(self.ports, &its.message);
                errdefer if (ported) |port_message| port_message.destroy();
                try self.postMessage(its.worker, &its.from, ported);
            },
            .fetch => |*its| try self.fetch_(its, message.bytes),
            .stale => |number| manager.updateIfStale((try self.there_(number)).id),
            .body => |*its| try self.processes.passBody(self, its),
            .body_taken => |its| if (self.cachedOf(its.of)) |body| body.taken(its.bytes) else self.processes.passTaken(self, its.of, its.bytes),
            .fetch_cancelled => |of| if (self.cachedOf(of)) |body| {
                body.cancel();
                cachedSaid(self, of.number);
            } else self.processes.passCancel(self, of),

            .window_data => |its| {
                // (One that has left is nobody's question any more.)
                const there = self.environments.get(its.environment) orelse return;
                const data: ?WindowData = if (its.data) |*data| try data.clone(manager.allocator) else null;
                manager.windowDataFound(there.id, its.query, its.slot, data);
            },
            .navigate_begins => |id| manager.navigateBegins(id, self.processNumber()),
            .navigate_ended => |id| manager.navigateEnded(id, self.processNumber()),
            // (An environment that has left meanwhile has no document that anybody stayed within.)
            .navigate_over => |its| manager.navigateOver(self.navigableOf(its.navigable), if (self.environments.get(its.environment)) |there| there.id else null),

            .report => |said| {
                try self.checkReport(said);
                manager.report(ipc.wire.wholeOf(Manager.Report, said));
            },
            .script_fetched => |*its| {
                try self.checkRunsHere(its.worker);
                const allocator = manager.allocator;
                const outcome = try allocator.create(registry_mod.FetchOutcome);
                outcome.* = .{ .failure = its.failure, .detail = its.detail, .checked_network = its.checked_network };
                errdefer outcome.destroy(allocator);
                if (its.script) |*script| {
                    try outcome.resources.ensureUnusedCapacity(allocator, 1);
                    outcome.resources.appendAssumeCapacity(try script.clone(allocator));
                } else if (its.failure == null) return strange("a script that is none, and no reason");
                if (its.policy) |*policy| {
                    const box = try allocator.create(run_mod.PolicyBox);
                    errdefer allocator.destroy(box);
                    box.* = .{ .allocator = allocator, .container = try policy.make(allocator) };
                    outcome.policy = box;
                }
                manager.report(.{ .script_fetched = .{ .allocator = allocator, .worker = its.worker, .outcome = outcome } });
            },
            .ended => |worker| if (!self.processes.hasEnded(worker, self.processNumber())) return strange("a service worker that it does not run"),
            .skip_waiting => |its| {
                const by = try self.workerOf(its.environment);
                manager.report(.{ .skip_waiting = .{ .worker = by.worker, .environment = by.there.id, .promise = its.promise } });
            },
            .claim => |its| {
                const by = try self.workerOf(its.environment);
                manager.report(.{ .claim = .{ .worker = by.worker, .environment = by.there.id, .promise = its.promise } });
            },
            .add_routes => |*its| {
                const by = try self.workerOf(its.environment);
                const rules = try WireRule.makeAll(manager.allocator, its.rules, manager.workerHandlesFetch(by.worker));
                manager.report(.{ .add_routes = .{ .allocator = manager.allocator, .worker = by.worker, .rules = rules, .ops = pattern_ops, .environment = by.there.id, .promise = its.promise } });
            },
            .imported => |*its| {
                try self.checkRunsHere(its.worker);
                try manager.addImportedScript(its.worker, try its.resource.clone(manager.allocator), its.checked_network);
            },
            .module_script => |*its| {
                try self.checkRunsHere(its.worker);
                try manager.addModuleScript(its.worker, try its.resource.clone(manager.allocator));
            },
            .devtools_attached => |its| {
                try self.checkRunsHere(its.worker);
                manager.setDevToolsAttached(its.worker, its.attached);
            },
            .fetch_answer => |*its| try self.processes.passAnswer(self, arena, its.number, &its.answer),
            .post_to_client => |*its| {
                const ported = try unpack(self.ports, &its.message);
                errdefer if (ported) |port_message| port_message.destroy();
                try self.checkRunsHere(its.worker);
                const origin = try manager.originOfWorker(manager.allocator, its.worker) orelse {
                    if (ported) |port_message| port_message.destroy();
                    return;
                };
                defer manager.allocator.free(origin);
                manager.postToClient(its.client, its.worker, try .create(manager.allocator, ported, origin));
            },
            .match_all => |its| {
                const by = try self.workerOf(its.environment);
                try manager.matchAll(by.there.id, by.worker, its.include_uncontrolled, its.client_type, its.promise);
            },
            .get_client => |its| {
                const by = try self.workerOf(its.environment);
                try manager.getClient(by.there.id, by.worker, its.id, its.promise);
            },
            .navigate_client => |its| {
                const by = try self.workerOf(its.environment);
                if (try manager.navigateClient(its.id, its.url, by.there.id, its.promise)) |why| {
                    manager.deliverLater(by.there.id, .{ .reject = .{ .promise = its.promise, .why = why } });
                }
            },
        }
    }

    /// The environment `number`, which speaks of a registration of its own origin.
    fn speaksOf(self: *ServiceWorkerRelay, number: Number, registration: u64) error{Malformed}!*There {
        const there = try self.there_(number);
        if (!self.manager.isOfOrigin(.{ .registration = registration }, there.origin)) return strange("another origin's registration");
        return there;
    }

    /// `message` is taken where this succeeds.
    fn postMessage(self: *ServiceWorkerRelay, worker: u64, from: *const @FieldType(@FieldType(FromProcess, "post_message"), "from"), message: ?*PortMessage) ipc.wire.Error!void {
        const manager = self.manager;
        const allocator = manager.allocator;
        const origin = switch (from.*) {
            .client => |client| try allocator.dupe(u8, (try self.there_(client.environment)).origin),
            .service_worker => |own| origin: {
                try self.checkRunsHere(own);
                break :origin try manager.originOfWorker(allocator, own) orelse return if (message) |ported| ported.destroy();
            },
        };
        defer allocator.free(origin);
        if (!manager.isOfOrigin(.{ .worker = worker }, origin)) return strange("another origin's service worker");
        var source: manager_mod.MessageSource = switch (from.*) {
            .client => |*client| source: {
                var window: ?WindowData = if (client.window) |*its| try its.clone(allocator) else null;
                errdefer if (window) |*its| its.deinit(allocator);
                break :source (try manager.clientSource(self.environments.get(client.environment).?.id, window)).?;
            },
            .service_worker => |own| .{ .service_worker = try manager.workerInfo(allocator, own) orelse return if (message) |ported| ported.destroy() },
        };
        errdefer source.deinit(allocator);
        manager.postToWorker(worker, try .create(allocator, message, origin, source));
    }

    fn checkReport(self: *ServiceWorkerRelay, said: messages.Reported) error{Malformed}!void {
        switch (said) {
            .evaluated => |its| try self.checkRunsHere(its.worker),
            inline .extended_events, .stopping => |its| try self.checkRunsHere(its.worker),
            .lifecycle_done => |its| try self.checkRunsHere(self.manager.workerOfOp(its.op) orelse return),
            inline .message_done, .fetch_done, .functional_done => |its| try self.checkRunsHere(its.worker),
        }
    }

    fn navigableOf(self: *const ServiceWorkerRelay, navigable: usize) registry_mod.Navigable {
        return if (navigable == 0) 0 else @as(registry_mod.Navigable, self.processNumber()) << 64 | navigable;
    }

    fn addEnvironment(self: *ServiceWorkerRelay, new: *const messages.NewEnvironment) ipc.wire.Error!void {
        const allocator = self.allocator;
        const manager = self.manager;
        if (new.number == 0 or self.environments.contains(new.number)) return strange("an environment twice");
        if ((new.kind == .service_worker) != (new.service_worker != 0)) return strange("a service worker's environment that is none");
        if (new.service_worker != 0) try self.checkRunsHere(new.service_worker);
        try self.environments.ensureUnusedCapacity(allocator, 1);
        const origin = try allocator.dupe(u8, new.origin);
        errdefer allocator.free(origin);
        const storage_key = try allocator.dupe(u8, new.storage_key);
        errdefer allocator.free(storage_key);
        const there = try allocator.create(There);
        errdefer allocator.destroy(there);
        there.* = .{ .endpoint = undefined, .relay = self, .number = new.number, .origin = origin, .storage_key = storage_key };
        there.endpoint = .ofElsewhere(.{ .context = there, .deliver = There.deliver, .ask_window_data = There.askWindowData });
        const created = new.created orelse {
            there.id = try manager.addEnvironment(.{
                .kind = new.kind,
                .origin = origin,
                .storage_key = storage_key,
                .creation_url = new.creation_url,
                .secure_context = new.secure_context,
                .frame_type = new.frame_type,
                .service_worker_id = new.service_worker,
                .client_id = new.client_id,
                .endpoint = &there.endpoint,
            });
            self.environments.putAssumeCapacityNoClobber(new.number, there);
            return;
        };
        if (!new.kind.isClient()) return strange("a service worker that is a client");
        const reserved: ?*ReservedClient = if (created.reserved == 0) null else (self.reserved.fetchSwapRemove(created.reserved) orelse return strange("a reserved client that it has not")).value;
        const creator: u64 = if (created.creator == 0) 0 else if (self.environments.get(created.creator)) |its| its.id else 0;
        var client = try manager.createClientControlled(.{
            .kind = new.kind,
            .origin = origin,
            .storage_key = storage_key,
            .creation_url = new.creation_url,
            .secure_context = new.secure_context,
            .frame_type = new.frame_type,
            .endpoint = &there.endpoint,
            .reserved = reserved,
            .creator = creator,
            .navigable = self.navigableOf(created.navigable),
            .elsewhere = .{ .client_id = new.client_id, .controller = created.controller },
        });
        if (client.controller) |*its| its.deinit(manager.allocator);
        there.id = client.id;
        self.environments.putAssumeCapacityNoClobber(new.number, there);
    }

    fn reserve(self: *ServiceWorkerRelay, new: *const messages.NewReserved) ipc.wire.Error!void {
        if (new.number == 0 or self.reserved.contains(new.number)) return strange("a reserved client twice");
        if (!new.kind.isClient()) return strange("a reserved client that is a service worker");
        try self.reserved.ensureUnusedCapacity(self.allocator, 1);
        const creator: u64 = if (new.creator_client) |*id| self.manager.environmentOfClient(id) else if (new.creator == 0) 0 else if (self.environments.get(new.creator)) |its| its.id else 0;
        const reserved = self.manager.reserveClient(new.kind, creator, new.inherited_worker, .{ .nested = new.nested_key, .top_level = new.top_level_key }) orelse return error.OutOfMemory;
        self.reserved.putAssumeCapacityNoClobber(new.number, reserved);
    }

    /// `bytes`: the message, for the home of the worker that answers it.
    fn fetch_(self: *ServiceWorkerRelay, new: *const messages.NewFetch, bytes: []const u8) ipc.wire.Error!void {
        const manager = self.manager;
        const allocator = manager.allocator;
        var request: ?*fetch.internal.InternalRequest = try new.request.make(allocator);
        defer if (request) |its| its.deinit();
        var client: u64 = 0;
        var reserved: ?*ReservedClient = null;
        switch (new.from) {
            // (One that has left meanwhile is no client: a fetch that outlives its page.)
            .client => |number| client = if (self.environments.get(number)) |there| there.id else 0,
            .reserved => |number| reserved = self.reserved.get(number) orelse return strange("a reserved client that it has not"),
        }
        request.?.reserved_client = reserved;
        // (The network has none of it either.)
        const is_refused = new.request.destination == .document and self.is_left.load(.acquire);
        var decision: Manager.Decision = if (is_refused) .network else try manager.decideFetch(request.?, client);
        var cached: ?Call.Response = null;
        switch (decision) {
            .network => {},
            .cached => |call| {
                defer call.release();
                cached = call.take().?.response;
            },
            .event => |*facts| {
                defer if (facts.preload_header) |value| allocator.free(value);
                try self.processes.beginFetch(manager, self, new, bytes, &request, facts, if (reserved) |its| its.environment else 0);
                return;
            },
        }
        defer if (cached) |its| service_worker_fetch.freeAnswer(.{ .response = its });
        var arena: std.heap.ArenaAllocator = .init(allocator);
        defer arena.deinit();
        const facts = if (reserved) |its| if (its.environment != 0) try manager.reservedFacts(arena.allocator(), its.environment) else null else null;
        // (Neither way has the request's body been read.)
        if (new.request.body == .parts or new.request.body == .stream) self.tell(.{ .fetch_cancelled = .{ .asks = true, .number = new.number } });
        const answer_: away_fetch.WireAnswer = if (cached) |its| .{ .response = .{ .head = try .of(arena.allocator(), its.response), .has_body = its.body != null } } else .fallback;
        self.tell(.{ .fetch_answer = .{ .number = new.number, .reserved = facts, .answer = answer_ } });
        if (cached) |*its| if (its.body) |body| {
            its.body = null;
            try self.sayCached(new.number, body);
        };
    }

    // -- A router rule's cache source: the browser has the body itself, and says it as whoever serves a fetch does

    /// `body` is taken.
    fn sayCached(self: *ServiceWorkerRelay, number: u64, body: *BodyRelay) ipc.wire.Error!void {
        const outgoing = Outgoing.create(self.allocator, body, .{ .context = self, .number = number, .say = sayPiece, .over = cachedSaid }) catch |err| {
            body.cancel();
            body.release();
            return err;
        };
        errdefer {
            outgoing.cancel();
            outgoing.release();
        }
        const place = try self.cached.getOrPut(self.allocator, number);
        if (place.found_existing) return strange("a fetch twice");
        place.value_ptr.* = outgoing;
        outgoing.begin();
    }

    fn cachedOf(self: *ServiceWorkerRelay, of: messages.FetchName) ?*Outgoing {
        return if (of.asks) self.cached.get(of.number) else null;
    }

    fn sayPiece(context: *anyopaque, number: u64, bytes: []const u8, end: BodyRelay.End) void {
        const self: *ServiceWorkerRelay = @ptrCast(@alignCast(context));
        self.tell(.{ .body = .{ .of = .{ .asks = true, .number = number }, .bytes = bytes, .end = end } });
    }

    fn cachedSaid(context: *anyopaque, number: u64) void {
        const self: *ServiceWorkerRelay = @ptrCast(@alignCast(context));
        if (self.cached.fetchSwapRemove(number)) |its| its.value.release();
    }

    fn job(self: *ServiceWorkerRelay, new: *const messages.NewJob) ipc.wire.Error!void {
        const there = try self.there_(new.environment);
        const manager = self.manager;
        const client: ?*anyopaque = if (new.client) |*its| try self.fetchClient(its) else null;
        const its: Registry.JobInit = switch (new.what) {
            .register => |what| .{
                .job_type = .register,
                .storage_key = there.storage_key,
                .scope_url = what.scope_url,
                .script_url = what.script_url,
                .worker_type = what.worker_type,
                .update_via_cache = what.update_via_cache,
                .client = .{ .environment = there.id, .promise = new.promise, .fetch_client = client },
                .referrer = new.referrer,
                .origin = there.origin,
            },
            .unregister => |what| .{
                .job_type = .unregister,
                .storage_key = there.storage_key,
                .scope_url = what.scope_url,
                .client = .{ .environment = there.id, .promise = new.promise, .fetch_client = client },
                .referrer = new.referrer,
            },
            .update => |registration| {
                _ = try self.speaksOf(new.environment, registration);
                if (try manager.update(there.id, registration, new.promise, client, new.referrer orelse "")) |why| {
                    manager.deliverLater(there.id, .{ .reject = .{ .promise = new.promise, .why = why } });
                }
                return;
            },
        };
        try manager.schedule(its);
    }

    /// OWNED by the job. Its cookies and its network are the browser context's.
    fn fetchClient(self: *ServiceWorkerRelay, said: *const messages.FetchClient) Allocator.Error!*run_mod.FetchClient {
        const scope = self.manager.scope.?;
        var policies: ?fetch.internal.PolicyContainer = if (said.policies) |*its| try its.make(self.allocator) else null;
        defer if (policies) |*its| its.deinit();
        const client: fetch.internal.RequestClient = .{
            .origin = said.origin,
            .policy_container = if (policies) |*its| its else null,
            .cookie_jar = try scope.of(cookiestore.CookieJar),
            .network = try scope.of(fetch.network.NetworkContext),
            .has_cross_site_ancestor = said.has_cross_site_ancestor,
            .reach = .{ .local = said.reach.local, .loopback = said.reach.loopback, .named = said.reach.named },
        };
        return run_mod.FetchClient.create(self.manager.allocator, &client);
    }

    fn answer(self: *ServiceWorkerRelay, channel: *ipc.Channel, call: ipc.CallId, question: Question) ipc.wire.Error!void {
        const manager = self.manager;
        const allocator = manager.allocator;
        switch (question) {
            .worker => |worker| {
                try self.checkRunsHere(worker);
                var info = try manager.workerInfo(allocator, worker);
                defer if (info) |*its| its.deinit(allocator);
                channel.answerWith(.service_workers, call, Answer, .{ .worker = info });
            },
            .registration_of_worker => |worker| {
                try self.checkRunsHere(worker);
                var info = try manager.registrationOfWorker(allocator, worker);
                defer if (info) |*its| its.deinit(allocator);
                channel.answerWith(.service_workers, call, Answer, .{ .registration = info });
            },
            .handles_fetch => |worker| {
                try self.checkRunsHere(worker);
                channel.answerWith(.service_workers, call, Answer, .{ .yes = manager.workerHandlesFetch(worker) });
            },
            .import => |its| {
                try self.checkRunsHere(its.worker);
                var step = try manager.importStep(its.worker, its.url);
                defer if (step == .stored) step.stored.deinit(allocator);
                // (A script that no message has room for.)
                if (step == .stored and step.stored.body.len > ipc.max_frame / 2) return channel.answerWith(.service_workers, call, Answer, .{ .import = .network_error });
                channel.answerWith(.service_workers, call, Answer, .{ .import = step });
            },
        }
    }
};
