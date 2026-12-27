//! Browser.grantPermissions, Browser.setPermission and Browser.resetPermissions, on the
//! devtools thread (GitHub #1001): what Playwright's `context.grantPermissions()` and
//! `clearPermissions()`, and Puppeteer's `overridePermissions()`, `setPermission()` and
//! `clearPermissionOverrides()` send on the browser session, naming their context.
//!
//! Chrome's BrowserHandler (content/browser/devtools/protocol/browser_handler.cc, Chrome
//! 160.0.8195.19; BSD-3, reproduced, not copied): its checks, their order and its words. The
//! answers were asked of it (wpt-results/lanes/cmds1/evidence/permissions/).
//!
//! What they set are the overrides of the context's permission store, which
//! `permissions.query` and the features ask before their default: every renderer of the
//! context shares its Profile's, reached from here; a context with one Browser and no
//! Profile has that Browser's, on its thread. They end with the session that set one, all
//! of the context's at once, as BrowserHandler::Disable resets them.

const std = @import("std");
const permissions = @import("permissions");
const protocol = @import("../protocol/root.zig");
const params_reader = @import("../params.zig");
const dispatch = @import("../dispatch.zig");
const json_rpc = @import("../json_rpc.zig");
const ids = @import("../ids.zig");
const targets = @import("../targets.zig");
const host_bridge = @import("../host_bridge.zig");
const browser_side = @import("../browser_side.zig");
const Server = @import("../server.zig").Server;
const Session = targets.Session;
const PermissionDescriptor = permissions.PermissionDescriptor;
const PermissionType = protocol.Browser.PermissionType;

const log = std.log.scoped(.devtools);

const Which = enum { grantPermissions, setPermission, resetPermissions };

/// The params as crdtp decodes them: a string where the protocol has an enum, for the
/// handler answers an unknown one with its name.
const Grant = struct { permissions: []const []const u8, origin: ?[]const u8 = null, browserContextId: ?[]const u8 = null };
const Set = struct { permission: protocol.Browser.PermissionDescriptor, setting: []const u8, origin: ?[]const u8 = null, embeddedOrigin: ?[]const u8 = null, browserContextId: ?[]const u8 = null };
const Reset = struct { browserContextId: ?[]const u8 = null };

/// The three answer with an empty result.
const Answer = dispatch.Reply(struct {
    pub const method = "Browser.setPermission";
    pub const Result = struct {};
});

/// dispatch.zig's raw entry of the Browser domain, for these three.
pub fn dispatchRaw(session: *Session, method: []const u8, raw: []const u8) bool {
    const which = std.meta.stringToEnum(Which, method["Browser.".len..]) orelse return false;
    var arena_state = std.heap.ArenaAllocator.init(session.link.allocator);
    defer arena_state.deinit();
    const parsed = json_rpc.parse(arena_state.allocator(), raw) catch {
        dispatch.sendError(session.link, null, @backingInt(json_rpc.Code.internal_error), "Out of memory", null);
        return true;
    };
    const command = switch (parsed) {
        .failure => |f| {
            dispatch.sendError(session.link, f.id, @backingInt(f.code), f.message, null);
            return true;
        },
        .command => |c| c,
    };
    answer(session, arena_state.allocator(), which, &command) catch |err| switch (err) {
        error.Protocol => dispatch.sendError(session.link, command.id, session.failure.code, session.failure.message(), null),
        error.OutOfMemory => dispatch.sendError(session.link, command.id, @backingInt(json_rpc.Code.internal_error), "Out of memory", null),
    };
    return true;
}

fn answer(session: *Session, arena: std.mem.Allocator, which: Which, command: *const json_rpc.Command) error{ Protocol, OutOfMemory }!void {
    const server: *Server = @ptrCast(@alignCast(session.server));
    const asked: struct { context: *targets.Context, change: Change } = switch (which) {
        .grantPermissions => asked: {
            const params = try decode(Grant, session, arena, command);
            const context = try contextOf(session, arena, params.browserContextId);
            var granted: std.EnumSet(PermissionType) = .empty;
            for (params.permissions) |name| granted.insert(std.meta.stringToEnum(PermissionType, name) orelse return refuse(session, arena, "Unknown permission type: {s}", name));
            sayUnused(server, granted);
            break :asked .{ .context = context, .change = .{ .keys = try keysOf(session, arena, params.origin, null), .what = .{ .grant = granted } } };
        },
        .setPermission => asked: {
            const params = try decode(Set, session, arena, command);
            const context = try contextOf(session, arena, params.browserContextId);
            const named = try typeNamed(session, arena, params.permission);
            const state = permissions.PermissionState.fromString(params.setting) orelse return refuse(session, arena, "Unknown permission setting: {s}", params.setting);
            const keys = try keysOf(session, arena, params.origin, params.embeddedOrigin);
            if (state == .granted) sayUnused(server, .initOne(named));
            break :asked .{ .context = context, .change = .{ .keys = keys, .what = .{ .set = .{ .descriptors = descriptorsOf(named), .state = state } } } };
        },
        .resetPermissions => .{ .context = try contextOf(session, arena, (try decode(Reset, session, arena, command)).browserContextId), .change = .{ .what = .reset } },
    };
    if (which != .resetPermissions) try remember(server, session, asked.context);
    try asked.change.make(asked.context, .{ .link = session.link.retain(), .id = command.id });
}

