//! Makes the drawing that a canvas has of an SVG picture (dom/kept_drawing.zig; GitHub #1798), as a page's picture shows it (page_picture.zig): its file is read as a document, which loads nothing and
//! runs no script (SVG 2 2.6.4, "secure static mode"), and is let go of when the list is there.

const std = @import("std");
const Allocator = std.mem.Allocator;
const dom = @import("dom");
const interfaces = @import("interfaces");
const platform = @import("platform");
const runtime = @import("runtime");
const focus = @import("focus.zig");
const layout_reads = @import("layout_reads.zig");
const platform_state = @import("platform_state.zig");
const Image = dom.style.engine.available_images.Image;
const KeptDrawing = dom.kept_drawing.KeptDrawing;
const Picturing = dom.box_paint.Picturing;
const dl = platform.display_list;

pub fn installHooks() void {
    dom.image_sources.installImageDrawings(&make);
}

/// Of `image`, whose URL is `url`, for a script that draws it from `element`. It stays without one where there is no memory, or nobody draws the letters of a page: its pixels are a decoder's then.
fn make(image: *Image, url: []const u8, element: *runtime.Instance) void {
    if (platform.capabilities.layout == .unsupported) return;
    if (image.is_undrawable or image.width == 0 or image.height == 0) return;
    const encoded = image.encoded orelse return;
    const fragment = std.hash.Wyhash.hash(0, url[std.mem.indexOfScalar(u8, url, '#') orelse url.len ..]);
    if (image.drawing) |own| if (own.fragment == fragment) return;
    const browser = platform_state.of(element.ctx) orelse return;
    const source = platform_state.layoutSourceOf(element.ctx) orelse return;
    // (A page's picture is being made: no document can be.)
    if (source.picturing != null) return;
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return;
    const drawing = of(image.allocator, encoded, url, document, browser, source, .{ @floatFromInt(image.width), @floatFromInt(image.height) }) catch null orelse {
        image.is_undrawable = true;
        return;
    };
    drawing.fragment = fragment;
    image.takeDrawing(drawing);
}

const Source = dom.layout_source.Source;

/// Null: the file is no drawing.
fn of(allocator: Allocator, file: *const dom.style.engine.available_images.Encoded, url: []const u8, document: *runtime.Instance, browser: *platform.BrowserPlatform, source: *Source, size: [2]f32) !?*KeptDrawing {
    const own = try allocator.create(KeptDrawing);
    errdefer allocator.destroy(own);
    own.* = .{ .allocator = allocator, .list = undefined, .keep = .init(allocator), .width = size[0], .height = size[1], .fragment = 0 };
    errdefer own.keep.deinit();
    var picturing: Picturing = .{ .keep = own.keep.allocator(), .drawing_host = &layout_reads.drawing_host, .browser = browser, .documentIn = &focus.contentDocumentOf };
    source.picturing = &picturing;
    defer source.picturing = null;
    defer picturing.deinit();
    var to: dl.Builder = .init(allocator);
    defer to.deinit();
    var scratch: std.heap.ArenaAllocator = .init(allocator);
    defer scratch.deinit();
    while (true) {
        if (try picturing.drawingFile(file, url, document)) |its| {
            var asked: Asked = .{ .picturing = &picturing, .file = its, .allocator = allocator, .scratch = scratch.allocator(), .to = &to, .at = .of(0, 0, size[0], size[1]) };
            if (!platform.withLetterWriter(browser, dom.layout_source.fontFile, &to, &asked, &Asked.draw)) return asked.failure orelse null;
        }
        // (Files in it, that it brings with it, are read when it is known to show them, and then it is written once more.)
        if (!picturing.readDrawings()) break;
        to.deinit();
        to = .init(allocator);
        _ = scratch.reset(.retain_capacity);
    }
    if (to.commands.items.len == 0) return null;
    own.list = try to.finish(.{ .x = size[0], .y = size[1] });
    errdefer own.list.deinit();
    // The fonts that the drawing brings go with its document; those of Crane and of the machine stay.
    for (@constCast(own.list.list.fonts)) |*font| {
        if (font.key >> 63 != 0) font.data = try own.keep.allocator().dupe(u8, font.data);
    }
    return own;
}

const Asked = struct {
    picturing: *Picturing,
    file: *const Picturing.DrawingFile,
    allocator: Allocator,
    scratch: Allocator,
    to: *dl.Builder,
    at: dl.Rect,
    failure: ?error{ OutOfMemory, TooLarge } = null,

    fn draw(context: *anyopaque, writer: *const platform.LetterWriter) callconv(.c) bool {
        const self: *Asked = @ptrCast(@alignCast(context));
        self.picturing.drawFile(self.file, self.allocator, self.scratch, writer, self.to, self.at) catch |err| {
            self.failure = if (err == error.TooLarge) error.TooLarge else error.OutOfMemory;
            return false;
        };
        return true;
    }
};
