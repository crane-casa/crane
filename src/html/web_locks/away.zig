//! The lock managers of pages in processes of their own (GitHub #691,
//! docs/research/a-process-for-each-page.md): the held lock set and the lock request queues are
//! the browser context's, and the browser's process has them (`Registry` there). A page's
//! process has a Registry too, which knows its environments and says what they ask
//! (`Registry.away`).
//!
//! - A request is numbered by its page's process, and stands in the browser's `Registry` with
//!   that number in a space of the process's own (`LockRelay.space`). What becomes of it is
//!   said once: it is granted, or not (ifAvailable); a lock that is held may be stolen.
//! - A request that is aborted is so at once where nothing has been heard of it; its grant may
//!   be on its way, so what the browser's process does for it is "abort it, or release its lock".
//! - Whether a holder's page is in the back/forward cache, and is evicted for a request of
//!   another page (`Delivery.contention`), its own process knows. It is asked, and the request
//!   waits for the answer: the queue's, as it does anyway, and one with ifAvailable too, which
//!   is granted where the page is evicted, as in one process.
//! - A process that is gone has let go of all of its locks: `LockRelay.destroy`.
//!
//! Chrome's renderers ask the browser process's LockManager for each request, which answers
//! through the LockRequest of it (content/browser/locks/lock_manager.cc,
//! third_party/blink/public/mojom/locks/lock_manager.mojom). Firefox: LocksParent and
//! LockManagerParent in the parent process (dom/locks/). WebKit: WebLockRegistryProxy, the
//! UI process's, over LocalWebLockRegistry (Source/WebKit/UIProcess/WebLockRegistryProxy.cpp).

const std = @import("std");
const Allocator = std.mem.Allocator;
const ipc = @import("ipc");
const registry_mod = @import("registry.zig");
const Registry = registry_mod.Registry;
const Client = registry_mod.Client;
const Event = registry_mod.Event;
const Info = registry_mod.Info;
const Snapshot = registry_mod.Snapshot;

/// How long a lock's name may be to go to another process: far less than one message has room
/// for.
pub const longest_name: usize = 16 << 20;

const ClientId = [registry_mod.client_id_len]u8;

const FromPage = union(enum) {
    /// A new environment, which has asked for its LockManager.
    client: struct { number: u32, storage_key: []const u8, id: ClientId },
    /// "Terminate remaining locks and requests" of it.
    gone: u32,
    request: struct { client: u32, id: u64, name: []const u8, options: registry_mod.RequestOptions },
    release: u64,
    /// Whether it still waits or not: it is no more.
    abort: u64,
    /// The answer to `FromBrowser.contended`.
    contention: struct { client: u32, name: []const u8, breaks: bool },
    /// The back/forward cache has stored a page (`Registry.contendWaiting`).
    stored,
    /// A call: `State`.
    snapshot: u32,
};

const FromBrowser = union(enum) {
    event: struct { client: u32, event: Event },
    /// Another environment wants a lock that this one holds.
    contended: struct { client: u32, name: []const u8 },
};

/// `Snapshot` as it is said.
const State = struct { held: []const Info, pending: []const Info };

