//! A tab's page as a PDF file (GitHub #717): what `crane --print-to-pdf`, Page.printToPDF and WebDriver's Print Page ask of a top-level traversable. The sheets are the HTML engine's
//! (html.page_print), the file src/picture/pdf's. On the Browser's thread, between tasks.

const std = @import("std");
const dom = @import("dom");
const html = @import("html");
const interfaces = @import("interfaces");
const pdf = @import("pdf");
const platform = @import("platform");
const raster = @import("raster");
const rendering = @import("rendering.zig");
const Browser = @import("Browser.zig").Browser;

const Allocator = std.mem.Allocator;
const dl = platform.display_list;

/// How many px an inch has (CSS Values 4 6.2).
const px = 96;

pub const Request = struct {
    /// How large a sheet is, in inches: Letter.
    width: f64 = 8.5,
    height: f64 = 11,
    /// What is left free on it, in inches, from the top one round: a centimetre.
    margins: [4]f64 = @splat(1.0 / 2.54),
    /// How large a px of the page is on it, to a 96th of an inch.
    scale: f64 = 1,
    /// Whether the sheets are as large as the page says (`@page`).
    is_of_page: bool = false,
    /// Whether backgrounds are printed that the page does not insist on.
    has_backgrounds: bool = false,
    /// Whether a page that is wider than the paper is made smaller, to the half of it, and cut off at the right behind that. So one that is laid out for a window of 1,280 px is on a Letter sheet
    /// whole, and its letters can still be read; and a box that a page hides far to the right does not make all of it a stripe. Chrome 160 and Safari 27.3 end at two thirds, which cuts such a page
    /// off, Firefox 161 at a fifth.
    shrinks: bool = true,
    /// Which sheets are wanted, of those that there are, from 1. None: all.
    ranges: []const Range = &.{},
    /// Whether the headings of the page are a table of contents.
    has_outline: bool = true,
    /// What is printed above and below the page on each sheet. Null: nothing.
    margins_have: ?html.print_margins.Templates = null,

    pub const Range = struct {
        from: u32,
        to: u32,

        fn has(self: Range, n: u32) bool {
            return n >= self.from and n <= self.to;
        }
    };

    /// Whether something is left of a sheet between its margins.
    pub fn hasRoom(self: *const Request) bool {
        return (self.width - self.margins[1] - self.margins[3]) * px / self.scale >= 1 and (self.height - self.margins[0] - self.margins[2]) * px / self.scale >= 1;
    }

    fn wants(self: *const Request, n: u32) bool {
        for (self.ranges) |range| if (range.has(n + 1)) return true;
        return self.ranges.len == 0;
    }
};

/// What the page of traversable `id` loads only where it comes near the window is wanted on paper, wherever it stands: whether there is something, which is on its way now. Who prints waits
/// then until `isAtRest` says yes twice, a while apart, and no longer than `most_wait_ms`.
pub fn loadAll(browser: *Browser, id: u64) bool {
    const window = browser.traversableWindow(id) orelse return false;
    return html.page_print.loadAll(interfaces.Window.get_document(window) catch return false);
}

/// Whether the page has a frame coming, in which it may do something still (page_picture.zig `Coming`).
pub fn hasFrameComing(browser: *Browser, id: u64) bool {
    const window = browser.traversableWindow(id) orelse return false;
    return rendering.renderingExpectedOf(interfaces.Window.get_document(window) catch return false);
}

/// Whether nothing is on its way to the page or to a frame of it.
pub fn isAtRest(browser: *Browser, id: u64) bool {
    const window = browser.traversableWindow(id) orelse return true;
    const document = interfaces.Window.get_document(window) catch return true;
    if (browser.networkRequestsInFlight(id) != 0) return false;
    var documents = dom.navigables.inclusiveDescendantDocuments(document, browser.allocator);
    defer documents.deinit(browser.allocator);
    for (documents.items) |entry| if (entry.browsing_context) |context| if (browser.networkRequestsInFlight(context.id) != 0) return false;
    return true;
}

pub const most_wait_ms = 10_000;
pub const look_ms = 50;

/// The same from outside of any task, where nobody else waits: `crane --print-to-pdf`.
pub fn settle(browser: *Browser, id: u64) !void {
    if (!loadAll(browser, id)) return;
    const Rest = struct {
        browser: *Browser,
        id: u64,

        fn met(_: *anyopaque) bool {
            return false;
        }
    };
    var rest: Rest = .{ .browser = browser, .id = id };
    var quiet: u32 = 0;
    for (0..most_wait_ms / look_ms) |_| {
        _ = try browser.spinEventLoopUntil(.{ .context = &rest, .met = Rest.met }, look_ms);
        quiet = if (isAtRest(browser, id)) quiet + 1 else 0;
        if (quiet == 2) return;
    }
}

