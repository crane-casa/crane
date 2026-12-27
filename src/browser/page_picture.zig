//! A tab's picture as a file (GitHub #717): what `crane --screenshot` and Page.captureScreenshot ask of a top-level traversable. The picture is the HTML engine's
//! (html.page_picture). On the Browser's thread, between tasks.

const std = @import("std");
const builtin = @import("builtin");
const html = @import("html");
const interfaces = @import("interfaces");
const platform = @import("platform");
const Browser = @import("Browser.zig").Browser;

const Allocator = std.mem.Allocator;

pub const Request = struct {
    /// Of the page, in the coordinates of the viewport; null: what the window shows.
    area: ?platform.Rect = null,
    /// How many pixels a CSS pixel has.
    scale: f64 = 1,
    /// What is under the page where it has no background; a colour that is see-through leaves the picture so.
    background: platform.display_list.Color = .white,
    mime_type: []const u8 = "image/png",
    /// 0 to 1, for a format that has one; less than 0: the format's own.
    quality: f64 = -1,
};

/// What traversable `id` shows as a picture's file, OWNED by `allocator`. error.NoDocument where it shows none, or nothing draws it; error.TooLarge for more pixels than a
/// picture may have (html.page_picture.most_pixels).
pub fn ofTraversable(browser: *Browser, id: u64, allocator: Allocator, request: Request) anyerror![]const u8 {
    if (platform.capabilities.image_encoding == .unsupported) return error.NotSupported;
    const window = browser.traversableWindow(id) orelse return error.NoDocument;
    const document = try interfaces.Window.get_document(window);
    const area: platform.Rect = request.area orelse .{ .width = @floatFromInt(try interfaces.Window.get_innerWidth(window)), .height = @floatFromInt(try interfaces.Window.get_innerHeight(window)) };
    var picture = (try html.page_picture.of(document, area, allocator)) orelse return error.NoDocument;
    defer picture.deinit();
    const pixels = try html.page_picture.pixels(&picture, area, request.scale, request.background, allocator);
    defer allocator.free(pixels);
    const file = try platform.encodeImage(allocator, .from(request.mime_type), .{
        .width = html.page_picture.widthOf(area.width, request.scale),
        .height = html.page_picture.widthOf(area.height, request.scale),
        .pixels = .from(pixels),
    }, request.quality);
    return file.slice();
}

/// `ofTraversable` into the file `path`. Debug builds: where its name ends with `.cdl` the display list that a picture is drawn from, for whoever repairs or measures what draws it
/// (src/picture/AGENTS.md).
pub fn writeTraversable(browser: *Browser, id: u64, path: []const u8, allocator: Allocator, request: Request) anyerror!void {
    if (builtin.mode == .debug and std.mem.endsWith(u8, path, ".cdl")) return writeList(browser, id, path, allocator, request);
    const file = try ofTraversable(browser, id, allocator, request);
    defer allocator.free(file);
    try platform.writeFileAtomic(.from(path), .from(file));
}

fn writeList(browser: *Browser, id: u64, path: []const u8, allocator: Allocator, request: Request) anyerror!void {
    const window = browser.traversableWindow(id) orelse return error.NoDocument;
    const area: platform.Rect = request.area orelse .{ .width = @floatFromInt(try interfaces.Window.get_innerWidth(window)), .height = @floatFromInt(try interfaces.Window.get_innerHeight(window)) };
    var picture = (try html.page_picture.of(try interfaces.Window.get_document(window), area, allocator)) orelse return error.NoDocument;
    defer picture.deinit();
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    try platform.display_list.file.write(&picture.list.list, &out.writer);
    try platform.writeFileAtomic(.from(path), .from(out.written()));
}
