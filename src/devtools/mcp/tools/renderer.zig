//! MCP tools about what is seen of a page: `take_screenshot`
//! (screenshot.ts of chrome-devtools-mcp 1.17.0, Apache-2.0,
//! THIRD_PARTY_NOTICES.md; GitHub #717), and those that Crane has no part for
//! yet: `screencast_start`, `screencast_stop`, `performance_start_trace`,
//! `performance_stop_trace` and `performance_analyze_insight`.
//!
//! All are in the default `tools/list` with chrome-devtools-mcp v1.13.0's exact
//! schemas (`schemas/tools.json`), so that clients find the whole tool surface
//! but Chrome's own `lighthouse_audit`. A call of the last five is a clear MCP
//! tool error, never `"Tool <name> not found"`. Crane never calls Google's CrUX
//! API.

const std = @import("std");
const registry = @import("../tools.zig");
const Context = registry.Context;
const Tool = registry.Tool;
const session_mod = @import("../session.zig");
const elements = @import("../elements.zig");
const Page = session_mod.Page;
const Response = @import("../response.zig").Response;

pub const list = [_]Tool{
    .{ .name = "performance_analyze_insight", .page_tool = true, .blocked_by_dialog = false, .run = performanceAnalyzeInsight },
    .{ .name = "performance_start_trace", .page_tool = true, .blocked_by_dialog = true, .files = &.{.{ .name = "filePath" }}, .run = performanceStartTrace },
    .{ .name = "performance_stop_trace", .page_tool = true, .blocked_by_dialog = true, .files = &.{.{ .name = "filePath" }}, .run = performanceStopTrace },
    .{ .name = "screencast_start", .page_tool = true, .blocked_by_dialog = true, .files = &.{.{ .name = "filePath" }}, .run = screencastStart },
    .{ .name = "screencast_stop", .page_tool = true, .blocked_by_dialog = true, .run = screencastStop },
    .{ .name = "take_screenshot", .page_tool = true, .blocked_by_dialog = true, .files = &.{.{ .name = "filePath" }}, .run = takeScreenshot },
};

fn takeScreenshot(ctx: *Context, args: std.json.ObjectMap, page: ?*Page, response: *Response) anyerror!void {
    const uid = registry.stringArg(args, "uid");
    const full_page = registry.boolArg(args, "fullPage") orelse false;
    if (uid != null and full_page) return ctx.fail("Providing both \"uid\" and \"fullPage\" is not allowed.", .{});
    const format = registry.stringArg(args, "format") orelse ctx.session.screenshot_format orelse "png";
    const text = try asText(ctx, page.?, .{
        .format = format,
        .quality = if (registry.numberArg(args, "quality")) |q| q else if (ctx.session.screenshot_quality) |q| @floatFromInt(q) else null,
        .uid = uid,
        .full_page = full_page,
    });
    if (uid) |its| {
        try response.line("Took a screenshot of node with uid \"{s}\".", .{its});
    } else if (full_page) {
        try response.line("Took a screenshot of the full current page.", .{});
    } else try response.line("Took a screenshot of the current page's viewport.", .{});

    const path = registry.stringArg(args, "filePath");
    // Attached to the answer, or in the file that is named, or in one of its own where it is too large for an answer.
    if (path == null and text.len < attached_max / 3 * 4) {
        const mime_type = try std.fmt.allocPrint(ctx.arena, "image/{s}", .{format});
        return response.images.append(ctx.arena, .{ .image = .{ .data = text, .mime_type = mime_type } });
    }
    const file = try bytesOf(ctx, text);
    const extension = try std.fmt.allocPrint(ctx.arena, ".{s}", .{format});
    const saved = (if (path) |named| ctx.session.paths.saveFile(ctx.arena, file, named, extension) else ctx.session.paths.saveTemporaryFile(ctx.arena, file, "screenshot", extension)) catch |err| switch (err) {
        error.Denied => return ctx.fail("{s}", .{ctx.session.paths.message}),
        error.OutOfMemory => return error.OutOfMemory,
    };
    try response.line("Saved screenshot to {s}.", .{saved});
}

/// What a screenshot is asked for, by take_screenshot and by slim mode's own.
pub const Asked = struct {
    format: []const u8 = "png",
    quality: ?f64 = null,
    uid: ?[]const u8 = null,
    full_page: bool = false,
};

/// A part of the page, in its own coordinates.
const Box = struct { x: f64, y: f64, width: f64, height: f64 };