/// The page's end: what the `Registry` of its process says (`Registry.away`).
pub const LockChannel = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// BORROWED: the process's.
    channel: *ipc.Channel,
    /// Whose environments these are, once a Browser has them (`serve`). BORROWED: it is there
    /// as long as the channel runs.
    registry: std.atomic.Value(?*Registry) = .init(null),

    /// Before `channel` runs.
    pub fn create(allocator: Allocator, channel: *ipc.Channel) Allocator.Error!*LockChannel {
        const self = try allocator.create(LockChannel);
        self.* = .{ .allocator = allocator, .channel = channel };
        channel.listen(.web_locks, .{ .context = self, .heard = heard });
        return self;
    }

    /// `channel` runs no more, and nobody has the registry.
    pub fn destroy(self: *LockChannel) void {
        self.allocator.destroy(self);
    }

    /// `registry` has no locks of its own from now on. Before there is an environment in it.
    pub fn serve(self: *LockChannel, registry: *Registry) void {
        registry.away = self;
        self.registry.store(registry, .release);
    }

    // What follows is said under the registry's lock, so in the order of its steps.

    pub fn register(self: *LockChannel, client: *const Client) void {
        if (client.storage_key) |storage_key| self.tell(.{ .client = .{ .number = client.number, .storage_key = storage_key, .id = client.id } });
    }

    pub fn gone(self: *LockChannel, client: *const Client) void {
        if (client.storage_key != null) self.tell(.{ .gone = client.number });
    }

    pub fn request(self: *LockChannel, client: *const Client, id: u64, name: []const u8, options: registry_mod.RequestOptions) void {
        self.tell(.{ .request = .{ .client = client.number, .id = id, .name = name, .options = options } });
    }

    pub fn release(self: *LockChannel, id: u64) void {
        self.tell(.{ .release = id });
    }

    pub fn abort(self: *LockChannel, id: u64) void {
        self.tell(.{ .abort = id });
    }

    pub fn contentionAnswer(self: *LockChannel, client: *const Client, name: []const u8, breaks: bool) void {
        self.tell(.{ .contention = .{ .client = client.number, .name = name, .breaks = breaks } });
    }

    pub fn stored(self: *LockChannel) void {
        self.tell(.stored);
    }

    /// NOT under the registry's lock: the thread waits.
    pub fn snapshot(self: *LockChannel, client: *const Client, allocator: Allocator) registry_mod.Error!Snapshot {
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        // (The browser's process has gone: this one ends too, and nobody holds anything.)
        const state = self.channel.ask(.web_locks, FromPage, .{ .snapshot = client.number }, State, arena.allocator()) catch return .{};
        const held = try registry_mod.copyInfos(allocator, state.held);
        errdefer registry_mod.freeInfos(allocator, held);
        return .{ .held = held, .pending = try registry_mod.copyInfos(allocator, state.pending) };
    }

    fn tell(self: *LockChannel, said: FromPage) void {
        _ = self.channel.tell(.web_locks, FromPage, said);
    }

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *LockChannel = @ptrCast(@alignCast(context));
        const registry = self.registry.load(.acquire) orelse return;
        var arena: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena.deinit();
        switch (try ipc.wire.decode(message.bytes, arena.allocator(), FromBrowser)) {
            .event => |its| registry.happened(its.client, its.event),
            .contended => |its| registry.contended(its.client, its.name),
        }
    }
};

