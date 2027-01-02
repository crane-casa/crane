//! The picture of a document (GitHub #717): what there is to be seen of it as a display list, which a raster makes pixels of and a PDF writer a file.
//!
//! The renderer writes the list (protocol 6.9 `displayList`), from its boxes and from what dom.layout_source tells it of their looks (dom.box_paint). It is made when somebody
//! asks - Page.captureScreenshot, `crane --screenshot` - and nothing of it is kept after.

const std = @import("std");
const dom = @import("dom");
const dropping = @import("dropping");
const interfaces = @import("interfaces");
const invariant = @import("invariant");
const platform = @import("platform");
const raster = @import("raster");
const runtime = @import("runtime");
const focus = @import("focus.zig");
const layout_reads = @import("layout_reads.zig");
const platform_state = @import("platform_state.zig");

const Allocator = std.mem.Allocator;

/// A list, and what it has slices of. The fonts are the page's and the renderer's: it is to be used before the page goes on.
pub const Picture = struct {
    list: platform.display_list.Owned,
    keep: std.heap.ArenaAllocator,
    /// What a page in a dark color scheme has under it.
    canvas: ?platform.display_list.Color = null,

    pub fn deinit(self: *Picture) void {
        self.list.deinit();
        self.keep.deinit();
    }

    /// All that it is made of, into `hasher`: the same for two that look the same, but for what the numbers in the list do not say.
    pub fn fingerprint(self: *const Picture, hasher: *std.hash.Wyhash) void {
        const list = &self.list.list;
        inline for (@typeInfo(platform.display_list.Tables).@"struct".field_names) |name| {
            const entries = std.mem.sliceAsBytes(@field(list.tables, name));
            hasher.update(std.mem.asBytes(&entries.len));
            hasher.update(entries);
        }
        for (list.images) |*image| {
            hasher.update(std.mem.asBytes(&[_]usize{ image.width, image.height, image.pixels.len, image.encoded.len }));
            hasher.update(image.pixels);
            hasher.update(image.encoded);
        }
        // (A font's file is its key's for as long as the process runs.)
        for (list.fonts) |*font| hasher.update(std.mem.asBytes(&[_]u64{ font.key, font.data.len, font.face, font.axes.start, font.axes.len }));
        if (self.canvas) |canvas| hasher.update(std.mem.asBytes(&[_]f32{ canvas.red, canvas.green, canvas.blue, canvas.alpha }));
    }

    /// `asked`, or the page's own canvas in its place. (Whoever wants nothing under a page, for a picture that is to be laid on something, has nothing there.)
    fn under(self: *const Picture, asked: platform.display_list.Color) platform.display_list.Color {
        return if (asked.alpha == 1) self.canvas orelse asked else asked;
    }
};

/// How many pictures have been asked for of the pages of `scope`'s Browser.
pub fn madeIn(scope: *runtime.BrowserScope) u64 {
    return if (platform_state.layoutSourceIn(scope)) |source| source.pictures_made else 0;
}

/// Whether an image that `document` has asked for is not there yet: it is on its way, or it has come and nobody has read it. (One that waits until it comes near the window is not asked for.)
pub fn awaitsImage(document: *runtime.Instance) bool {
    if (dom.style.engine.resource_loading.awaitsImage(document)) return true;
    var walk: dom.tree_helpers.ShadowIncludingWalk = .init(dom.instance_bridge.getNodeBase(document) orelse return false);
    while (walk.next()) |node| {
        if (node.node_type != dom.NodeBase.ELEMENT_NODE or !dom.element_data.ofElement(node).name.is(.html, "img")) continue;
        const image = node.instance();
        if (!(interfaces.HTMLImageElement.get_complete(image) catch true) and !dom.lazy_load_observer.isTarget(document, image)) return true;
    }
    return false;
}

/// What is seen of `document` in `area`, a part of its page in the coordinates of its viewport; null where no window shows it, or no renderer draws it. error.TooLarge where that is more than a list may
/// have (`display_list.Budget`).
pub fn of(document: *runtime.Instance, area: platform.Rect, allocator: Allocator) (Allocator.Error || platform.Error || error{ TooLarge, BadList })!?Picture {
    return seen(document, .{ .area = area }, allocator);
}