/// Waits for what still moves in the page and ends within a second. An agent's picture comes right after its click, a few milliseconds later: a menu would be at the beginning of its
/// way, and the agent would see that nothing has changed. (chrome-devtools-mcp's calls take the time that this waits.) What goes on for longer is seen as it stands.
fn settle(ctx: *Context, page: *Page) !void {
    const source =
        \\(() => {
        \\  const rest = (a) => (a.playbackRate > 0 ? a.effect?.getComputedTiming().endTime - a.currentTime : a.currentTime) / Math.abs(a.playbackRate);
        \\  const soon = document.getAnimations().filter((a) => a.playState === 'running' && rest(a) <= 1000);
        \\  return Promise.race([Promise.allSettled(soon.map((a) => a.finished)), new Promise((done) => setTimeout(done, 1500))]).then(() => 0);
        \\})()
    ;
    // In a world of the client's own: the page's may have other functions there.
    var worlds: std.ArrayList(i64) = .empty;
    for (page.contexts.items) |context| if (context.world == .utility) try worlds.append(ctx.arena, context.id);
    for (worlds.items) |world| {
        const params = try std.fmt.allocPrint(ctx.arena, "{{\"expression\":{f},\"contextId\":{d},\"awaitPromise\":true}}", .{ std.json.fmt(source, .{}), world });
        var r = try ctx.session.client.call("Runtime.evaluate", params, page.session_id, session_mod.command_timeout_ms);
        r.deinit();
    }
}

/// The picture's file, in base64.
fn asText(ctx: *Context, page: *Page, asked: Asked) ![]const u8 {
    try settle(ctx, page);
    // Where the box is needed: an element's, or to know how much smaller.
    const bounded = ctx.session.screenshot_max_width != null or ctx.session.screenshot_max_height != null;
    const box: ?Box = if (asked.uid) |uid| try elementBox(ctx, page, uid) else if (bounded) try pageBox(ctx, page, asked.full_page) else null;
    const scale = if (box) |b| try smaller(ctx, page, b) else 1;
    var params: std.Io.Writer.Allocating = .init(ctx.arena);
    const w = &params.writer;
    try w.print("{{\"format\":{f},\"optimizeForSpeed\":true", .{std.json.fmt(asked.format, .{})});
    if (asked.quality) |quality| if (!std.mem.eql(u8, asked.format, "png")) try w.print(",\"quality\":{d}", .{@as(u32, @intFromFloat(@round(std.math.clamp(quality, 0, 100))))});
    if (box) |b| {
        try w.print(",\"captureBeyondViewport\":true,\"clip\":{{\"x\":{d},\"y\":{d},\"width\":{d},\"height\":{d},\"scale\":{d}}}", .{ b.x, b.y, b.width, b.height, scale });
    } else if (asked.full_page) try w.writeAll(",\"captureBeyondViewport\":true");
    try w.writeByte('}');
    var r = try ctx.session.client.call("Page.captureScreenshot", params.written(), page.session_id, session_mod.command_timeout_ms);
    defer r.deinit();
    if (r.errorMessage()) |message| return ctx.fail("Protocol error (Page.captureScreenshot): {s}", .{message});
    return ctx.arena.dupe(u8, session_mod.str((r.result() orelse return error.NoResult).object.get("data")));
}

/// The picture's file.
pub fn take(ctx: *Context, page: *Page, asked: Asked) ![]const u8 {
    return bytesOf(ctx, try asText(ctx, page, asked));
}

fn bytesOf(ctx: *Context, text: []const u8) ![]const u8 {
    const decoder = std.base64.standard.Decoder;
    const file = try ctx.arena.alloc(u8, decoder.calcSizeForSlice(text) catch return error.NoResult);
    decoder.decode(file, text) catch return error.NoResult;
    return file;
}

/// A larger file goes to the disk, and its name to the client.
const attached_max = 2_000_000;

/// The element's border box, a pixel larger where it does not begin on one
/// (Puppeteer's ElementHandle.screenshot and its roundRectangle). The page is
/// not scrolled for it: a picture has what the window does not show.
fn elementBox(ctx: *Context, page: *Page, uid: []const u8) !Box {
    const element = try elements.byUid(ctx, page, uid);
    const object = element.object_id orelse return ctx.fail("Node is either not visible or not an HTMLElement", .{});
    defer elements.release(ctx, page, object);
    const params = try std.fmt.allocPrint(ctx.arena, "{{\"objectId\":{f}}}", .{std.json.fmt(object, .{})});
    var r = try ctx.session.client.call("DOM.getBoxModel", params, page.session_id, session_mod.command_timeout_ms);
    defer r.deinit();
    const quad = quad: {
        const result = r.result() orelse break :quad null;
        const model = result.object.get("model") orelse break :quad null;
        const border = model.object.get("border") orelse break :quad null;
        break :quad if (border == .array and border.array.items.len == 8) border.array.items else null;
    } orelse return ctx.fail("Node is either not visible or not an HTMLElement", .{});
    var left = number(quad[0]);
    var top = number(quad[1]);
    var right = left;
    var bottom = top;
    for (0..4) |i| {
        left = @min(left, number(quad[2 * i]));
        right = @max(right, number(quad[2 * i]));
        top = @min(top, number(quad[2 * i + 1]));
        bottom = @max(bottom, number(quad[2 * i + 1]));
    }
    if (right <= left) return ctx.fail("Node has 0 width.", .{});
    if (bottom <= top) return ctx.fail("Node has 0 height.", .{});
    // Of the window, as DOM.getBoxModel gives it: of the page.
    const window = try pageBox(ctx, page, false);
    const x = @round(left + window.x);
    const y = @round(top + window.y);
    return .{ .x = x, .y = y, .width = @round(right + window.x - x), .height = @round(bottom + window.y - y) };
}

