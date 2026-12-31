//! What the process of a page, or of a site's workers, and the browser's say to each other of service workers (GitHub #691), as plain data. away.zig
//! says how it goes.

const std = @import("std");
const Allocator = std.mem.Allocator;
const cookiestore = @import("cookiestore");
const dom = @import("dom");
const ipc = @import("ipc");
const fetch = @import("fetch");
const registry_mod = @import("registry.zig");
const manager_mod = @import("manager.zig");
const run_mod = @import("run.zig");
const away_fetch = @import("away_fetch.zig");
const WireRule = @import("away_routes.zig").WireRule;
const BodyRelay = fetch.internal.service_worker_fetch.BodyRelay;
const Manager = manager_mod.Manager;
const Delivery = manager_mod.Delivery;
const WorkerInfo = manager_mod.WorkerInfo;
const RegistrationInfo = manager_mod.RegistrationInfo;
const WindowData = manager_mod.WindowData;
const WireMessage = dom.port_links.WireMessage;
const WirePolicyContainer = fetch.internal.WirePolicyContainer;
const AddressReach = fetch.network.address_space.Reach;

/// A process's own number for one of its environments, or of its reserved clients: never the same twice, and never 0.
pub const Number = u64;

/// A client's id (a UUID).
pub const ClientId = [36]u8;

/// The service worker that controls a client, with what the client's process decides a fetch by (Handle Fetch steps 10 to 12).
pub const Controller = struct {
    worker: WorkerInfo,
    /// The browser is asked for what the client fetches: the worker has a listener for fetch events, or router rules.
    is_asked: bool,
    /// When its registration is stale, in ms since the epoch; null: it was never looked at.
    stale_at_ms: ?i64,

    pub fn clone(self: *const Controller, allocator: Allocator) Allocator.Error!Controller {
        var copy = self.*;
        copy.worker.script_url = try allocator.dupe(u8, self.worker.script_url);
        return copy;
    }

    pub fn deinit(self: *Controller, allocator: Allocator) void {
        self.worker.deinit(allocator);
    }
};

/// What is handed to a realm, but for what has a message of its own: a client's new controller, a service worker's message.
pub const Handed = ipc.wire.Part(Delivery, &.{ "controller_change", "client_message", "run_held" });

/// What a service worker's thread reports, but for what has a message of its own.
pub const Reported = ipc.wire.Part(Manager.Report, &.{ "skip_waiting", "claim", "post_message", "window_data_missing", "fetch", "soft_update", "add_routes", "cookie_change", "cookie_subscriptions", "ended", "script_fetched" });

/// A realm that is an environment from now on (`Manager.addEnvironment`).
pub const NewEnvironment = struct {
    number: Number,
    client_id: ClientId,
    kind: registry_mod.EnvironmentKind,
    origin: []const u8,
    storage_key: []const u8,
    creation_url: []const u8,
    secure_context: bool,
    frame_type: registry_mod.FrameType,
    /// The service worker whose global it is; 0: none.
    service_worker: u64,
    /// It is a client from its creation (`Manager.createClientControlled`).
    created: ?struct {
        /// The client that was reserved for the fetch of its document or script; 0: none.
        reserved: Number,
        /// A window's creator; 0: none.
        creator: Number,
        navigable: usize,
        /// The service worker that it began with; 0: none.
        controller: u64,
    },
};

/// A client that has asked for a shared worker, as the process of that reads it (`Manager.ownerFacts`).
pub const OwnerFacts = struct {
    client_id: ?ClientId,
    /// The one that the worker has; null: none can be obtained.
    storage_key: ?[]const u8,
    /// Its own controller, if the worker inherits that (Service Workers 2.5.2).
    controller: ?Controller,
};

/// A client reserved for the fetch of its document or script (`Manager.reserveClient`).
pub const NewReserved = struct {
    number: Number,
    kind: registry_mod.EnvironmentKind,
    /// One of the process's; 0: none, or the one that has the id `creator_client`, whichever process that is of.
    creator: Number,
    creator_client: ?ClientId,
    inherited_worker: u64,
    nested_key: ?[]const u8,
    top_level_key: ?[]const u8,
};

/// What a job's fetch reads of the client that asks for it (run.zig FetchClient); its cookies and its network are the browser's process's own.
pub const FetchClient = struct {
    origin: ?[]const u8,
    policies: ?WirePolicyContainer,
    has_cross_site_ancestor: bool,
    reach: struct { local: bool, loopback: bool, named: @FieldType(AddressReach, "named") },

    /// The arena's, and borrowed of `client`.
    pub fn of(arena: Allocator, client: *const run_mod.FetchClient) Allocator.Error!FetchClient {
        return .{
            .origin = client.origin,
            .policies = if (client.policy_container) |*container| try .of(arena, container) else null,
            .has_cross_site_ancestor = client.has_cross_site_ancestor,
            .reach = .{ .local = client.reach.local, .loopback = client.reach.loopback, .named = client.reach.named },
        };
    }
};