/// The picture of `element` of `document` alone, which is captured in a view transition (protocol 6.9 `elementList`): its border box begins at 0, 0. Of the document itself it is all of its page, in the
/// coordinates of its window. It is kept while the page goes on, and what it needs of that goes into `held`.
pub fn ofElement(document: *runtime.Instance, element: *runtime.Instance, held: *dom.box_paint.Held, allocator: Allocator) (Allocator.Error || platform.Error || error{ TooLarge, BadList })!?Picture {
    return seen(document, .{ .element = .{ .node = element, .held = held } }, allocator);
}

/// One that is no paper.
fn seen(document: *runtime.Instance, asked: Asked, allocator: Allocator) (Allocator.Error || platform.Error || error{ TooLarge, BadList })!?Picture {
    const made = make(document, asked, allocator) catch |err| switch (err) {
        // (Nobody takes sheets here.)
        error.GivenUp, error.WriteFailed => |other| invariant.unexpected(other, @src()),
        else => |other| return other,
    } orelse return null;
    return made[0];
}

/// What a list is of: a part of the page, or all of it on sheets of paper (page_print.zig), of which more is said than what is seen.
pub const Asked = union(enum) {
    area: platform.Rect,
    element: struct { node: *runtime.Instance, held: *dom.box_paint.Held },
    paper: struct {
        sheet: platform.PrintSheet,
        has_backgrounds: bool,
        /// What this list and the others of the same paper may have together. It stands longer than they do.
        budget: *platform.display_list.Budget,
        /// Whether a window shows the document: none does what is printed in the margins (print_margins.zig), and no script asks that for a box.
        is_shown: bool = true,
        /// Who takes the sheets as they are written. The picture has none of them then, and what its lists were of: fonts, and pixels.
        taker: ?Taker = null,
    },
};

/// Who takes the sheets of a paper, some at a time.
pub const Taker = struct {
    context: *anyopaque,
    /// All sheets are told, and nothing is written. Whether they are to be.
    begin: *const fn (context: *anyopaque, all: *const platform.PrintedSheets) Failure!bool,
    /// `list` has `count` sheets from `first` on, and is let go of after this.
    take: *const fn (context: *anyopaque, first: u32, count: u32, list: *const platform.display_list.List) Failure!void,
    wants: *const fn (context: *anyopaque, n: u32) bool,

    pub const Failure = Allocator.Error || error{ TooLarge, BadList, GivenUp, WriteFailed };
    /// As many as are in one list.
    pub const at_once = 32;
};

/// Between `printList` and a `Taker`: the list is finished for it each time, and begun anew.
const Taking = struct {
    document: *runtime.Instance,
    asked: Asked,
    allocator: Allocator,
    to: *platform.display_list.Builder,
    picturing: *dom.box_paint.Picturing,
    marks: *dom.print_marks.Marks,
    /// How many headings there are of the sheets that were taken.
    headings: usize = 0,
    /// Where the last of the sheets ends.
    size: platform.Size = .{ .width = 1, .height = 1 },
    is_begun: bool = false,
    /// The first sheet that is not taken yet.
    next: u32 = 0,
    /// Something is to be read first that the next sheets show (`Picturing.readDrawings`), which nobody can do while they are written: these and all behind them are written once to find what else there is,
    /// and then the page is laid out again for them.
    is_trial: bool = false,
    failure: Taker.Failure!void = {},

    fn from(context: ?*anyopaque) *Taking {
        return @ptrCast(@alignCast(context));
    }

    /// `sheet`, which asks this.
    fn sheetOf(self: *Taking, sheet: platform.PrintSheet) platform.PrintSheet {
        var out = sheet;
        out.context, out.look, out.tell, out.told = .{ self, if (sheet.look != null) look else null, tell, told };
        out.at_once, out.written, out.wanted = .{ Taker.at_once, written, wanted };
        return out;
    }

    fn look(context: ?*anyopaque, n: u32, sheet: *const platform.PrintedSheet, to: *platform.PrintPage) callconv(.c) void {
        const own = &from(context).asked.paper.sheet;
        own.look.?(own.context, n, sheet, to);
    }

    fn tell(context: ?*anyopaque, n: u32, sheet: *const platform.PrintedSheet) callconv(.c) void {
        const self = from(context);
        const own = &self.asked.paper.sheet;
        self.size = .{ .width = @max(self.size.width, sheet.area.x + sheet.area.width), .height = @max(self.size.height, sheet.area.y + sheet.area.height) };
        if (own.tell) |ask| ask(own.context, n, sheet);
    }

    fn told(context: ?*anyopaque, all: *const platform.PrintedSheets) callconv(.c) bool {
        const self = from(context);
        if (self.is_begun) return true;
        const taker = &self.asked.paper.taker.?;
        self.is_begun = taker.begin(taker.context, all) catch |err| begun: {
            self.failure = err;
            break :begun false;
        };
        return self.is_begun;
    }

    fn wanted(context: ?*anyopaque, n: u32) callconv(.c) bool {
        const self = from(context);
        const taker = &self.asked.paper.taker.?;
        return n >= self.next and taker.wants(taker.context, n);
    }

    fn written(context: ?*anyopaque, first: u32, count: u32) callconv(.c) platform.PrintSheet.Next {
        const self = from(context);
        return self.take(first, count) catch |err| {
            self.failure = err;
            return .ends;
        };
    }

    fn take(self: *Taking, first: u32, count: u32) Taker.Failure!platform.PrintSheet.Next {
        const taker = &self.asked.paper.taker.?;
        self.is_trial = self.is_trial or self.picturing.waits;
        if (self.is_trial) {
            try self.beginAnew(self.to.images.items);
            dropping.from(&self.marks.headings, self.headings);
            return .goes_on;
        }
        self.headings = self.marks.headings.items.len;
        {
            var list = try self.to.finish(.{ .x = @floatCast(self.size.width), .y = @floatCast(self.size.height) });
            defer list.deinit();
            try taker.take(taker.context, first, count, &list.list);
            try self.beginAnew(list.list.images);
        }
        self.next = first + count;
        return .goes_on;
    }

    /// The next list, after one with `images`. Those that are `picturing`'s are in it from the start, each under its number there: their pixels are decoded once for all sheets.
    fn beginAnew(self: *Taking, images: []const platform.display_list.Image) Taker.Failure!void {
        var next = builderFor(self.document, self.asked, self.allocator);
        errdefer next.deinit();
        for ([_]*@TypeOf(self.picturing.images){ &self.picturing.images, &self.picturing.stored }) |numbers| {
            var it = numbers.valueIterator();
            while (it.next()) |number| if (number.*) |own| {
                number.* = try next.picture(images[own]);
            };
        }
        self.to.deinit();
        self.to.* = next;
    }
};