/// The browser's end, for one page's process: `registry` is that of the page's browser context.
///
/// Whether the page may speak for the storage keys that it names is its record's to say once
/// there is one (fetch/network/relay.zig).
pub const LockRelay = struct {
    /// Thread-safe.
    allocator: Allocator,
    /// BORROWED: there after every relay.
    registry: *Registry,
    channel: *ipc.Channel,
    /// What the page's number for a request is added to: ids are the process's own.
    space: u64,
    /// The reading thread's: the page's environments, by their numbers there.
    clients: std.AutoArrayHashMapUnmanaged(u32, *Environment) = .empty,

    /// How many of an id's bits the page counts in.
    const page_bits = 36;

    /// An environment of the page's process, in `registry`.
    const Environment = struct {
        relay: *LockRelay,
        number: u32,
        client: *Client,

        fn delivery(self: *Environment) registry_mod.Delivery {
            return .{ .ctx = self, .post = post, .deinit = deinit, .contention = contention };
        }

        fn post(ctx: *anyopaque, event: Event) void {
            const self: *Environment = @ptrCast(@alignCast(ctx));
            self.relay.tell(.{ .event = .{ .client = self.number, .event = .{ .kind = event.kind, .id = event.id - self.relay.space } } });
        }

        fn contention(ctx: *anyopaque, name: []const u8) registry_mod.Contention {
            const self: *Environment = @ptrCast(@alignCast(ctx));
            self.relay.tell(.{ .contended = .{ .client = self.number, .name = name } });
            return .asked;
        }

        fn deinit(ctx: *anyopaque) void {
            const self: *Environment = @ptrCast(@alignCast(ctx));
            self.relay.allocator.destroy(self);
        }
    };

    /// Before `channel` runs. It is let go (`destroy`) once that runs no more.
    pub fn create(allocator: Allocator, registry: *Registry, channel: *ipc.Channel) Allocator.Error!*LockRelay {
        const self = try allocator.create(LockRelay);
        self.* = .{ .allocator = allocator, .registry = registry, .channel = channel.retain(), .space = @as(u64, registry.newSpace()) << page_bits };
        channel.listen(.web_locks, .{ .context = self, .heard = heard });
        return self;
    }

    /// The page's process has gone: its locks are free.
    pub fn destroy(self: *LockRelay) void {
        for (self.clients.values()) |environment| self.registry.unregister(environment.client);
        self.clients.deinit(self.allocator);
        self.channel.release();
        self.allocator.destroy(self);
    }

    fn heard(context: *anyopaque, _: *ipc.Channel, message: ipc.Message) ipc.wire.Error!void {
        const self: *LockRelay = @ptrCast(@alignCast(context));
        var arena_state: std.heap.ArenaAllocator = .init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const said = try ipc.wire.decode(message.bytes, arena, FromPage);
        if ((said == .snapshot) != (message.call != null)) return error.Malformed;
        switch (said) {
            .client => |its| {
                const place = try self.clients.getOrPut(self.allocator, its.number);
                if (place.found_existing) return error.Malformed;
                place.value_ptr.* = self.register(its.number, its.storage_key, its.id) catch |err| {
                    self.clients.swapRemoveAt(place.index);
                    return err;
                };
            },
            .gone => |number| {
                const its = self.clients.fetchSwapRemove(number) orelse return error.Malformed;
                self.registry.unregister(its.value.client);
            },
            .request => |its| {
                const environment = self.clients.get(its.client) orelse return error.Malformed;
                self.registry.requestAs(environment.client, try self.idOf(its.id), its.name, its.options) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.Ended, error.NoLockManager => return error.Malformed,
                };
            },
            .release => |id| self.registry.release(try self.idOf(id)),
            .abort => |page_id| {
                const id = try self.idOf(page_id);
                if (!self.registry.abort(id)) self.registry.release(id);
            },
            .contention => |its| {
                // (An environment that has ended meanwhile has answered with that.)
                const environment = self.clients.get(its.client) orelse return;
                self.registry.contentionAnswered(environment.client, its.name, its.breaks);
            },
            .stored => self.registry.contendWaiting(),
            .snapshot => |number| {
                const environment = self.clients.get(number) orelse return self.channel.refuse(.web_locks, message.call.?);
                const state = self.registry.snapshot(environment.client, arena) catch return self.channel.refuse(.web_locks, message.call.?);
                self.channel.answerWith(.web_locks, message.call.?, State, .{ .held = state.held, .pending = state.pending });
            },
        }
    }

    fn register(self: *LockRelay, number: u32, storage_key: []const u8, id: ClientId) Allocator.Error!*Environment {
        const environment = try self.allocator.create(Environment);
        // (`Registry.register` lets it go where it fails.)
        environment.* = .{ .relay = self, .number = number, .client = undefined };
        environment.client = try self.registry.register(environment, environment, storage_key, id, environment.delivery());
        return environment;
    }

    fn idOf(self: *const LockRelay, page_id: u64) error{Malformed}!u64 {
        return if (page_id >> page_bits == 0) self.space + page_id else error.Malformed;
    }

    fn tell(self: *LockRelay, said: FromBrowser) void {
        _ = self.channel.tell(.web_locks, FromBrowser, said);
    }
};