/// Create Job, for a client that waits for `promise` (`Manager.schedule`, `Manager.update`).
pub const NewJob = struct {
    environment: Number,
    promise: u64,
    what: union(enum) {
        register: struct { scope_url: []const u8, script_url: []const u8, worker_type: registry_mod.WorkerType, update_via_cache: registry_mod.UpdateViaCache },
        /// The registration.
        update: u64,
        unregister: struct { scope_url: []const u8 },
    },
    client: ?FetchClient,
    referrer: ?[]const u8,
};

/// What a home starts a service worker with (manager.zig WorkerStart).
pub const Start = struct {
    worker: u64,
    registration: u64,
    script_url: []const u8,
    scope_url: []const u8,
    storage_key: []const u8,
    worker_type: registry_mod.WorkerType,
    source: []const u8,
    source_type: []const u8,
    script_is_new: bool,
    policy: ?WirePolicyContainer,
    force_bypass_cache: bool,
    ask: ?struct { referrer: ?[]const u8, bypass_http_cache: bool, referrer_policy: u8, reach: u8 },

    /// The arena's, and borrowed of `values`.
    pub fn of(arena: Allocator, values: *const manager_mod.WorkerStart) Allocator.Error!Start {
        const policy: ?*run_mod.PolicyBox = if (values.policy) |its| @ptrCast(@alignCast(its)) else null;
        return .{
            .worker = values.worker_id,
            .registration = values.registration_id,
            .script_url = values.script_url,
            .scope_url = values.scope_url,
            .storage_key = values.storage_key,
            .worker_type = values.worker_type,
            .source = values.source,
            .source_type = values.source_type,
            .script_is_new = values.script_is_new,
            .policy = if (policy) |box| try .of(arena, &box.container) else null,
            .force_bypass_cache = values.force_bypass_cache,
            .ask = if (values.ask) |ask| .{ .referrer = ask.referrer, .bypass_http_cache = ask.bypass_http_cache, .referrer_policy = ask.referrer_policy, .reach = ask.reach } else null,
        };
    }
};

/// A reserved client, as the process that reserved it hears of it with each answer to its fetch.
pub const ReservedFacts = struct {
    client_id: ClientId,
    /// The one that it was matched by: a realm with another is another client.
    storage_key: []const u8,
    controller: ?Controller,
};

/// Which fetch something is said of (away_fetch.zig).
pub const FetchName = struct {
    /// The process asks for it, by a number of its own; else it runs the worker, and the number is the browser's.
    asks: bool,
    number: u64,
};

/// Handle Fetch, for a request of a process.
pub const NewFetch = struct {
    number: u64,
    from: union(enum) {
        client: Number,
        reserved: Number,
    },
    request: away_fetch.WireRequest,
    replaces_client_id: []const u8,
    timing_start: f64,
};

/// A piece of a request's or a response's body, and whether it is the last.
pub const Piece = struct { of: FetchName, bytes: []const u8, end: BodyRelay.End };

/// A cookie in the lists of a "cookiechange" event.
pub const CookieItem = struct { name: []const u8, value: []const u8, has_value: bool };