/// What a picture or a print of a page may have, as its host says: written once, as the Browser begins.
pub const MemoryLimit = struct {
    /// How many bytes for what is seen of it: BrowserConfig.picture_memory_limit.
    bytes: ?usize = null,
    /// How many a print may have of a disk: BrowserConfig.print_file_limit.
    of_file: ?u64 = null,

    pub fn init(_: Allocator) MemoryLimit {
        return .{};
    }

    pub fn deinit(_: *MemoryLimit) void {}
};

/// What the lists that are made for `document` at a time may have together.
pub fn budgetFor(document: *runtime.Instance) platform.display_list.Budget {
    return .{ .bytes = bytesIn(document.ctx.browserScope() orelse return .{}) };
}

/// How many bytes that is in the Browser of `scope`.
pub fn bytesIn(scope: *runtime.BrowserScope) usize {
    const limit = scope.existing(MemoryLimit) orelse return (platform.display_list.Budget{}).bytes;
    return limit.bytes orelse (platform.display_list.Budget{}).bytes;
}

/// How many bytes a print of a page of the Browser of `scope` may have of a disk: 1 GB where the host says nothing, which is what the downloads of a browser context may have too
/// (`--max-download-bytes`), and what a print could be when it was held in memory.
pub fn fileBytesIn(scope: *runtime.BrowserScope) u64 {
    const limit = scope.existing(MemoryLimit) orelse return 1 << 30;
    return limit.of_file orelse 1 << 30;
}

fn builderFor(document: *runtime.Instance, asked: Asked, allocator: Allocator) platform.display_list.Builder {
    var out: platform.display_list.Builder = .init(allocator);
    switch (asked) {
        .area, .element => out.own = budgetFor(document),
        .paper => |paper| out.budget = paper.budget,
    }
    return out;
}