fn decode(comptime Params: type, session: *Session, arena: std.mem.Allocator, command: *const json_rpc.Command) error{Protocol}!Params {
    return params_reader.read(Params, arena, command.params) catch return session.failWithCode(.invalid_params, "Invalid parameters");
}

fn refuse(session: *Session, arena: std.mem.Allocator, comptime text: []const u8, name: []const u8) error{ Protocol, OutOfMemory } {
    return session.failWithCode(.invalid_params, try std.fmt.allocPrint(arena, text, .{name}));
}

/// BrowserHandler::FindBrowserContext.
fn contextOf(session: *Session, arena: std.mem.Allocator, id: ?[]const u8) error{ Protocol, OutOfMemory }!*targets.Context {
    const server: *Server = @ptrCast(@alignCast(session.server));
    return server.findContext(id) orelse {
        if (id) |named| return refuse(session, arena, "Failed to find browser context for id {s}", named);
        return session.fail("Browser context management is not supported.");
    };
}

/// The permission keys of the origin of `url`, for what `embedded` (null: the same
/// origin) has in it; every origin's where a client names none.
fn keysOf(session: *Session, arena: std.mem.Allocator, url: ?[]const u8, embedded: ?[]const u8) error{ Protocol, OutOfMemory }!permissions.OverrideStore.Keys {
    const top = try Site.of(session, arena, url orelse return .{});
    const requester = if (embedded) |named| try Site.of(session, arena, named) else top;
    return .{ .origin = top.origin, .sites = try std.mem.concat(arena, u8, &.{ top.site, "\x00", requester.site }) };
}

/// An origin that a client names by a URL of it, and its site.
const Site = struct {
    origin: []const u8,
    site: []const u8,

    fn of(session: *Session, arena: std.mem.Allocator, url: []const u8) error{ Protocol, OutOfMemory }!Site {
        const origin = @import("fetch").internal.origins.serializedOriginOf(arena, url) catch return error.OutOfMemory;
        const site = if (std.mem.eql(u8, origin, "null")) error.InvalidOrigin else @import("html").agent_clusters.siteOf(arena, origin);
        return .{ .origin = origin, .site = site catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else session.failWithCode(.invalid_params, "Permission can't be granted to opaque origins.") };
    }
};

/// The permissions of Crane that each of Chrome's types stands for. A type of a feature
/// that Crane does not have - VR, payment handlers, the pointer's lock - is none: a client
/// may name it, and no page can ask for it (`sayUnused`).
const descriptors: std.enums.EnumFieldStruct(PermissionType, []const PermissionDescriptor, null) = .{
    .geolocation = &.{.simple(.geolocation)},
    // One permission in Chrome and in Firefox. A page's query() is answered for both kinds
    // of push alike, whatever it says of what the user sees.
    .notifications = &.{ .simple(.notifications), .push(true), .push(false) },
    .midi = &.{.midi(false)},
    .midiSysex = &.{.midi(true)},
    .audioCapture = &.{.simple(.microphone)},
    .videoCapture = &.{.camera(false)},
    .cameraPanTiltZoom = &.{.camera(true)},
    .durableStorage = &.{.simple(.persistent_storage)},
    .storageAccess = &.{.simple(.storage_access)},
    .topLevelStorageAccess = &.{.simple(.top_level_storage_access)},
    .clipboardReadWrite = &.{.simple(.clipboard_read)},
    .clipboardSanitizedWrite = &.{.simple(.clipboard_write)},
    .backgroundFetch = &.{.simple(.background_fetch)},
    .backgroundSync = &.{.simple(.background_sync)},
    .periodicBackgroundSync = &.{.simple(.periodic_background_sync)},
    .sensors = &.{ .simple(.accelerometer), .simple(.gyroscope), .simple(.magnetometer), .simple(.ambient_light_sensor) },
    .displayCapture = &.{.simple(.display_capture)},
    .idleDetection = &.{.simple(.idle_detection)},
    .localFonts = &.{.simple(.local_fonts)},
    .nfc = &.{.simple(.nfc)},
    .speakerSelection = &.{.simple(.speaker_selection)},
    .wakeLockScreen = &.{.simple(.screen_wake_lock)},
    .windowManagement = &.{.simple(.window_management)},
    // Local Network Access (GitHub #1168); localNetworkAccess is the older name, of both.
    .localNetwork = &.{.simple(.local_network)},
    .loopbackNetwork = &.{.simple(.loopback_network)},
    .localNetworkAccess = &.{ .simple(.local_network), .simple(.loopback_network) },
    .ar = &.{},
    .automaticFullscreen = &.{},
    .capturedSurfaceControl = &.{},
    .handTracking = &.{},
    .keyboardLock = &.{},
    .paymentHandler = &.{},
    .pointerLock = &.{},
    .protectedMediaIdentifier = &.{},
    .smartCard = &.{},
    .vr = &.{},
    .wakeLockSystem = &.{},
    .webAppInstallation = &.{},
    .webPrinting = &.{},
};

