//! A tab's page as a PDF file (GitHub #717): what `crane --print-to-pdf`, Page.printToPDF and WebDriver's Print Page ask of a top-level traversable. The sheets are the HTML engine's
//! (html.page_print), the file src/picture/pdf's. On the Browser's thread, between tasks.

const std = @import("std");
const dom = @import("dom");
const html = @import("html");
const interfaces = @import("interfaces");
const pdf = @import("pdf");
const platform = @import("platform");
const raster = @import("raster");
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

    pub const Range = struct {
        from: u32,
        to: u32,

        fn has(self: Range, n: u32) bool {
            return n >= self.from and n <= self.to;
        }
    };

    /// What is printed on of a sheet, in px of the page; null where nothing is left of it.
    pub fn sheet(self: *const Request) ?platform.PrintSheet {
        const by = px / self.scale;
        const out: platform.PrintSheet = .{
            .width = (self.width - self.margins[1] - self.margins[3]) * by,
            .height = (self.height - self.margins[0] - self.margins[2]) * by,
            .gap = (self.margins[0] + self.margins[2]) * by,
            .most = if (self.shrinks) 2 else 1,
        };
        return if (out.width >= 1 and out.height >= 1 and out.width <= platform.max_layout_length and out.height <= platform.max_layout_length) out else null;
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

/// The page of traversable `id` as a file, OWNED by `allocator`. error.NoDocument where it shows none, or nothing lays it out; error.NoSheet where the paper has no room, or none of the sheets is
/// wanted that there are.
pub fn ofTraversable(browser: *Browser, id: u64, allocator: Allocator, request: Request) anyerror![]const u8 {
    const window = browser.traversableWindow(id) orelse return error.NoDocument;
    const document = try interfaces.Window.get_document(window);
    const asked = request.sheet() orelse return error.NoSheet;
    var printed = (try html.page_print.of(document, asked, request.has_backgrounds, allocator)) orelse return error.NoDocument;
    defer printed.deinit();
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const its = printed.sheet;
    const step = its.height + its.gap;
    // How many px of the list a px of the paper has.
    const by = its.width / ((request.width - request.margins[1] - request.margins[3]) * px);
    const width = request.width * px;
    const height = request.height * px;
    var pages: std.ArrayList(pdf.Page) = .empty;
    const places = try arena.alloc(?u32, printed.sheets.count);
    for (places, 0..) |*place, n| {
        place.* = null;
        if (!request.wants(@intCast(n))) continue;
        place.* = @intCast(pages.items.len);
        const part = try arena.create([1]pdf.Part);
        part[0] = .{
            .list = &printed.picture.list.list,
            .area = .of(
                @floatCast(-request.margins[3] * px * by),
                @floatCast(@as(f64, @floatFromInt(n)) * step - request.margins[0] * px * by),
                @floatCast(width * by),
                @floatCast(height * by),
            ),
            .scale = @floatCast(1 / by),
        };
        try pages.append(arena, .{ .width = @floatCast(width), .height = @floatCast(height), .parts = part });
    }
    if (pages.items.len == 0) return error.NoSheet;

    var headings: std.ArrayList(pdf.Heading) = .empty;
    if (request.has_outline) for (printed.marks.headings.items) |*heading| {
        const n = std.math.clamp(@floor(heading.at.y / step), 0, @as(f64, @floatFromInt(places.len - 1)));
        const page = places[@intFromFloat(n)] orelse continue;
        try headings.append(arena, .{ .text = heading.text, .level = heading.level, .page = page, .y = @floatCast((heading.at.y - n * step) / by + request.margins[0] * px) });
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