/// The page of traversable `id` as a file, OWNED by `allocator`. error.NoDocument where it shows none, or nothing lays it out; error.NoRoom where nothing is left of the paper, and error.NoSheet where
/// none of the sheets is wanted that there are.
pub fn ofTraversable(browser: *Browser, id: u64, allocator: Allocator, request: Request) anyerror![]const u8 {
    const window = browser.traversableWindow(id) orelse return error.NoDocument;
    const document = try interfaces.Window.get_document(window);
    var paper: html.page_print.Paper = .{ .width = request.width * px, .height = request.height * px, .margins = request.margins, .scale = request.scale, .most = if (request.shrinks) 2 else 1, .is_of_page = request.is_of_page, .has_backgrounds = request.has_backgrounds };
    for (&paper.margins) |*margin| margin.* *= px;
    var printed = (try html.page_print.of(document, paper, allocator)) orelse return error.NoDocument;
    defer printed.deinit();
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const width, const height = printed.size;
    var margins: ?html.print_margins.Margins = if (request.margins_have != null or printed.boxes.contexts.len != 0) try html.print_margins.make(document, request.margins_have, &printed.boxes, printed.paper(), request.has_backgrounds, allocator) else null;
    defer if (margins) |*own| own.deinit();
    var pictures: std.ArrayList(html.page_picture.Picture) = .empty;
    defer {
        for (pictures.items) |*picture| picture.deinit();
        pictures.deinit(allocator);
    }
    var pages: std.ArrayList(pdf.Page) = .empty;
    const places = try arena.alloc(?u32, printed.count);
    for (places, 0..) |*place, n| {
        place.* = null;
        if (!request.wants(@intCast(n))) continue;
        place.* = @intCast(pages.items.len);
        // All of the paper, for what sticks out of what is printed on; but nothing of the sheet above, or of the one below.
        const at = printed.placeOf(@intCast(n));
        const by = at.times;
        const above = @min(at.top * by, at.gap / 2);
        const below = @min((height - at.top) * by - at.height, at.gap / 2);
        const parts = try arena.create([2]pdf.Part);
        parts[0] = .{
            .list = at.list,
            .area = .of(@floatCast(-at.left * by), @floatCast(at.y - above), @floatCast(width * by), @floatCast(above + at.height + @max(0, below))),
            .y = @floatCast(at.top - above / by),
            .scale = @floatCast(1 / by),
        };
        // What is in the margins is over the page, where the two meet, as in Chrome.
        var count: usize = 1;
        if (margins) |*own| {
            try pictures.ensureUnusedCapacity(allocator, 1);
            const list: []const dl.List = if (try own.ofSheet(@intCast(n + 1))) |picture| list: {
                pictures.appendAssumeCapacity(picture);
                break :list try arena.dupe(dl.List, &.{picture.list.list});
            } else if (own.same) |*picture| (&picture.list.list)[0..1] else &.{};
            if (list.len != 0) {
                parts[1] = .{ .list = &list[0], .area = .of(0, 0, @floatCast(width), @floatCast(height)) };
                count = 2;
            }
        }
        try pages.append(arena, .{ .width = @floatCast(width), .height = @floatCast(height), .parts = parts[0..count] });
    }
    if (pages.items.len == 0) return error.NoSheet;

    var headings: std.ArrayList(pdf.Heading) = .empty;
    if (request.has_outline) for (printed.marks.headings.items) |*heading| {
        const n: u32 = @intFromFloat(std.math.clamp(@floor(heading.at.y / printed.sheet.step()), 0, @as(f64, @floatFromInt(places.len - 1))));
        const page = places[n] orelse continue;
        const at = printed.placeOf(n);
        try headings.append(arena, .{ .text = heading.text, .level = heading.level, .page = page, .y = @floatCast((heading.at.y - @as(f64, @floatFromInt(n)) * printed.sheet.step()) / printed.times + at.top) });
    };
    var title = interfaces.Document.get_title(document) catch return error.OutOfMemory;
    defer title.deinit(document.ctx.allocator);
    const language = if (interfaces.Document.get_documentElement(document) catch null) |root| dom.accessibility.attribute(root, "lang") else null;
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    pdf.write(allocator, &out.writer, pages.items, .{
        .title = title.asSlice(),
        .language = language,
        .created = @divFloor(platform.wallNow().ns_since_epoch, std.time.ns_per_s),
        .draw = drawPart,
        .headings = headings.items,
    }) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

/// `raster.draw`, as the document asks for a picture of what PDF cannot say.
fn drawPart(allocator: Allocator, list: *const dl.List, of: pdf.Drawing) Allocator.Error![]u8 {
    return raster.draw(allocator, list, .{ .x = of.x, .y = of.y, .width = of.width, .height = of.height, .scale = of.scale, .background = null });
}

/// `ofTraversable` into the file `path`.
pub fn writeTraversable(browser: *Browser, id: u64, path: []const u8, allocator: Allocator, request: Request) anyerror!void {
    const file = try ofTraversable(browser, id, allocator, request);
    defer allocator.free(file);
    try platform.writeFileAtomic(.from(path), .from(file));
}
