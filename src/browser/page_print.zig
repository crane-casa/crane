//! A tab's page as a PDF file (GitHub #717): what `crane --print-to-pdf`, Page.printToPDF and WebDriver's Print Page ask of a top-level traversable. The sheets are the HTML engine's
//! (html.page_print), the file src/picture/pdf's. On the Browser's thread, between tasks.

const std = @import("std");
const dom = @import("dom");
const html = @import("html");
const interfaces = @import("interfaces");
const pdf = @import("pdf");
const platform = @import("platform");
const raster = @import("raster");
const runtime = @import("runtime");
const rendering = @import("rendering.zig");
const Browser = @import("Browser.zig").Browser;

const Allocator = std.mem.Allocator;
const dl = platform.display_list;

/// What who asked is told where a page is more than a print may have (`display_list.Budget`), by each of the ways to ask: error.TooLarge.
pub const too_long = "The page is too long to print";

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
    /// off, Firefox 162 at a fifth.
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

    /// In px.
    fn paper(self: *const Request) html.page_print.Paper {
        var out: html.page_print.Paper = .{ .width = self.width * px, .height = self.height * px, .margins = self.margins, .scale = self.scale, .most = if (self.shrinks) 2 else 1, .is_of_page = self.is_of_page, .has_backgrounds = self.has_backgrounds };
        for (&out.margins) |*margin| margin.* *= px;
        return out;
    }

    fn wants(self: *const Request, n: u32) bool {
        for (self.ranges) |range| if (range.has(n + 1)) return true;
        return self.ranges.len == 0;
    }
};

/// What the page of traversable `id` loads only where it comes near the window is wanted on paper, wherever it stands, and what it shows on paper alone: whether something is on its way now.
fn loadAll(browser: *Browser, id: u64, request: *const Request) bool {
    const window = browser.traversableWindow(id) orelse return false;
    const waited = html.page_print.loadAll(interfaces.Window.get_document(window) catch return false, &request.paper());
    return waited or !hasWhatItShows(browser, id);
}

/// Whether the page has a frame coming, in which it may do something still (page_picture.zig `Coming`).
fn hasFrameComing(browser: *Browser, id: u64) bool {
    const window = browser.traversableWindow(id) orelse return false;
    return rendering.renderingExpectedOf(interfaces.Window.get_document(window) catch return false);
}

const hasWhatItShows = @import("page_picture.zig").hasWhatItShows;

/// A page that has not got all by then is printed as it is: two seconds, as in Chrome 160, whether a picture is missing, a sheet or a font (GitHub #2584).
const most_looks = 40;
const look_ms = 50;

/// A print that waits for what the page has on paper, and for the frame that it has coming: until nothing that it shows is on its way, twice in a row.
pub const Ready = struct {
    allocator: Allocator,
    browser: *Browser,
    id: u64,
    context: *anyopaque,
    then: *const fn (context: *anyopaque) void,
    timers: runtime.TimerInterface,
    timer: runtime.TimerId = 0,
    looks: u32 = 0,
    quiet: u32 = 0,

    /// Asks for all that the page of traversable `id` shows on such paper; `then(context)` is called once, when that is there. Null: nothing is awaited, and nobody is called.
    pub fn of(browser: *Browser, id: u64, request: *const Request, allocator: Allocator, context: *anyopaque, then: *const fn (context: *anyopaque) void) Allocator.Error!?*Ready {
        if (!loadAll(browser, id, request) and !hasFrameComing(browser, id)) return null;
        const timers = (browser.event_loop orelse return null).timerInterface() orelse return null;
        const self = try allocator.create(Ready);
        self.* = .{ .allocator = allocator, .browser = browser, .id = id, .context = context, .then = then, .timers = timers };
        self.timer = timers.setTimeout(look_ms, look, self);
        if (self.timer != 0) return self;
        allocator.destroy(self);
        return null;
    }

    /// Nobody is to be called.
    pub fn drop(self: *Ready) void {
        _ = self.timers.clearTimeout(self.timer);
        self.allocator.destroy(self);
    }

    fn look(data: ?*anyopaque) void {
        const self: *Ready = @ptrCast(@alignCast(data.?));
        self.looks += 1;
        self.quiet = if (hasWhatItShows(self.browser, self.id)) self.quiet + 1 else 0;
        if (self.quiet < 2 and self.looks < most_looks) {
            self.timer = self.timers.setTimeout(look_ms, look, self);
            if (self.timer != 0) return;
        }
        const context, const then = .{ self.context, self.then };
        self.allocator.destroy(self);
        then(context);
    }
};

/// The same from outside of any task, where nobody else waits: `crane --print-to-pdf`.
pub fn settle(browser: *Browser, id: u64, request: *const Request) !void {
    if (!loadAll(browser, id, request)) return;
    const Rest = struct {
        browser: *Browser,
        id: u64,

        fn met(_: *anyopaque) bool {
            return false;
        }
    };
    var rest: Rest = .{ .browser = browser, .id = id };
    var quiet: u32 = 0;
    for (0..most_looks) |_| {
        _ = try browser.spinEventLoopUntil(.{ .context = &rest, .met = Rest.met }, look_ms);
        quiet = if (hasWhatItShows(browser, id)) quiet + 1 else 0;
        if (quiet == 2) return;
    }
}