fn descriptorsOf(granted: PermissionType) []const PermissionDescriptor {
    return switch (granted) {
        inline else => |one| @field(descriptors, @tagName(one)),
    };
}

/// `granted` are what a client grants: the ones of a feature that Crane does not have
/// are answered with success, for Chrome's command knows them and an error would end a
/// client that grants one list to every context, and a line in the log says why nothing
/// comes of them ([ruling cmds1-41]) - once for each while the server runs.
fn sayUnused(server: *Server, granted: std.EnumSet(PermissionType)) void {
    var unused = granted.differenceWith(server.unused_permissions_told);
    var each = granted.iterator();
    while (each.next()) |one| for (descriptorsOf(one)) |descriptor| {
        if (permissions.query.supports(descriptor.name)) unused.remove(one);
    };
    if (unused.count() == 0) return;
    server.unused_permissions_told.setUnion(unused);
    // Every name together, with a comma after each.
    var names: [@typeInfo(PermissionType).@"enum".field_names.len * 28]u8 = undefined;
    var text: std.Io.Writer = .fixed(&names);
    each = unused.iterator();
    while (each.next()) |one| text.print("{s}{t}", .{ if (text.end == 0) "" else ", ", one }) catch break;
    log.warn("devtools: a client grants {s}: Crane has no such feature, so no page can use it", .{text.buffered()});
}

/// browser_handler.cc PermissionDescriptorToPermissionType: the names of the Permissions
/// API's descriptors, as the type each is of.
fn typeNamed(session: *Session, arena: std.mem.Allocator, descriptor: protocol.Browser.PermissionDescriptor) error{ Protocol, OutOfMemory }!PermissionType {
    const names: std.StaticStringMap(PermissionType) = comptime .initComptime(.{
        .{ "geolocation", .geolocation },
        .{ "camera", .videoCapture },
        .{ "microphone", .audioCapture },
        .{ "notifications", .notifications },
        .{ "persistent-storage", .durableStorage },
        .{ "push", .notifications },
        .{ "midi", .midi },
        .{ "background-sync", .backgroundSync },
        .{ "ambient-light-sensor", .sensors },
        .{ "accelerometer", .sensors },
        .{ "gyroscope", .sensors },
        .{ "magnetometer", .sensors },
        .{ "clipboard-read", .clipboardReadWrite },
        .{ "clipboard-write", .clipboardSanitizedWrite },
        .{ "payment-handler", .paymentHandler },
        .{ "background-fetch", .backgroundFetch },
        .{ "idle-detection", .idleDetection },
        .{ "periodic-background-sync", .periodicBackgroundSync },
        .{ "screen-wake-lock", .wakeLockScreen },
        .{ "system-wake-lock", .wakeLockSystem },
        .{ "nfc", .nfc },
        .{ "window-management", .windowManagement },
        .{ "local-fonts", .localFonts },
        .{ "display-capture", .displayCapture },
        .{ "storage-access", .storageAccess },
        .{ "captured-surface-control", .capturedSurfaceControl },
        .{ "speaker-selection", .speakerSelection },
        .{ "keyboard-lock", .keyboardLock },
        .{ "pointer-lock", .pointerLock },
        .{ "fullscreen", .automaticFullscreen },
        .{ "web-app-installation", .webAppInstallation },
        .{ "local-network-access", .localNetworkAccess },
        .{ "local-network", .localNetwork },
        .{ "loopback-network", .loopbackNetwork },
    });
    const named = names.get(descriptor.name) orelse return refuse(session, arena, "Invalid PermissionDescriptor name: {s}", descriptor.name);
    if (std.mem.eql(u8, descriptor.name, "push") and descriptor.userVisibleOnly != true) return session.failWithCode(.invalid_params, "Push Permission without userVisibleOnly:true isn't supported");
    if (named == .automaticFullscreen and descriptor.allowWithoutGesture != true) return session.failWithCode(.invalid_params, "Fullscreen Permission only supports allowWithoutGesture:true");
    return switch (named) {
        .videoCapture => if (descriptor.panTiltZoom == true) .cameraPanTiltZoom else .videoCapture,
        .midi => if (descriptor.sysex == true) .midiSysex else .midi,
        .clipboardSanitizedWrite => if (descriptor.allowWithoutSanitization == true) .clipboardReadWrite else .clipboardSanitizedWrite,
        else => named,
    };
}

