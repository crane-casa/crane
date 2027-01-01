//! Storage.clearDataForOrigin and clearDataForStorageKey, on the devtools thread (GitHub #1737):
//! a client empties what it names of a site, as a response's Clear-Site-Data does
//! (src/browser/clear_site_data.zig). Lighthouse sends the first before it loads a page.
//!
//! Chrome's StorageHandler (content/browser/devtools/protocol/storage_handler.cc) answers them in
//! the browser's process, for the storage partition of the session's page. Its answers, and what
//! each kind takes: wpt-results/lanes/cmds1/evidence/clearsite1737/chrome160.txt. Firefox and
//! Safari have no such commands.
//!
//! Storage.getUsageAndQuota says how much a site keeps (GitHub #2161), which Lighthouse asks right after: the numbers of the
//! page's own `navigator.storage.estimate()`, where Chrome's client hears of the room on the device too.
//!
//! What the browser context's Profile has of the site goes here and now, whatever its pages do; a
//! page's session storage goes on its own thread, before that comes to what its sessions are sent
//! after this.

const std = @import("std");
const Allocator = std.mem.Allocator;
const cookiestore = @import("cookiestore");
const clear_site_data = @import("browser").clear_site_data;
const StorageKey = @import("dom").storage_events.StorageKey;
const protocol = @import("../protocol/root.zig");
const params_reader = @import("../params.zig");
const dispatch = @import("../dispatch.zig");
const json_rpc = @import("../json_rpc.zig");
const targets = @import("../targets.zig");
const host_bridge = @import("../host_bridge.zig");
const cookies = @import("../cookies.zig");
const storage_keys = @import("../storage_keys.zig");
const BrowserSide = @import("../browser_side.zig").BrowserSide;
const Server = @import("../server.zig").Server;
const site_usage = @import("service_worker").site_usage;
const StorageSequence = @import("storage").StorageSequence;
const BrowserScope = @import("runtime").BrowserScope;
const S = protocol.Storage;

pub fn takes(method: []const u8) bool {
    return std.mem.eql(u8, method, S.clearDataForOrigin.method) or std.mem.eql(u8, method, S.clearDataForStorageKey.method) or std.mem.eql(u8, method, S.getUsageAndQuota.method) or std.mem.eql(u8, method, S.overrideQuotaForOrigin.method);
}

/// The protocol's StorageType, as far as there is something of it, or a client that names all it
/// knows names it: Crane keeps no shaders.
const Kind = enum { cookies, local_storage, indexeddb, cache_storage, service_workers, file_systems, shader_cache, all };

/// "Comma separated list of StorageType to clear." One that is not known is passed over, as in
/// Chrome, which refuses a list with no other.
fn kindsOf(list: []const u8) ?std.EnumSet(Kind) {
    var kinds: std.EnumSet(Kind) = .empty;
    var words = std.mem.tokenizeScalar(u8, list, ',');
    while (words.next()) |word| if (std.meta.stringToEnum(Kind, std.mem.trim(u8, word, " \t\r\n"))) |kind| kinds.insert(kind);
    if (kinds.count() == 0) return null;
    return if (kinds.contains(.all)) .full else kinds;
}

pub fn answer(session: *targets.Session, arena: Allocator, command: *const json_rpc.Command) !void {
    if (std.mem.eql(u8, command.method, S.getUsageAndQuota.method)) return answerUsage(session, arena, command);
    if (std.mem.eql(u8, command.method, S.overrideQuotaForOrigin.method)) return answerQuota(session, arena, command);
    const by_key = std.mem.eql(u8, command.method, S.clearDataForStorageKey.method);
    const site, const list = if (by_key) read: {
        const params = params_reader.read(S.clearDataForStorageKey.Params, arena, command.params) catch |err| return refuse(session, command, .invalid_params, "Invalid parameters", @errorName(err));
        break :read .{ params.storageKey, params.storageTypes };
    } else read: {
        const params = params_reader.read(S.clearDataForOrigin.Params, arena, command.params) catch |err| return refuse(session, command, .invalid_params, "Invalid parameters", @errorName(err));
        break :read .{ params.origin, params.storageTypes };
    };
    const target = pageOf(session) orelse return refuse(session, command, .server_error, no_page, null);
    const key = (if (by_key) try storage_keys.read(arena, site) else try storage_keys.ofUrl(arena, site)) orelse
        return refuse(session, command, .invalid_params, if (by_key) "Unable to deserialize storage key" else try std.fmt.allocPrint(arena, "{s} is not a valid URL", .{site}), null);
    const kinds = kindsOf(list) orelse return refuse(session, command, .invalid_params, "No valid storage type specified", null);
    const named: clear_site_data.Named = .{
        .shared = .init(.{ .databases = kinds.contains(.indexeddb), .workers = kinds.contains(.service_workers), .caches = kinds.contains(.cache_storage), .files = kinds.contains(.file_systems) }),
        .areas = kinds.contains(.local_storage),
    };
    const context = target.context.group();
    // A Browser that has its storages to itself empties them on its own thread, and answers.
    const profile = context.profile orelse return Task.post(target.context.side, key, .{ .all = .{
        .named = named,
        .cookies = kinds.contains(.cookies),
        .reply = .{ .link = session.link.retain(), .id = command.id },
    } });
    if (kinds.contains(.cookies)) if (profile.scope.existing(cookiestore.CookieJar)) |jar| cookies.clearSite(jar, key);
    clear_site_data.clearOfProfile(profile.scope, key, named);
    if (named.areas) {
        const server: *Server = @ptrCast(@alignCast(session.server.?));
        for (server.contexts.items) |c| if (c.group() == context and !c.disposed and !c.retired and !c.crashed) try clearSessions(c.side, key);
    }
    const reply: Reply = .{ .link = session.link.retain(), .id = command.id };
    reply.ok(.{});
}