/// The list, and of paper how many sheets it has and what else is said of them, which the picture keeps.
pub fn make(document: *runtime.Instance, asked: Asked, allocator: Allocator) (Allocator.Error || platform.Error || Taker.Failure)!?struct { Picture, platform.PrintedSheets, dom.print_marks.Marks } {
    if (platform.capabilities.layout == .unsupported) return null;
    const is_shown = asked != .paper or asked.paper.is_shown;
    if (is_shown and !isShown(document)) return null;
    const browser = (if (is_shown) layout_reads.shownDocument(document, .place) else platform_state.of(document.ctx)) orelse return null;
    const source = platform_state.layoutSourceOf(document.ctx) orelse return null;
    // (One that is kept for a view transition is none that anybody has asked for.)
    if (asked != .element) source.pictures_made +%= 1;
    // (A page in a page's picture is the outer one's: its own element asks for it.)
    if (source.picturing != null) return null;
    if (asked == .area) if (dom.view_transitions.heldPage(document)) |held| return .{ try ofHeld(document, held, asked, browser, allocator), .{}, .{ .keep = allocator, .has_backgrounds = false } };
    const id = dom.layout_source.nodeId(document);
    var keep: std.heap.ArenaAllocator = .init(allocator);
    errdefer keep.deinit();
    var picturing: dom.box_paint.Picturing = .{ .keep = keep.allocator(), .drawing_host = &layout_reads.drawing_host, .browser = browser, .documentIn = &focus.contentDocumentOf, .document = document };
    var marks: dom.print_marks.Marks = .{ .keep = keep.allocator(), .has_backgrounds = false };
    picturing.seen = .{ .keep = keep.allocator(), .source = source };
    if (asked == .element) picturing.held = asked.element.held;
    if (asked == .paper) {
        marks.has_backgrounds = asked.paper.has_backgrounds;
        marks.is_page = is_shown;
        picturing.marks = &marks;
    }
    source.picturing = &picturing;
    defer source.picturing = null;
    defer picturing.deinit();
    var to = builderFor(document, asked, allocator);
    defer to.deinit();
    var printed: platform.PrintedSheets = .{};
    var taking: Taking = .{ .document = document, .asked = asked, .allocator = allocator, .to = &to, .picturing = &picturing, .marks = &marks };
    var sizes_known = dom.style.engine.asksForContainers(document);
    while (true) {
        {
            var reader: dom.style.engine.TreeStyleReader = .init(allocator);
            defer reader.deinit();
            const scope: ?dom.style.engine.ReadScope = if (platform.currentLayout(browser, id) != 0) reader.open(document) else null;
            defer if (scope) |open| open.close();
            switch (asked) {
                .area => |area| if (!(platform.displayList(browser, id, area, &to) catch |err| return if (to.isFull()) error.TooLarge else err)) return null,
                .element => |one| if (!(platform.elementList(browser, id, dom.layout_source.nodeId(one.node), &to) catch |err| return if (to.isFull()) error.TooLarge else err)) return null,
                .paper => |paper| {
                    printed = platform.printList(browser, id, if (paper.taker == null) paper.sheet else taking.sheetOf(paper.sheet), &to) catch |err| return if (to.isFull()) error.TooLarge else err;
                    try taking.failure;
                    if (printed.count == 0) return null;
                },
            }
        }
        // (The pictures that are drawings are read when the page is known to show them, and then it is written once more. So it is where a style that only a picture asks for, a highlight's, is the first
        // one that asks how large a container is, for the layout says that.)
        const has_read = picturing.readDrawings();
        if (taking.is_begun) {
            if (!taking.is_trial) break;
            taking.is_trial = false;
            continue;
        }
        const asks = !sizes_known and dom.style.engine.asksForContainers(document);
        if (!has_read and !asks) break;
        if (asks and is_shown) _ = isShown(document);
        sizes_known = sizes_known or asks;
        if (picturing.seen) |*links| links.forget();
        to.deinit();
        to = builderFor(document, asked, allocator);
        if (asked == .element) asked.element.held.clear();
        // (Its images had their numbers from the list that is gone.)
        dropping.all(&picturing.images);
        dropping.all(&picturing.stored);
        marks.headings = .empty;
    }
    if (asked == .paper) try marks.countNodes(document);
    const size: platform.Size = switch (asked) {
        .area => |area| .{ .width = area.width, .height = area.height },
        // (Nobody draws it by itself.)
        .element => .{ .width = 1, .height = 1 },
        .paper => |paper| paper: {
            const all = paper.sheet.step * printed.times * @as(f64, @floatFromInt(printed.count));
            const along = paper.sheet.width * printed.times;
            break :paper if (printed.is_vertical) .{ .width = all, .height = along } else .{ .width = along, .height = all };
        },
    };
    const list = try to.finish(.{ .x = @floatCast(size.width), .y = @floatCast(size.height) });
    return .{ .{ .list = list, .keep = keep, .canvas = if (asked == .paper) null else picturing.canvas }, printed, marks };
}