/// What one command does to its context's store.
const Change = struct {
    keys: permissions.OverrideStore.Keys = .{},
    what: union(enum) {
        /// These are granted, and every other permission is denied.
        grant: std.EnumSet(PermissionType),
        set: struct { descriptors: []const PermissionDescriptor, state: permissions.PermissionState },
        reset,
    },

    /// Make it in `context`'s store, and answer.
    fn make(self: Change, context: *targets.Context, reply: Answer) error{OutOfMemory}!void {
        errdefer reply.drop();
        // The Profile's store is locked, and asked on any thread: a page that is at work
        // does not hold the answer up, as Chrome's browser process gives it.
        if (context.profile) |profile| return self.makeIn(profile.scope, reply);
        try Task.post(context.side, self, reply);
    }

    fn makeIn(self: Change, scope: anytype, reply: ?Answer) error{OutOfMemory}!void {
        const store = try scope.of(permissions.BrowserStore);
        switch (self.what) {
            .grant => |types| {
                // Each type is of four permissions at the most.
                var granted: std.ArrayListUnmanaged(PermissionDescriptor) = .empty;
                defer granted.deinit(store.allocator);
                var each = types.iterator();
                while (each.next()) |one| try granted.appendSlice(store.allocator, descriptorsOf(one));
                (try store.grantAlone(self.keys, granted.items)).release();
            },
            .set => |set| for (set.descriptors) |descriptor| (try store.set(self.keys.of(descriptor.name), descriptor, set.state)).release(),
            .reset => (try store.resetOverrides()).release(),
        }
        if (reply) |r| r.ok(.{});
    }
};

/// A change in the store of a Browser with no Profile, on its thread.
const Task = struct {
    side: *browser_side.BrowserSide,
    change: Change,
    reply: ?Answer,

    fn post(side: *browser_side.BrowserSide, change: Change, reply: ?Answer) error{OutOfMemory}!void {
        const task = try side.allocator.create(Task);
        errdefer side.allocator.destroy(task);
        task.* = .{ .side = side.retain(), .change = change, .reply = reply };
        errdefer side.release();
        task.change.keys.origin = try side.allocator.dupe(u8, change.keys.origin);
        errdefer side.allocator.free(task.change.keys.origin);
        task.change.keys.sites = try side.allocator.dupe(u8, change.keys.sites);
        // In a pause of the thread's too. A Browser that is gone drops the
        // task, which answers.
        _ = host_bridge.postSessionMessage(side.host, task, run, drop);
    }

    fn run(context: ?*anyopaque, browser: *host_bridge.Browser) void {
        const task: *Task = @ptrCast(@alignCast(context.?));
        defer task.free();
        task.change.makeIn(browser.scope, task.reply) catch if (task.reply) |reply| reply.fail(.internal_error, "Out of memory");
    }

    fn drop(context: ?*anyopaque) void {
        const task: *Task = @ptrCast(@alignCast(context.?));
        defer task.free();
        if (task.reply) |reply| reply.fail(.internal_error, "Internal error");
    }

    fn free(task: *Task) void {
        const side = task.side;
        defer side.release();
        side.allocator.free(task.change.keys.origin);
        side.allocator.free(task.change.keys.sites);
        side.allocator.destroy(task);
    }
};

/// `session` has set an override in `context` (BrowserHandler::
/// contexts_with_overridden_permissions_).
fn remember(server: *Server, session: *Session, context: *const targets.Context) error{OutOfMemory}!void {
    for (session.permission_contexts.items) |one| if (one.eql(context.id.slice())) return;
    try session.permission_contexts.append(server.allocator, context.id);
}

/// `session` ends: the contexts in which it set an override have none.
pub fn sessionEnded(server: *Server, session: *Session) void {
    defer session.permission_contexts.clearAndFree(server.allocator);
    for (session.permission_contexts.items) |id| {
        const context = server.findContext(id.slice()) orelse continue;
        const change: Change = .{ .what = .reset };
        if (context.profile) |profile| change.makeIn(profile.scope, null) catch {} else Task.post(context.side, change, null) catch {};
    }
}
