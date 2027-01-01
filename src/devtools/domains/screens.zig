//! The screens of the browser, for a client that tests a page on two of them (GitHub #2377): Emulation.getScreenInfos, addScreen and removeScreen, on the
//! browser's session and a page's. The first is the platform's, which script sees today; the others are what clients have added, of every browser context, as
//! long as the browser runs or until one takes them away. Each Browser has them too (html.screen_info), for the windows that stand on them: a window that is
//! maximized there is as large as that screen's available part, and its page's `screen` is that one.
//!
//! The members, what an unknown id and another angle are refused with, and that the first screen stays: as Chrome 160.0.8195.19 answered. A size below one
//! pixel and a scale that is none are refused, where Chrome makes a screen of nothing, or one of twice the size. Firefox and Safari have no such protocol.
//! `updateScreen` and `setPrimaryScreen` are not here yet.

const std = @import("std");
const platform = @import("platform");
const html = @import("html");
const host_bridge = @import("../host_bridge.zig");
const protocol = @import("../protocol/root.zig");
const targets = @import("../targets.zig");
const BrowserSide = @import("../browser_side.zig").BrowserSide;
const Server = @import("../server.zig").Server;

const E = protocol.Emulation;
const Allocator = std.mem.Allocator;
const Placed = html.screen_info.Placed;

/// What the server keeps, on its own thread: one owner for all that are beside the platform's own.
pub const Screens = struct {
    list: std.ArrayList(One) = .empty,
    /// The first is the platform's.
    last_id: u32 = 1,

    const One = struct {
        id: u32,
        /// OWNED.
        label: []const u8,
        is_internal: bool,
        placed: Placed,
    };

    pub fn deinit(self: *Screens, allocator: Allocator) void {
        for (self.list.items) |*one| allocator.free(one.label);
        self.list.deinit(allocator);
    }
};

fn screensOf(session: *targets.Session) *Screens {
    const server: *Server = @ptrCast(@alignCast(session.server.?));
    return &server.screens;
}

/// Whether `method` is one of these, which no page's thread has a part in.
pub fn has(method: []const u8) bool {
    for ([_][]const u8{ E.getScreenInfos.method, E.addScreen.method, E.removeScreen.method }) |its| if (std.mem.eql(u8, its, method)) return true;
    return false;
}

pub fn getScreenInfos(session: *targets.Session, _: E.getScreenInfos.Params) !E.getScreenInfos.Result {
    const arena = session.arena.?;
    const screens = screensOf(session);
    const out = try arena.alloc(E.ScreenInfo, 1 + screens.list.items.len);
    const first = platform.primaryScreen();
    out[0] = try infoOf(arena, 1, "", false, &.{ .left = 0, .top = 0, .avail_left = 0, .avail_top = 0, .screen = first }, out.len > 1);
    for (screens.list.items, out[1..]) |*one, *info| info.* = try infoOf(arena, one.id, one.label, one.is_internal, &one.placed, true);
    return .{ .screenInfos = out };
}

fn infoOf(arena: Allocator, id: u32, label: []const u8, is_internal: bool, placed: *const Placed, is_extended: bool) !E.ScreenInfo {
    const screen = &placed.screen;
    return .{
        .left = placed.left,
        .top = placed.top,
        .width = screen.width,
        .height = screen.height,
        .availLeft = placed.avail_left,
        .availTop = placed.avail_top,
        .availWidth = screen.avail_width,
        .availHeight = screen.avail_height,
        .devicePixelRatio = screen.device_pixel_ratio,
        .orientation = .{ .angle = screen.orientation_angle, .type = switch (screen.orientation) {
            .portrait_primary => .portraitPrimary,
            .portrait_secondary => .portraitSecondary,
            .landscape_primary => .landscapePrimary,
            .landscape_secondary => .landscapeSecondary,
        } },
        .colorDepth = screen.color_depth,
        .isExtended = is_extended,
        .isInternal = is_internal,
        .isPrimary = id == 1,
        .label = label,
        .id = try std.fmt.allocPrint(arena, "{d}", .{id}),
    };
}

/// (Farther than any machine's screens reach, and near enough that no sum of two is too large for script's `long`.)
const furthest = 1 << 24;