/// The browser's own session is of no context: Chrome 160 says "Internal error" to it.
const no_page = "Only a page's session has a site's storage";

fn pageOf(session: *targets.Session) ?*targets.Target {
    return if (session.kind == .page) session.target else null;
}

/// Storage.overrideQuotaForOrigin: what the site may have from now on, in the browser context of the session's page, or again what every site may.
/// The files that a site writes are refused past it, and estimate() says it; no other store of Crane's refuses anything yet.
fn answerQuota(session: *targets.Session, arena: Allocator, command: *const json_rpc.Command) !void {
    const params = params_reader.read(S.overrideQuotaForOrigin.Params, arena, command.params) catch |err| return refuse(session, command, .invalid_params, "Invalid parameters", @errorName(err));
    const target = pageOf(session) orelse return refuse(session, command, .server_error, no_page, null);
    const key = (try storage_keys.ofUrl(arena, params.origin)) orelse return refuse(session, command, .invalid_params, try std.fmt.allocPrint(arena, "{s} is not a valid URL", .{params.origin}), null);
    const quota: ?u64 = if (params.quotaSize) |size| quota: {
        if (!(size >= 0)) return refuse(session, command, .invalid_params, "Invalid quota", null);
        break :quota std.math.lossyCast(u64, size);
    } else null;
    const reply: Reply = .{ .link = session.link.retain(), .id = command.id };
    const profile = target.context.group().profile orelse return Task.post(target.context.side, key, .{ .quota = .{ .size = quota, .reply = reply } });
    setQuota(profile.scope, key, quota) catch |err| {
        reply.drop();
        return err;
    };
    reply.ok(.{});
}

fn setQuota(scope: *BrowserScope, key: StorageKey, quota: ?u64) !void {
    const serialized = try key.serialize(scope.allocator);
    defer scope.allocator.free(serialized);
    try (try scope.of(@import("storage").FileStore)).setQuota(serialized, quota);
}

fn answerUsage(session: *targets.Session, arena: Allocator, command: *const json_rpc.Command) !void {
    const params = params_reader.read(S.getUsageAndQuota.Params, arena, command.params) catch |err| return refuse(session, command, .invalid_params, "Invalid parameters", @errorName(err));
    const target = pageOf(session) orelse return refuse(session, command, .server_error, no_page, null);
    const key = (try storage_keys.ofUrl(arena, params.origin)) orelse return refuse(session, command, .invalid_params, try std.fmt.allocPrint(arena, "{s} is not a valid URL", .{params.origin}), null);
    const reply: dispatch.Reply(S.getUsageAndQuota) = .{ .link = session.link.retain(), .id = command.id };
    const profile = target.context.group().profile orelse return Task.post(target.context.side, key, .{ .usage = reply });
    const serialized = key.serialize(profile.allocator) catch |err| {
        reply.drop();
        return err;
    };
    const local = site_usage.localOf(profile.scope, serialized, false);
    // Behind what the pages have written, and not on this thread, which every client shares.
    if (profile.scope.existing(StorageSequence)) |sequence| if (sequence.isRunning()) {
        const job = profile.allocator.create(UsageJob) catch |err| {
            profile.allocator.free(serialized);
            reply.drop();
            return err;
        };
        job.* = .{ .allocator = profile.allocator, .scope = profile.scope, .key = serialized, .local = local, .reply = reply };
        return sequence.post(&job.job);
    };
    defer profile.allocator.free(serialized);
    sayUsage(profile.scope, serialized, local, reply);
}

/// On the storage sequence of a Profile, which ends after the server's last context of it.
const UsageJob = struct {
    job: @import("storage").sequence.Job = .{ .run = run, .drop = drop },
    allocator: Allocator,
    scope: *BrowserScope,
    /// OWNED.
    key: []u8,
    /// site_usage.localOf's.
    local: ?u64,
    reply: dispatch.Reply(S.getUsageAndQuota),

    fn run(job: *@import("storage").sequence.Job) void {
        const self: *UsageJob = @fieldParentPtr("job", job);
        sayUsage(self.scope, self.key, self.local, self.reply);
        self.end();
    }

    fn drop(job: *@import("storage").sequence.Job) void {
        const self: *UsageJob = @fieldParentPtr("job", job);
        self.reply.fail(.internal_error, "Internal error");
        self.end();
    }

    fn end(self: *UsageJob) void {
        const allocator = self.allocator;
        allocator.free(self.key);
        allocator.destroy(self);
    }
};

