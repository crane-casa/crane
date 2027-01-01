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
const new_file = @import("new_file.zig");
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

/// The page of traversable `id` as a file, OWNED by `allocator`. Errors as of `write`.
pub fn ofTraversable(browser: *Browser, id: u64, allocator: Allocator, request: Request, given_up: ?*const std.atomic.Value(bool)) anyerror![]const u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    // (Where it grows there are the old one and one half as large again.)
    const most = html.page_picture.bytesIn(browser.scope) / 5 * 2;
    write(browser, id, allocator, request, &out.writer, .{ .bytes = most, .given_up = given_up }) catch |err| return if (err == error.WriteFailed) error.OutOfMemory else err;
    return out.toOwnedSlice();
}

pub const Limits = struct {
    /// How large the file may be. Null: as large as the host lets one be (BrowserConfig.print_file_limit).
    bytes: ?u64 = null,
    /// True from the moment on that nobody waits for it.
    given_up: ?*const std.atomic.Value(bool) = null,

    /// How much may be drawn on all sheets together, in bytes of their lists: what takes a machine two minutes or so.
    pub const most_drawn = 32 << 30;
};

/// The page of traversable `id` as a PDF file into `out`, whose flush is the caller's: written from its first byte to its last, some sheets at a time. error.NoDocument where it shows none, or nothing
/// lays it out; error.NoRoom where nothing is left of the paper, error.NoSheet where none of the sheets is wanted that there are, error.TooLarge where it is more than a print may have, and error.GivenUp.
pub fn write(browser: *Browser, id: u64, allocator: Allocator, request: Request, out: *std.Io.Writer, limits: Limits) anyerror!void {
    const window = browser.traversableWindow(id) orelse return error.NoDocument;
    const document = try interfaces.Window.get_document(window);
    var title = interfaces.Document.get_title(document) catch return error.OutOfMemory;
    defer title.deinit(document.ctx.allocator);
    var making: Making = .{ .allocator = allocator, .arena = .init(allocator), .request = &request, .out = out, .document = document, .options = .{
        .title = title.asSlice(),
        .language = if (interfaces.Document.get_documentElement(document) catch null) |root| dom.accessibility.attribute(root, "lang") else null,
        .created = @divFloor(platform.wallNow().ns_since_epoch, std.time.ns_per_s),
        .draw = drawPart,
        .most_bytes = limits.bytes orelse html.page_picture.fileBytesIn(browser.scope),
        .given_up = limits.given_up,
    } };
    defer making.deinit();
    making.make(&limits) catch |err| {
        // (Who has given up has the lists end as if they were too large.)
        if (limits.given_up) |given_up| if (given_up.load(.monotonic)) return error.GivenUp;
        return err;
    };
}