pub fn addScreen(session: *targets.Session, params: E.addScreen.Params) !E.addScreen.Result {
    const server: *Server = @ptrCast(@alignCast(session.server.?));
    const angle = params.rotation orelse 0;
    if (angle != 0 and angle != 90 and angle != 180 and angle != 270) return fail(session, "Invalid screen rotation: {d}", .{angle});
    const ratio = params.devicePixelRatio orelse 1;
    if (!(ratio >= 0.01 and ratio <= 100)) return fail(session, "Invalid screen device pixel ratio: {d}", .{ratio});
    // The size is said in the device's pixels, and what script sees is in CSS pixels.
    const width = scaled(params.width, ratio) orelse return fail(session, "Invalid screen size: {d}x{d}", .{ params.width, params.height });
    const height = scaled(params.height, ratio) orelse return fail(session, "Invalid screen size: {d}x{d}", .{ params.width, params.height });
    const x = std.math.lossyCast(i32, params.left);
    const y = std.math.lossyCast(i32, params.top);
    if (@abs(x) > furthest or @abs(y) > furthest) return fail(session, "Invalid screen position: {d},{d}", .{ params.left, params.top });
    const insets: E.WorkAreaInsets = params.workAreaInsets orelse .{};
    const left = inset(insets.left, width);
    const top = inset(insets.top, height);
    const depth = std.math.cast(u32, params.colorDepth orelse 24) orelse return fail(session, "Invalid screen color depth: {d}", .{params.colorDepth.?});
    const screens = &server.screens;
    const label = try server.allocator.dupe(u8, params.label orelse "");
    errdefer server.allocator.free(label);
    try screens.list.append(server.allocator, .{
        .id = screens.last_id + 1,
        .label = label,
        .is_internal = params.isInternal orelse false,
        .placed = .{
            .left = x,
            .top = y,
            .avail_left = x + left,
            .avail_top = y + top,
            .screen = .{
                .width = width,
                .height = height,
                .avail_width = width - left - inset(insets.right, width - left),
                .avail_height = height - top - inset(insets.bottom, height - top),
                .color_depth = depth,
                .pixel_depth = depth,
                .device_pixel_ratio = ratio,
                .orientation = orientationOf(width, height, angle),
                .orientation_angle = @intCast(angle),
            },
        },
    });
    screens.last_id += 1;
    tellAll(server);
    const one = &screens.list.items[screens.list.items.len - 1];
    return .{ .screenInfo = try infoOf(session.arena.?, one.id, one.label, one.is_internal, &one.placed, true) };
}

fn fail(session: *targets.Session, comptime words: []const u8, args: anytype) error{Protocol} {
    var text: [160]u8 = undefined;
    return session.failWithCode(.invalid_params, std.fmt.bufPrint(&text, words, args) catch "Invalid screen parameters");
}

fn scaled(pixels: i64, ratio: f64) ?i32 {
    const size = @round(@as(f64, @floatFromInt(pixels)) / ratio);
    return if (size >= 1 and size <= furthest) std.math.lossyCast(i32, size) else null;
}

/// How much of `whole` is taken by a bar at one side.
fn inset(asked: ?i64, whole: i32) i32 {
    return @intCast(std.math.clamp(asked orelse 0, 0, whole));
}

/// Screen Orientation, "the current screen orientation type and angle": "primary" is how the device is held as a rule, at the angle 0, and a quarter turn from it.
fn orientationOf(width: i32, height: i32, angle: i64) platform.OrientationType {
    const is_first = angle < 180;
    if (width > height) return if (is_first) .landscape_primary else .landscape_secondary;
    return if (is_first) .portrait_primary else .portrait_secondary;
}

pub fn removeScreen(session: *targets.Session, params: E.removeScreen.Params) !E.removeScreen.Result {
    const server: *Server = @ptrCast(@alignCast(session.server.?));
    const id = std.fmt.parseInt(u32, params.screenId, 10) catch 0;
    if (id == 1) return session.failWithCode(.invalid_params, "Cannot remove the primary screen");
    const list = &server.screens.list;
    for (list.items, 0..) |*one, at| if (one.id == id) {
        server.allocator.free(one.label);
        _ = list.orderedRemove(at);
        tellAll(server);
        return .{};
    };
    var name = params.screenId;
    if (name.len > 100) name = name[0..100];
    return fail(session, "Invalid screen id: {s}", .{name});
}

fn tellAll(server: *Server) void {
    for (server.contexts.items) |context| if (!context.disposed and !context.retired and !context.crashed) say(server, context.side);
}

/// The Browser of `side` begins: it has the screens that there are.
pub fn began(server: *Server, side: *BrowserSide) void {
    if (server.screens.list.items.len != 0) say(server, side);
}

fn say(server: *Server, side: *BrowserSide) void {
    const items = server.screens.list.items;
    const list = server.allocator.alloc(Placed, items.len) catch return;
    defer server.allocator.free(list);
    for (items, list) |*one, *into| into.* = one.placed;
    if (side.remote) |remote| remote.tell(.{ .screens = list }) catch {} else Task.post(side, list);
}

/// The window's loop has them before what comes behind the client's answer: a tab in a window on one of them.
pub const Task = struct {
    side: *BrowserSide,
    list: []const Placed,

    pub fn post(side: *BrowserSide, list: []const Placed) void {
        const kept = side.allocator.dupe(Placed, list) catch return;
        const task = side.allocator.create(Task) catch return side.allocator.free(kept);
        task.* = .{ .side = side.retain(), .list = kept };
        _ = host_bridge.postSessionMessage(side.host, task, run, drop);
    }

    fn run(context: ?*anyopaque, browser: *host_bridge.Browser) void {
        const task: *Task = @ptrCast(@alignCast(context.?));
        defer drop(context);
        html.screen_info.setOthers(browser.scope, task.list) catch {};
    }

    fn drop(context: ?*anyopaque) void {
        const task: *Task = @ptrCast(@alignCast(context.?));
        const side = task.side;
        side.allocator.free(task.list);
        side.allocator.destroy(task);
        side.release();
    }
};