/// The picture of a page that stands still (`view_transitions.heldPage`): what was seen of it last, whatever it is by now.
fn ofHeld(document: *runtime.Instance, held: *const dom.view_transitions.HeldPage, asked: Asked, browser: *platform.BrowserPlatform, allocator: Allocator) (Allocator.Error || platform.Error || error{ TooLarge, BadList })!Picture {
    var keep: std.heap.ArenaAllocator = .init(allocator);
    errdefer keep.deinit();
    var picturing: dom.box_paint.Picturing = .{ .keep = keep.allocator(), .drawing_host = &layout_reads.drawing_host, .browser = browser, .documentIn = &focus.contentDocumentOf, .document = document };
    defer picturing.deinit();
    var to = builderFor(document, asked, allocator);
    defer to.deinit();
    try held.draw(&picturing, keep.allocator(), &to);
    const list = try to.finish(.{ .x = @floatCast(asked.area.width), .y = @floatCast(asked.area.height) });
    return .{ .list = list, .keep = keep, .canvas = held.its.canvas };
}

/// Whether a window shows `document` and a renderer lays it out, which it has done then, with the styles of all its boxes: they have a reader of their own, and those of a picture
/// another.
pub fn isShown(document: *runtime.Instance) bool {
    if (platform.capabilities.layout == .unsupported) return false;
    const browser = layout_reads.shownDocument(document, .place) orelse return false;
    const id = dom.layout_source.nodeId(document);
    _ = platform.boxSize(browser, id, id);
    return true;
}

/// `picture` of `area` as pixels, `scale` of them to a CSS pixel: red, green, blue and alpha of each, not multiplied with it, rows from the top. OWNED.
/// `background` is under all of it.
pub fn pixels(picture: *const Picture, area: platform.Rect, scale: f64, background: platform.display_list.Color, allocator: Allocator) (Allocator.Error || error{TooLarge})![]u8 {
    if (@as(u64, widthOf(area.width, scale)) * widthOf(area.height, scale) > most_pixels) return error.TooLarge;
    return raster.draw(allocator, &picture.list.list, .{ .width = widthOf(area.width, scale), .height = widthOf(area.height, scale), .scale = scale, .x = area.x, .y = area.y, .background = picture.under(background) });
}

/// `pixels` as they are asked for, from the top (platform.RowSource): of a long page there is no more at once than of one window.
pub const Rows = struct {
    bands: raster.Bands,
    width: u32,
    height: u32,
    is_opaque: bool,

    /// How many bytes of them are made at a time.
    const at_once = 4 << 20;

    /// `picture` and the memory for its pixels are as `pixels` has them. `device_scale`: how many pixels the device has to a CSS pixel, whose sides are whole on those where the
    /// picture has fewer (raster.Area).
    pub fn init(picture: *const Picture, area: platform.Rect, scale: f64, device_scale: ?f64, background: platform.display_list.Color, allocator: Allocator) (Allocator.Error || error{TooLarge})!Rows {
        const width = widthOf(area.width, scale);
        const height = widthOf(area.height, scale);
        if (@as(u64, width) * height > most_pixels) return error.TooLarge;
        return .{
            .bands = try .init(allocator, &picture.list.list, .{ .width = width, .height = height, .scale = scale, .device_scale = device_scale, .x = area.x, .y = area.y, .background = picture.under(background) }, @max(1, at_once / 4 / width)),
            .width = width,
            .height = height,
            .is_opaque = background.alpha == 1,
        };
    }

    pub fn deinit(self: *Rows) void {
        self.bands.deinit();
    }

    pub fn source(self: *Rows) platform.RowSource {
        return .{ .context = self, .rowsFrom = rowsFrom, .is_opaque = self.is_opaque };
    }

    fn rowsFrom(context: *anyopaque, y: u32) callconv(.c) platform.Bytes {
        const self: *Rows = @ptrCast(@alignCast(context));
        invariant.assert(y == self.bands.made, @src());
        return .from(self.bands.next() catch return .empty);
    }
};

/// How many pixels a picture may have: a gigabyte of them, as large as Chrome's largest (16,384 by 16,384), whatever its sides are.
pub const most_pixels = 1 << 28;

/// How many pixels so long a side has.
pub fn widthOf(long: f64, scale: f64) u32 {
    return @intFromFloat(std.math.clamp(@round(long * scale), 1, most_pixels));
}
