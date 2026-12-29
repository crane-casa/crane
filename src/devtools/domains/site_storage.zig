//! Storage.clearDataForOrigin and clearDataForStorageKey, on the devtools thread (GitHub #1737):
//! a client empties what it names of a site, as a response's Clear-Site-Data does
//! (src/browser/clear_site_data.zig). Lighthouse sends the first before it loads a page.
//!
//! Chrome's StorageHandler (content/browser/devtools/protocol/storage_handler.cc) answers them in
//! the browser's process, for the storage partition of the session's page. Its answers, and what
//! each kind takes: wpt-results/lanes/cmds1/evidence/clearsite1737/chrome160.txt. Firefox and
//! Safari have no such commands.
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
const S = protocol.Storage;

pub fn takes(method: []const u8) bool {
    return std.mem.eql(u8, method, S.clearDataForOrigin.method) or std.mem.eql(u8, method, S.clearDataForStorageKey.method);
}

/// The protocol's StorageType, as far as there is something of it, or a client that names all it
/// knows names it: Crane keeps neither files (navigator.storage.getDirectory()) nor shaders.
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
    const by_key = std.mem.eql(u8, command.method, S.clearDataForStorageKey.method);
    const site, const list = if (by_key) read: {
        const params = params_reader.read(S.clearDataForStorageKey.Params, arena, command.params) catch |err| return refuse(session, command, .invalid_params, "Invalid parameters", @errorName(err));
        break :read .{ params.storageKey, params.storageTypes };
    } else read: {
        const params = params_reader.read(S.clearDataForOrigin.Params, arena, command.params) catch |err| return refuse(session, command, .invalid_params, "Invalid parameters", @errorName(err));
        break :read .{ params.origin, params.storageTypes };
    };
    // The browser's own session is of no context: Chrome 160 says "Internal error" to it.
    const target = (if (session.kind == .page) session.target else null) orelse return refuse(session, command, .server_error, "Only a page's session has a site's storage", null);
    const key = (if (by_key) try storage_keys.read(arena, site) else try storage_keys.ofUrl(arena, site)) orelse
        return refuse(session, command, .invalid_params, if (by_key) "Unable to deserialize storage key" else try std.fmt.allocPrint(arena, "{s} is not a valid URL", .{site}), null);
    const kinds = kindsOf(list) orelse return refuse(session, command, .invalid_params, "No valid storage type specified", null);
    const named: clear_site_data.Named = .{
        .shared = .init(.{ .databases = kinds.contains(.indexeddb), .workers = kinds.contains(.service_workers), .caches = kinds.contains(.cache_storage) }),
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
        const server: *Server = @ptrCast(@alignCast(session.server));
        for (server.contexts.items) |c| if (c.group() == context and !c.disposed and !c.retired and !c.crashed) try clearSessions(c.side, key);
    }
    const reply: Reply = .{ .link = session.link.retain(), .id = command.id };
    reply.ok(.{});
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
    };

    fn post(side: *BrowserSide, key: StorageKey, what: What) Allocator.Error!void {
        errdefer switch (what) {
            .sessions => {},
            .all => |all| all.reply.drop(),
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
        }
    }

    fn drop(context: ?*anyopaque) void {
        const self: *Task = @ptrCast(@alignCast(context.?));
        defer self.end();
        switch (self.what) {
            .sessions => {},
            .all => |all| all.reply.fail(.internal_error, "Internal error"),
        }
    }

    fn end(self: *Task) void {
        const side = self.side;
        self.key.deinit();
        side.allocator.destroy(self);
        side.release();
    }
};