/// What the window shows of the page, or the whole page.
fn pageBox(ctx: *Context, page: *Page, whole: bool) !Box {
    var r = try ctx.session.client.call("Page.getLayoutMetrics", "{}", page.session_id, session_mod.command_timeout_ms);
    defer r.deinit();
    if (r.errorMessage()) |message| return ctx.fail("Protocol error (Page.getLayoutMetrics): {s}", .{message});
    const result = (r.result() orelse return error.NoResult).object;
    if (whole) {
        const content = (result.get("cssContentSize") orelse return error.NoResult).object;
        return .{ .x = 0, .y = 0, .width = number(content.get("width")), .height = number(content.get("height")) };
    }
    const visual = (result.get("cssVisualViewport") orelse return error.NoResult).object;
    return .{ .x = number(visual.get("pageX")), .y = number(visual.get("pageY")), .width = number(visual.get("clientWidth")), .height = number(visual.get("clientHeight")) };
}

fn number(value: ?std.json.Value) f64 {
    return switch (value orelse return 0) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        else => 0,
    };
}

/// computeDownscaleClip: how much smaller `box` has to be for
/// `--screenshotMaxWidth` and `--screenshotMaxHeight`, which are pixels of the
/// file. 1 where it is small enough, or would be nothing.
fn smaller(ctx: *Context, page: *Page, box: Box) !f64 {
    const max_width = ctx.session.screenshot_max_width;
    const max_height = ctx.session.screenshot_max_height;
    if (max_width == null and max_height == null) return 1;
    var r = try ctx.session.client.call("Runtime.evaluate", "{\"expression\":\"devicePixelRatio\",\"returnByValue\":true}", page.session_id, session_mod.command_timeout_ms);
    defer r.deinit();
    const ratio = ratio: {
        const result = r.result() orelse break :ratio 1;
        const remote = result.object.get("result") orelse break :ratio 1;
        const said = number(remote.object.get("value"));
        break :ratio if (said > 0) said else 1;
    };
    var scale: f64 = 1;
    if (max_width) |most| scale = @min(scale, @as(f64, @floatFromInt(most)) / (box.width * ratio));
    if (max_height) |most| scale = @min(scale, @as(f64, @floatFromInt(most)) / (box.height * ratio));
    if (@round(box.width * ratio * scale) < 1 or @round(box.height * ratio * scale) < 1) return 1;
    return scale;
}

fn screencastStart(ctx: *Context, args: std.json.ObjectMap, page: ?*Page, response: *Response) anyerror!void {
    _ = .{ args, page, response };
    return ctx.fail("screencast_start is not supported by Crane's MCP server: Crane is headless and has no renderer to record screencasts.", .{});
}

fn screencastStop(ctx: *Context, args: std.json.ObjectMap, page: ?*Page, response: *Response) anyerror!void {
    _ = .{ args, page, response };
    return ctx.fail("screencast_stop is not supported by Crane's MCP server: Crane is headless and has no renderer to record screencasts.", .{});
}

fn performanceStartTrace(ctx: *Context, args: std.json.ObjectMap, page: ?*Page, response: *Response) anyerror!void {
    _ = .{ args, page, response };
    return ctx.fail("performance_start_trace is not supported by Crane's MCP server: Crane is headless and has no renderer to record performance traces.", .{});
}

fn performanceStopTrace(ctx: *Context, args: std.json.ObjectMap, page: ?*Page, response: *Response) anyerror!void {
    _ = .{ args, page, response };
    return ctx.fail("performance_stop_trace is not supported by Crane's MCP server: Crane is headless and has no renderer to record performance traces.", .{});
}

fn performanceAnalyzeInsight(ctx: *Context, args: std.json.ObjectMap, page: ?*Page, response: *Response) anyerror!void {
    _ = .{ args, page, response };
    return ctx.fail("performance_analyze_insight is not supported by Crane's MCP server: Crane is headless and has no renderer to record or analyze performance traces.", .{});
}