/// What a process says.
pub const FromProcess = union(enum) {
    environment: NewEnvironment,
    /// It has ended.
    left: Number,
    /// Its page is in the back/forward cache, or is shown again.
    cached: struct { environment: Number, cached: bool },
    made_container: Number,
    focused: struct { environment: Number, at_ns: u64 },
    reserve: NewReserved,
    /// No realm takes the reserved client.
    unreserve: Number,
    /// A browsing context has a new document whose opaque origin makes no client of it.
    opaque_document: usize,

    job: NewJob,
    get_registration: struct { environment: Number, promise: u64, url: []const u8 },
    get_registrations: struct { environment: Number, promise: u64 },
    get_ready: Number,
    navigation_preload: struct { environment: Number, promise: u64, registration: u64, op: Manager.PreloadOp },
    /// CookieStoreManager's (`Manager.CookieSubscriptionsCall`).
    cookie_subscriptions: struct {
        environment: Number,
        promise: u64,
        registration: u64,
        op: Manager.CookieSubscriptionsCall.Op,
        entries: []const cookiestore.ChangeSubscription,
        failure: ?registry_mod.Refusal,
    },
    /// ServiceWorker.postMessage().
    post_message: struct {
        worker: u64,
        from: union(enum) {
            client: struct { environment: Number, window: ?WindowData },
            /// A service worker's global, in its home.
            service_worker: u64,
        },
        message: ?WireMessage,
    },
    fetch: NewFetch,
    /// A client's registration is stale, whose service worker is not asked for what the client fetches (Handle Fetch step 12).
    stale: Number,
    body: Piece,
    /// The reader of a body has taken so many bytes more.
    body_taken: struct { of: FetchName, bytes: u64 },
    /// The asker has given up on the fetch, or wants no more of the answer's body; the worker, no more of the request's.
    fetch_cancelled: FetchName,

    /// The answer to `ToProcess.window_data`; null: the client is not enumerable.
    window_data: struct { environment: Number, query: u64, slot: usize, data: ?WindowData },
    /// How `ToProcess.navigate` goes (`Manager.navigateBegins`, `navigateEnded`), by its number; and a navigation of the navigable is over
    /// that brings no new client (`navigateOver`): it stayed within the document of `environment`, or, 0, came to nothing.
    navigate_begins: u64,
    navigate_ended: u64,
    navigate_over: struct { navigable: usize, environment: Number },

    // -- A home's -------------------------------------------------------------
    report: Reported,
    /// What came for the main script that the service worker's thread asked for itself (`Manager.Report.script_fetched`).
    script_fetched: struct { worker: u64, failure: ?registry_mod.FetchOutcome.Failure, detail: registry_mod.Detail, script: ?registry_mod.Resource, policy: ?WirePolicyContainer, checked_network: bool },
    /// The service worker's thread has ended.
    ended: u64,
    /// skipWaiting() and clients.claim() in the service worker whose global `environment` is.
    skip_waiting: struct { environment: Number, promise: u64 },
    claim: struct { environment: Number, promise: u64 },
    /// InstallEvent.addRoutes() in it.
    add_routes: struct { environment: Number, promise: u64, rules: []const WireRule },
    imported: struct { worker: u64, resource: registry_mod.Resource, checked_network: bool },
    module_script: struct { worker: u64, resource: registry_mod.Resource },
    devtools_attached: struct { worker: u64, attached: bool },
    fetch_answer: struct { number: u64, answer: away_fetch.WireAnswer },
    /// Client.postMessage(), to the client that the browser calls so (`ClientInfo.environment`).
    post_to_client: struct { worker: u64, client: u64, message: ?WireMessage },
    /// What Clients and WindowClient ask in the service worker whose global `environment` is.
    match_all: struct { environment: Number, promise: u64, include_uncontrolled: bool, client_type: Manager.ClientType },
    get_client: struct { environment: Number, promise: u64, id: []const u8 },
    navigate_client: struct { environment: Number, promise: u64, id: []const u8, url: []const u8 },
};

/// What the browser says.
pub const ToProcess = union(enum) {
    /// Whether the browser context has any registration. (Which sites have one is no page's to know.)
    has_registrations: bool,
    /// Hand it to the realm.
    hand: struct { environment: Number, what: Handed },
    /// The client's active service worker is this one now, and its realm hears so.
    controller: struct { environment: Number, controller: ?Controller },
    /// A service worker's message for the client's container.
    client_message: struct { environment: Number, message: ?WireMessage, origin: []const u8, source: ?WorkerInfo },
    /// A window client's data are wanted.
    window_data: struct { environment: Number, query: u64, slot: usize },
    /// How its fetch `number` ended.
    fetch_answer: struct { number: u64, reserved: ?ReservedFacts, answer: away_fetch.WireAnswer },
    /// The network races the fetch event of its fetch `number` (`Call.race`).
    fetch_races: u64,
    body: Piece,
    body_taken: struct { of: FetchName, bytes: u64 },
    fetch_cancelled: FetchName,

    // -- To a home ------------------------------------------------------------
    start: Start,
    terminate: u64,
    /// Fire the install or the activate event.
    lifecycle: struct { worker: u64, event: registry_mod.LifecycleEvent, op: u64 },
    /// Fire a message event. Its end is reported with the `generation`, as that of the next one.
    message: struct { worker: u64, generation: u64, message: ?WireMessage, origin: []const u8, source: manager_mod.MessageSource },
    /// Fire a fetch event, whose fetch has the browser's number `number`.
    fetch: struct {
        worker: u64,
        generation: u64,
        number: u64,
        registration: u64,
        soft_update: bool,
        request: away_fetch.WireRequest,
        client_id: ?ClientId,
        resulting_client_id: ?ClientId,
        replaces_client_id: []const u8,
        preload_header: ?[]const u8,
        timing_start: f64,
    },
    /// Fire "cookiechange".
    cookie_change: struct { worker: u64, generation: u64, registration: u64, changed: []const CookieItem, deleted: []const CookieItem },
};

/// What a script stands still for.
pub const Question = union(enum) {
    worker: u64,
    registration_of_worker: u64,
    handles_fetch: u64,
    /// importScripts() (`Manager.importStep`).
    import: struct { worker: u64, url: []const u8 },
};

pub const Answer = union(enum) {
    worker: ?WorkerInfo,
    registration: ?RegistrationInfo,
    yes: bool,
    import: registry_mod.Registry.ImportStep,
};