/// A file that is being made.
const Making = struct {
    allocator: Allocator,
    arena: std.heap.ArenaAllocator,
    request: *const Request,
    out: *std.Io.Writer,
    document: *runtime.Instance,
    options: pdf.Options,
    maker: ?*pdf.Maker = null,
    /// Which sheet of the file each of the page's is; none for one that is not wanted.
    places: []const ?u32 = &.{},
    failure: anyerror!void = {},

    fn deinit(self: *Making) void {
        if (self.maker) |maker| maker.end();
        self.arena.deinit();
    }

    fn make(self: *Making, limits: *const Limits) anyerror!void {
        const printed = (html.page_print.of(self.document, self.request.paper(), .{ .context = self, .begin = begin, .take = take, .forget = forget, .wants = wants }, .{
            .bytes = Limits.most_drawn,
            .given_up = limits.given_up,
        }, self.allocator) catch |err| {
            try self.failure;
            return err;
        }) orelse return error.NoDocument;
        // (The fonts of what is in the margins may be its own, until the file is done.)
        defer printed.deinit();
        try self.failure;
        const maker = self.maker.?;
        try self.margins(printed);
        const arena = self.arena.allocator();
        var headings: std.ArrayList(pdf.Heading) = .empty;
        if (self.request.has_outline) for (try printed.headings(arena)) |own| {
            const page = self.places[own.n] orelse continue;
            try headings.append(arena, .{ .text = own.is.text, .level = own.is.level, .page = page, .y = @floatCast(own.y) });
        };
        try maker.finish(headings.items);
    }

    fn from(context: *anyopaque) *Making {
        return @ptrCast(@alignCast(context));
    }

    fn wants(context: *anyopaque, n: u32) bool {
        return from(context).request.wants(n);
    }

    /// Every sheet of the file is there, with nothing on it.
    fn begin(context: *anyopaque, printed: *const html.page_print.Printed) html.page_picture.Taker.Failure!bool {
        const self = from(context);
        self.options.has_levels = self.request.margins_have != null or printed.contexts.hasMargins();
        const maker: *pdf.Maker = try .begin(self.allocator, self.out, self.options);
        self.maker = maker;
        const places = try self.arena.allocator().alloc(?u32, printed.sheets.items.len);
        self.places = places;
        var any = false;
        for (places, printed.sheets.items, 0..) |*place, *sheet, n| {
            place.* = if (self.request.wants(@intCast(n))) try maker.addSheet(sheet.size[0], sheet.size[1], sheet.look.turn) else null;
            any = any or place.* != null;
        }
        if (!any) self.failure = error.NoSheet;
        return any;
    }

    /// Nothing of the page is in its margins (all three browsers; "Skip to the contents" stands above many a page, for who has no screen).
    fn take(context: *anyopaque, printed: *const html.page_print.Printed, n: u32, list: *const dl.List) html.page_picture.Taker.Failure!void {
        const self = from(context);
        const at = printed.placeOf(n);
        const part: pdf.Part = .{ .list = list, .area = .of(@floatCast(at.x), @floatCast(at.y), @floatCast(at.width), @floatCast(at.height)), .x = @floatCast(at.left), .y = @floatCast(at.top), .scale = @floatCast(1 / at.times) };
        return self.maker.?.draw(self.places[n] orelse return, .page, &.{part});
    }

    fn forget(context: *anyopaque) void {
        from(context).maker.?.forget();
    }

    /// What the page says of its margins (`@page`), and what the client writes there, sheet after sheet.
    fn margins(self: *Making, printed: *html.page_print.Printed) anyerror!void {
        if (!self.options.has_levels) return;
        const maker = self.maker.?;
        const arena = self.arena.allocator();
        // What a client writes, one document for each paper and what is free of it.
        const Around = struct { paper: html.print_margins.Paper, margins: html.print_margins.Margins };
        var arounds: std.ArrayList(*Around) = .empty;
        defer for (arounds.items) |own| own.margins.deinit();
        for (self.places, printed.sheets.items, 0..) |place, *sheet, n| {
            const page = place orelse continue;
            const look = sheet.look;
            const box: pdf.Part = .{ .list = undefined, .area = .of(0, 0, @floatCast(look.size[0]), @floatCast(look.size[1])), .x = @floatCast(sheet.at[0]), .y = @floatCast(sheet.at[1]), .scale = @floatCast(1 / sheet.smaller) };
            if (try printed.contexts.seen(look, @intCast(n), .below)) |picture| {
                var part = box;
                part.list = &picture.list.list;
                try maker.draw(page, .below, &.{part});
            }
            var above: [2]pdf.Part = undefined;
            var count: usize = 0;
            if (try printed.contexts.seen(look, @intCast(n), .over)) |picture| {
                above[0] = box;
                above[0].list = &picture.list.list;
                count = 1;
            }
            var own_picture: ?html.page_picture.Picture = null;
            defer if (own_picture) |*picture| picture.deinit();
            if (self.request.margins_have) |templates| {
                const its: html.print_margins.Paper = .{ .size = sheet.size, .above = sheet.at[1] + look.margins[0] / sheet.smaller, .below = sheet.at[1] + look.margins[2] / sheet.smaller, .count = @intCast(self.places.len) };
                const around = for (arounds.items) |own| {
                    if (std.meta.eql(own.paper, its)) break own;
                } else made: {
                    const own = try arena.create(Around);
                    own.paper = its;
                    try arounds.ensureUnusedCapacity(arena, 1);
                    own.margins = try html.print_margins.make(self.document, templates, its, self.request.has_backgrounds, &printed.contexts.budget, self.allocator);
                    arounds.appendAssumeCapacity(own);
                    break :made own;
                };
                own_picture = try around.margins.ofSheet(@intCast(n + 1));
                const list = if (own_picture) |*picture| &picture.list.list else if (around.margins.same) |*picture| &picture.list.list else null;
                if (list) |its_list| {
                    above[count] = .{ .list = its_list, .area = .of(0, 0, @floatCast(sheet.size[0]), @floatCast(sheet.size[1])) };
                    count += 1;
                }
            }
            if (count != 0) try maker.draw(page, .above, above[0..count]);
            maker.forget();
            printed.contexts.forget();
        }
    }
};

/// `raster.draw`, as the document asks for a picture of what PDF cannot say.
fn drawPart(allocator: Allocator, list: *const dl.List, of: pdf.Drawing) Allocator.Error![]u8 {
    return raster.draw(allocator, list, .{ .x = of.x, .y = of.y, .width = of.width, .height = of.height, .scale = of.scale, .background = null });
}

/// `write` into a file that has no name (platform.createUnnamedFile), and how long that is. The caller's, who closes it.
pub fn writeUnnamed(browser: *Browser, id: u64, allocator: Allocator, request: Request, given_up: ?*const std.atomic.Value(bool)) anyerror!struct { platform.OpenFile, u64 } {
    const file = try platform.createUnnamedFile();
    errdefer platform.closeFile(file) catch {};
    const into = try allocator.create(new_file.Into);
    defer allocator.destroy(into);
    into.begin(file);
    try write(browser, id, allocator, request, &into.writer, .{ .given_up = given_up });
    try into.writer.flush();
    return .{ file, into.len };
}