/// The kinds that Crane keeps. (Chrome 160 leaves localStorage out of the usage and the list.)
fn sayUsage(scope: *BrowserScope, key: []const u8, local: ?u64, reply: dispatch.Reply(S.getUsageAndQuota)) void {
    const its = site_usage.of(scope, key, local);
    reply.ok(.{
        .usage = @floatFromInt(its.total()),
        .quota = @floatFromInt(its.quota),
        .overrideActive = its.is_quota_set,
        .usageBreakdown = &.{
            .{ .storageType = .indexeddb, .usage = @floatFromInt(its.databases) },
            .{ .storageType = .cache_storage, .usage = @floatFromInt(its.caches) },
            .{ .storageType = .service_workers, .usage = @floatFromInt(its.workers) },
            .{ .storageType = .local_storage, .usage = @floatFromInt(its.local) },
            .{ .storageType = .file_systems, .usage = @floatFromInt(its.files) },
        },
    });
}

/// Both answer nothing: `{}`.
const Reply = dispatch.Reply(S.clearDataForOrigin);

fn refuse(session: *targets.Session, command: *const json_rpc.Command, code: json_rpc.Code, message: []const u8, data: ?[]const u8) void {
    dispatch.sendError(session.link, command.id, @backingInt(code), message, data);
}

/// The pages of `side`'s Browser have no session storage of `key` any more once their thread comes
/// to it. (A page whose process has gone meanwhile has none.)
pub fn clearSessions(side: *BrowserSide, key: StorageKey) Allocator.Error!void {
    if (side.remote) |remote| return remote.tell(.{ .clear_sessions = .{ .origin = key.origin, .top_level_site = key.top_level_site, .has_cross_site_ancestor = key.has_cross_site_ancestor } }) catch {};
    return Task.post(side, key, .sessions);
}

/// On the thread of the Browser of `side`, in the order of what its sessions are sent.
const Task = struct {
    side: *BrowserSide,
    /// OWNED.
    key: StorageKey,
    what: What,

    const What = union(enum) {
        /// Its Profile's have gone.
        sessions,
        all: struct { named: clear_site_data.Named, cookies: bool, reply: Reply },
        /// How much there is of it, in a Browser that has its storages to itself.
        usage: dispatch.Reply(S.getUsageAndQuota),
        /// What it may have, in such a Browser.
        quota: struct { size: ?u64, reply: Reply },
    };

    fn post(side: *BrowserSide, key: StorageKey, what: What) Allocator.Error!void {
        errdefer switch (what) {
            .sessions => {},
            .all => |all| all.reply.drop(),
            .usage => |reply| reply.drop(),
            .quota => |quota| quota.reply.drop(),
        };
        const self = try side.allocator.create(Task);
        errdefer side.allocator.destroy(self);
        self.* = .{ .side = side, .key = try key.clone(side.allocator), .what = what };
        _ = side.retain();
        // A Browser that is gone drops it, which answers.
        _ = host_bridge.postSessionMessage(side.host, self, run, drop);
    }

    fn run(context: ?*anyopaque, b: *host_bridge.Browser) void {
        const self: *Task = @ptrCast(@alignCast(context.?));
        defer self.end();
        switch (self.what) {
            .sessions => clear_site_data.clearSessionsOf(b.scope, self.key),
            .all => |all| {
                if (all.cookies) cookies.clearSite(b.cookie_jar, self.key);
                clear_site_data.clearOfBrowser(b.scope, self.key, all.named);
                all.reply.ok(.{});
            },
            .quota => |quota| if (setQuota(b.scope, self.key, quota.size)) quota.reply.ok(.{}) else |_| quota.reply.fail(.internal_error, "Out of memory"),
            .usage => |reply| {
                const serialized = self.key.serialize(self.side.allocator) catch return reply.fail(.internal_error, "Out of memory");
                defer self.side.allocator.free(serialized);
                sayUsage(b.scope, serialized, site_usage.localOf(b.scope, serialized, true), reply);
            },
        }
    }

    fn drop(context: ?*anyopaque) void {
        const self: *Task = @ptrCast(@alignCast(context.?));
        defer self.end();
        switch (self.what) {
            .sessions => {},
            .all => |all| all.reply.fail(.internal_error, "Internal error"),
            .usage => |reply| reply.fail(.internal_error, "Internal error"),
            .quota => |quota| quota.reply.fail(.internal_error, "Internal error"),
        }
    }

    fn end(self: *Task) void {
        const side = self.side;
        self.key.deinit();
        side.allocator.destroy(self);
        side.release();
    }
};
