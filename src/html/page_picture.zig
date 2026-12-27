//! The picture of a document (GitHub #717): what there is to be seen of it as a display list, which a raster makes pixels of and a PDF writer a file.
//!
//! The renderer writes the list (protocol 6.9 `displayList`), from its boxes and from what dom.layout_source tells it of their looks (dom.box_paint). It is made when somebody
//! asks - Page.captureScreenshot, `crane --screenshot` - and nothing of it is kept after.

const std = @import("std");
const dom = @import("dom");
const platform = @import("platform");
const plain = @import("plain");
const runtime = @import("runtime");
const focus = @import("focus.zig");
const layout_reads = @import("layout_reads.zig");
const platform_state = @import("platform_state.zig");

const Allocator = std.mem.Allocator;

/// A list, and what it has slices of. The fonts are the page's and the renderer's: it is to be used before the page goes on.
pub const Picture = struct {
    list: platform.display_list.Owned,
    keep: std.heap.ArenaAllocator,

    pub fn deinit(self: *Picture) void {
        self.list.deinit();
        self.keep.deinit();
    }
};

/// What is seen of `document` in `area`, a part of its page in the coordinates of its viewport; null where no window shows it, or no renderer draws it.
pub fn of(document: *runtime.Instance, area: platform.Rect, allocator: Allocator) (Allocator.Error || platform.Error)!?Picture {
    if (platform.capabilities.layout == .unsupported) return null;
    const browser = layout_reads.shownDocument(document, .place) orelse return null;
    const source = platform_state.layoutSourceOf(document.ctx) orelse return null;
    // (A page in a page's picture is the outer one's: its own element asks for it.)
    if (source.picturing != null) return null;
    const id = dom.layout_source.nodeId(document);
    // The layout first, whose styles have a reader of their own; and then one reader for the looks of all boxes.
    _ = platform.boxSize(browser, id, id);
    var keep: std.heap.ArenaAllocator = .init(allocator);
    errdefer keep.deinit();
    var picturing: dom.box_paint.Picturing = .{ .keep = keep.allocator(), .drawing_host = &layout_reads.drawing_host, .documentIn = &focus.contentDocumentOf };
    source.picturing = &picturing;
    defer source.picturing = null;
    defer picturing.deinit();
    var to: platform.display_list.Builder = .init(allocator);
    defer to.deinit();
    while (true) {
        {
            var reader: dom.style.engine.TreeStyleReader = .init(allocator);
            defer reader.deinit();
            const scope: ?dom.style.engine.ReadScope = if (platform.currentLayout(browser, id) != 0) reader.open(document) else null;
            defer if (scope) |open| open.close();
            if (!try platform.displayList(browser, id, area, &to)) return null;
        }
        // (The pictures that are drawings are read when the page is known to show them, and then it is written once more.)
        if (!picturing.readDrawings()) break;
        to.deinit();
        to = .init(allocator);
    }
    const list = to.finish(.{ .x = @floatCast(area.width), .y = @floatCast(area.height) }) catch return error.OutOfMemory;
    return .{ .list = list, .keep = keep };
}

/// `picture` of `area` as pixels, `scale` of them to a CSS pixel: red, green, blue and alpha of each, not multiplied with it, rows from the top. OWNED.
/// `background` is under all of it.
pub fn pixels(picture: *const Picture, area: platform.Rect, scale: f64, background: platform.display_list.Color, allocator: Allocator) (Allocator.Error || error{TooLarge})![]u8 {
    if (@as(u64, widthOf(area.width, scale)) * widthOf(area.height, scale) > most_pixels) return error.TooLarge;
    // (The plain drawer until the raster is there: right, and slow.)
    return plain.draw(allocator, &picture.list.list, widthOf(area.width, scale), widthOf(area.height, scale), .{ .scale = @floatCast(scale), .x = @floatCast(area.x), .y = @floatCast(area.y), .background = background });
}

/// How many pixels a picture may have: a gigabyte of them, as large as Chrome's largest (16,384 by 16,384), whatever its sides are.
pub const most_pixels = 1 << 28;

/// How many pixels so long a side has.
pub fn widthOf(long: f64, scale: f64) u32 {
    return @intFromFloat(std.math.clamp(@round(long * scale), 1, most_pixels));
}