/// The page of traversable `id` as a file, OWNED by `allocator`. error.NoDocument where it shows none, or nothing lays it out; error.NoRoom where nothing is left of the paper, and error.NoSheet where
/// none of the sheets is wanted that there are.
pub fn ofTraversable(browser: *Browser, id: u64, allocator: Allocator, request: Request) anyerror![]const u8 {
    const window = browser.traversableWindow(id) orelse return error.NoDocument;
    const document = try interfaces.Window.get_document(window);
    var printed = (try html.page_print.of(document, request.paper(), allocator)) orelse return error.NoDocument;
    defer printed.deinit();
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // What a client writes in the margins, one document for each paper and what is free of it.
    const Around = struct { paper: html.print_margins.Paper, margins: html.print_margins.Margins };
    var arounds: std.ArrayList(*Around) = .empty;
    defer for (arounds.items) |own| own.margins.deinit();
    var pictures: std.ArrayList(html.page_picture.Picture) = .empty;
    defer {
        for (pictures.items) |*picture| picture.deinit();
        pictures.deinit(allocator);
    }
    var pages: std.ArrayList(pdf.Page) = .empty;
    const places = try arena.alloc(?u32, printed.sheets.items.len);
    for (places, printed.sheets.items, 0..) |*place, *sheet, n| {
        place.* = null;
        if (!request.wants(@intCast(n))) continue;
        place.* = @intCast(pages.items.len);
        const look = sheet.look;
        const box: pdf.Part = .{ .list = undefined, .area = .of(0, 0, @floatCast(look.size[0]), @floatCast(look.size[1])), .x = @floatCast(sheet.at[0]), .y = @floatCast(sheet.at[1]), .scale = @floatCast(1 / sheet.smaller) };
        var parts: std.ArrayList(pdf.Part) = .empty;
        if (try printed.contexts.seen(look, @intCast(n), .below)) |picture| {
            try parts.append(arena, box);
            parts.items[parts.items.len - 1].list = &picture.list.list;
        }
        // Nothing of the page is in its margins (all three browsers; "Skip to the contents" stands above many a page, for who has no screen).
        const at = printed.placeOf(n);
        try parts.append(arena, .{ .list = at.list, .area = .of(@floatCast(at.x), @floatCast(at.y), @floatCast(at.width), @floatCast(at.height)), .x = @floatCast(at.left), .y = @floatCast(at.top), .scale = @floatCast(1 / at.times) });
        if (try printed.contexts.seen(look, @intCast(n), .over)) |picture| {
            try parts.append(arena, box);
            parts.items[parts.items.len - 1].list = &picture.list.list;
        }
        if (request.margins_have) |templates| {
            const its: html.print_margins.Paper = .{ .size = sheet.size, .above = sheet.at[1] + look.margins[0] / sheet.smaller, .below = sheet.at[1] + look.margins[2] / sheet.smaller, .count = @intCast(places.len) };
            const around = for (arounds.items) |own| {
                if (std.meta.eql(own.paper, its)) break own;
            } else made: {
                const own = try arena.create(Around);
                own.paper = its;
                try arounds.ensureUnusedCapacity(arena, 1);
                own.margins = try html.print_margins.make(document, templates, its, request.has_backgrounds, &printed.contexts.budget, allocator);
                arounds.appendAssumeCapacity(own);
                break :made own;
            };
            try pictures.ensureUnusedCapacity(allocator, 1);
            const whole: dl.Rect = .of(0, 0, @floatCast(sheet.size[0]), @floatCast(sheet.size[1]));
            if (try around.margins.ofSheet(@intCast(n + 1))) |picture| {
                pictures.appendAssumeCapacity(picture);
                const lists = try arena.dupe(dl.List, &.{picture.list.list});
                try parts.append(arena, .{ .list = &lists[0], .area = whole });
            } else if (around.margins.same) |*picture| try parts.append(arena, .{ .list = &picture.list.list, .area = whole });
        }
        try pages.append(arena, .{ .width = @floatCast(sheet.size[0]), .height = @floatCast(sheet.size[1]), .parts = parts.items, .turn = look.turn });
    }
    if (pages.items.len == 0) return error.NoSheet;

    var headings: std.ArrayList(pdf.Heading) = .empty;
    if (request.has_outline) for (try printed.headings(arena)) |own| {
        const page = places[own.n] orelse continue;
        try headings.append(arena, .{ .text = own.is.text, .level = own.is.level, .page = page, .y = @floatCast(own.y) });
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
        // (The lists stand while the file is written: it has what they left, and where it grows there are the old one and one half as large again.)
        .most_bytes = printed.contexts.budget.bytes / 5 * 2,
    }) catch |err| return if (err == error.TooLarge) error.TooLarge else error.OutOfMemory;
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
