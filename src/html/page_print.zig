//! A document on sheets of paper (GitHub #717): what `crane --print-to-pdf` and Page.printToPDF make a file of. The media of the page are those of paper while it is laid out for that
//! (protocol 6.9 `printList`), so its styles are; what is on the screen is as it was before.
//!
//! PAGES OF SEVERAL WIDTHS. A page says how large its sheets are, of each name other ones (`@page wide { size: landscape }`), and the first one may have more room than the others. A list of sheets
//! is of one width, for its lines are broken by that: so the document is laid out once for each width that a sheet of it has, and each sheet is taken from the list that is as wide as it is. From one
//! list to another it goes where the two have a sheet that begins with the same thing: a page of another name does in each. Where a paragraph goes on from a sheet of one width to one of another
//! there is no such place; it goes on as it was, and what is wider than its sheet is made smaller until all of it is there. (Chrome and Firefox break the lines
//! again from there on: there each sheet has a width of its own.)

const std = @import("std");
const dropping = @import("dropping");
const dom = @import("dom");
const platform = @import("platform");
const runtime = @import("runtime");
const page_contexts = @import("page_contexts.zig");
const page_picture = @import("page_picture.zig");
const simple_dialogs = @import("simple_dialogs.zig");
const sorting = @import("sorting");

const Allocator = std.mem.Allocator;
const Contexts = page_contexts.Contexts;
const Look = page_contexts.Look;

pub const Error = Allocator.Error || platform.Error || page_picture.Taker.Failure || error{NoRoom};

/// What somebody asks to print on, in px. The page's own rules have a say in it: its margins are taken before these, as Chrome 160 and Firefox 161 do.
pub const Paper = struct {
    width: f64,
    height: f64,
    /// What is left free, from the top one round.
    margins: [4]f64,
    /// How large a px of the page is.
    scale: f64 = 1,
    /// How much smaller all is made at the most, for a page that is wider than the paper.
    most: f64 = 1,
    /// Whether the sheets are as large as the page says. Else what it says is in the middle of the ones that there are, made smaller if it is larger than these.
    is_of_page: bool = false,
    has_backgrounds: bool = false,
};

/// Who takes the sheets of a page.
pub const Taker = struct {
    context: *anyopaque,
    /// How many there are and how each looks is known, and nothing is taken yet. False: no more is wanted.
    begin: *const fn (context: *anyopaque, printed: *const Printed) page_picture.Taker.Failure!bool,
    /// `list` has sheet `n` of them, at `place`. It is let go of after the next one that has another list.
    take: *const fn (context: *anyopaque, printed: *const Printed, n: u32, list: *const platform.display_list.List) page_picture.Taker.Failure!void,
    /// The list that the last sheets were in is let go of.
    forget: *const fn (context: *anyopaque) void,
    wants: *const fn (context: *anyopaque, n: u32) bool,
};

/// The document on sheets that are all as wide as one another.
const Layout = struct {
    /// What the lists were of: the pixels of the page's pictures, and the words of its headings.
    kept: ?page_picture.Picture = null,
    marks: dom.print_marks.Marks,
    /// How long the lines are of what is printed on, as it was asked for, and by how much larger that is in the list.
    along: f64,
    times: f64,
    sheets: []const platform.PrintedSheet,
    /// The sheet that begins with this is one with another number in the end, by so much; and so are those behind it.
    known: Known,

    const Known = struct { begins: u32 = 0, more: i64 = 0 };
};

pub const Sheet = struct {
    look: *Look,
    /// Which list it is in, and which one of that.
    layout: u32,
    n: u32,
    /// The paper, in px, where the page box is on it, and by how much smaller that is there than it says.
    size: [2]f64,
    at: [2]f64,
    smaller: f64,
};

/// Where a sheet is in its list, and how large what is seen of the page is there; and where that is on the paper, and how many px of the list one of that has.
pub const Place = struct { x: f64, y: f64, width: f64, height: f64, left: f64, top: f64, times: f64 };

pub const Printed = struct {
    allocator: Allocator,
    paper: Paper,
    contexts: *Contexts,
    arena: std.heap.ArenaAllocator,
    layouts: std.ArrayList(Layout) = .empty,
    sheets: std.ArrayList(Sheet) = .empty,
    /// How the lines of the page run, and those behind them.
    is_vertical: bool = false,
    is_from_right: bool = false,

    pub fn deinit(self: *Printed) void {
        for (self.layouts.items) |*own| if (own.kept) |*kept| kept.deinit();
        self.layouts.deinit(self.allocator);
        self.sheets.deinit(self.allocator);
        self.contexts.destroy();
        self.arena.deinit();
        self.allocator.destroy(self);
    }

    pub fn placeOf(self: *const Printed, n: usize) Place {
        const sheet = &self.sheets.items[n];
        const look = sheet.look;
        const own = &self.layouts.items[sheet.layout];
        const times = @max(own.times / self.paper.scale, own.along * own.times / look.area[@intFromBool(self.is_vertical)]);
        const area = own.sheets[sheet.n].area;
        const top, const right, const bottom, const left = look.paddings;
        return .{
            // (Lines that go to the left begin at the right.)
            .x = area.x + (if (self.is_from_right) area.width - look.area[0] * times else 0) - left * times,
            .y = area.y - top * times,
            .width = (left + look.area[0] + right) * times,
            .height = (top + look.area[1] + bottom) * times,
            .left = sheet.at[0] + (look.margins[3] + look.borders[3]) / sheet.smaller,
            .top = sheet.at[1] + (look.margins[0] + look.borders[0]) / sheet.smaller,
            .times = times * sheet.smaller,
        };
    }

    /// A heading of the page, on sheet `n` and `y` below the upper edge of the paper.
    pub const Heading = struct {
        n: u32,
        y: f64,
        is: *const dom.print_marks.Marks.Heading,

        fn isBefore(_: void, a: Heading, b: Heading) bool {
            return a.is.order < b.is.order;
        }
    };

    /// The headings that are on the sheets, in the order of the page. OWNED.
    pub fn headings(self: *const Printed, allocator: Allocator) Allocator.Error![]const Heading {
        var all: std.ArrayList(Heading) = .empty;
        errdefer all.deinit(allocator);
        for (self.sheets.items, 0..) |*sheet, n| {
            const own = &self.layouts.items[sheet.layout];
            const place = self.placeOf(n);
            for (own.marks.headings.items) |*heading| {
                if (nearest(own.sheets, heading.at) != sheet.n) continue;
                try all.append(allocator, .{ .n = @intCast(n), .y = place.top + (heading.at.y - place.y) / place.times, .is = heading });
            }
        }
        sorting.stable(Heading, all.items, {}, Heading.isBefore);
        return all.toOwnedSlice(allocator);
    }
};

/// The sheet that `at` is on, or stands out of.
fn nearest(sheets: []const platform.PrintedSheet, at: platform.display_list.Point) usize {
    var out: usize = 0;
    var least = std.math.inf(f64);
    for (sheets, 0..) |*sheet, n| {
        const area = &sheet.area;
        const away = @abs(at.x - std.math.clamp(at.x, area.x, area.x + area.width)) + @abs(at.y - std.math.clamp(at.y, area.y, area.y + area.height));
        if (away < least) out, least = .{ n, away };
        if (away == 0) break;
    }
    return out;
}

/// What `document` and its frames need for `paper` begins to load: what waits until it comes near the window, what the page shows on paper alone, and what its rules put around it there. Whether there is
/// something that waited. (Blink loads the lazy frames and pictures, Document::WillPrintSoon, and prints without a picture that no screen had: a logo of the print style sheet is there the second time.)
pub fn loadAll(document: *runtime.Instance, paper: *const Paper) bool {
    const allocator = document.ctx.allocator;
    var documents = dom.navigables.inclusiveDescendantDocuments(document, allocator);
    defer documents.deinit(allocator);
    var any = false;
    for (documents.items) |entry| if (runtime.SlabAllocator.generationOf(entry.document) == entry.generation) {
        if (dom.lazy_load_observer.loadAll(entry.document)) any = true;
    };
    const window = (@import("interfaces").Document.get_defaultView(document) catch null) orelse return any;
    const context = dom.browser_state.browsingContextOf(window) orelse return any;
    const asked = areaOf(paper);
    if (context.parent != null or context.printing != null or !hasRoom(asked)) return any;
    context.printing = .{ .window = asked, .asked = asked, .sheet = sizeOf(paper) };
    context.layoutInputsMoved();
    defer {
        context.printing = null;
        context.layoutInputsMoved();
    }
    for (documents.items) |entry| if (runtime.SlabAllocator.generationOf(entry.document) == entry.generation) {
        // (Without memory for them the page is printed without them.)
        dom.style.lookAgain(entry.document) catch {};
    };
    const contexts = Contexts.make(document, page_contexts.Asked.of(paper), allocator) catch return any;
    defer contexts.destroy();
    contexts.ask() catch {};
    return any;
}

fn areaOf(paper: *const Paper) platform.Size {
    return .{ .width = (paper.width - paper.margins[1] - paper.margins[3]) / paper.scale, .height = (paper.height - paper.margins[0] - paper.margins[2]) / paper.scale };
}

fn sizeOf(paper: *const Paper) platform.Size {
    return .{ .width = paper.width / paper.scale, .height = paper.height / paper.scale };
}

/// What ends a print that would go on: more than `bytes` of all of its lists together, or a word that nobody waits for it any more.
pub const Ends = struct { bytes: u64, given_up: ?*const std.atomic.Value(bool) = null };

/// What is printed of `document`, the page of a top-level traversable; null where no window shows it, or no renderer lays it out on paper, and error.NoRoom where nothing is left of the paper. The page is
/// told before and after ("printing steps", HTML 8.9.2, steps 3 and 5), and its lists of media queries between that and its layout, as Chrome 160, Firefox 161 and Safari 27.3 do.
///
/// `taker` has the sheets while the page is laid out on them, some at a time. What is printed in their margins is not among them (page_contexts.zig, print_margins.zig): that is asked for after this.
pub fn of(document: *runtime.Instance, paper: Paper, taker: Taker, ends: Ends, allocator: Allocator) Error!?*Printed {
    if (platform.capabilities.layout == .unsupported) return null;
    const window = (@import("interfaces").Document.get_defaultView(document) catch null) orelse return null;
    const context = dom.browser_state.browsingContextOf(window) orelse return null;
    if (context.parent != null or context.printing != null) return null;
    const id = context.id;
    const navigables = context.navigables orelse return null;
    const asked = areaOf(&paper);
    if (!hasRoom(asked)) return error.NoRoom;
    simple_dialogs.fireAtTree(document, "beforeprint");
    defer simple_dialogs.fireAtTree(document, "afterprint");
    // (A script may have closed the window by now, or gone elsewhere.)
    if (navigables.byId(id) != context or context.getActiveDocument() != @as(*anyopaque, document)) return null;
    context.printing = .{ .window = asked, .asked = asked, .sheet = sizeOf(&paper) };
    context.layoutInputsMoved();
    defer if (navigables.byId(id) == context) {
        context.printing = null;
        context.layoutInputsMoved();
        dom.update_the_rendering.requestFrame(document);
    };
    var documents = dom.navigables.inclusiveDescendantDocuments(document, allocator);
    defer documents.deinit(allocator);
    for (documents.items) |entry| if (runtime.SlabAllocator.generationOf(entry.document) == entry.generation) dom.style.reportMediaQueryChanges(entry.document);
    if (navigables.byId(id) != context or context.getActiveDocument() != @as(*anyopaque, document)) return null;

    const out = try allocator.create(Printed);
    out.* = .{
        .allocator = allocator,
        .paper = paper,
        .contexts = Contexts.make(document, .of(&paper), allocator) catch |err| {
            allocator.destroy(out);
            return err;
        },
        .arena = .init(allocator),
    };
    errdefer out.deinit();
    out.contexts.budget.ever, out.contexts.budget.given_up = .{ ends.bytes, ends.given_up };
    var laying: Laying = .{ .out = out, .document = document, .most = paper.most, .taker = &taker, .first = undefined };
    for (out.contexts.looks) |*all| for (all) |look| {
        if (!hasRoom(.{ .width = look.area[0] / paper.scale, .height = look.area[1] / paper.scale })) return error.NoRoom;
        for (look.area, 0..) |own, axis| laying.highest = @max(laying.highest, (own + look.paddings[1 - axis] + look.paddings[3 - axis]) / paper.scale);
    };
    out.is_vertical = out.contexts.is_vertical;
    // The window is as large as the first sheet, whose name the layout knows alone, and how the lines run.
    laying.first = out.contexts.lookOf(0, &.{});
    for (0..4) |round| {
        laying.letGo();
        laying.window = .{ .width = laying.first.area[0] / paper.scale, .height = laying.first.area[1] / paper.scale };
        context.printing = .{ .window = laying.window, .asked = asked, .sheet = sizeOf(&paper) };
        context.layoutInputsMoved();
        laying.stage = if (round == 3) .last else .first;
        if (!try laying.add(laying.alongOf(laying.first), .{})) {
            out.deinit();
            return null;
        }
        if (laying.stage == .taken) return out;
        const was = laying.first;
        laying.first = out.contexts.lookOf(0, &out.layouts.items[0].sheets[0]);
        const is_vertical = laying.printed.is_vertical;
        if (is_vertical == out.is_vertical and std.meta.eql(laying.first.area, was.area)) break;
        out.is_vertical = is_vertical;
    }
    // Who gives the sheets several widths has a mind of what is on each: none is made smaller for what is on another.
    laying.stage = .telling;
    laying.most = 1;
    if (out.layouts.items[0].times != 1) {
        laying.letGo();
        _ = try laying.add(laying.alongOf(laying.first), .{});
    }
    laying.tellDirection();
    try laying.choose();
    if (!try taker.begin(taker.context, out)) return out;
    // (Each of them is laid out once more to be taken, and the one before is let go of.)
    laying.stage = .taking;
    for (0..out.layouts.items.len) |at| {
        laying.at = @intCast(at);
        for (out.sheets.items) |*sheet| {
            if (sheet.layout == at) break;
        } else continue;
        try laying.takeAgain();
    }
    return out;
}

fn hasRoom(area: platform.Size) bool {
    return area.width >= 1 and area.height >= 1 and area.width <= platform.max_layout_length and area.height <= platform.max_layout_length;
}

const Laying = struct {
    out: *Printed,
    document: *runtime.Instance,
    window: platform.Size = .{ .width = 0, .height = 0 },
    highest: f64 = 0,
    most: f64,
    /// What the last list came to.
    printed: platform.PrintedSheets = .{},
    /// Of the list that is made now.
    sheets: std.ArrayList(platform.PrintedSheet) = .empty,
    known: Layout.Known = .{},
    more: i64 = 0,
    failure: Allocator.Error!void = {},
    taker: *const Taker,
    /// What the first sheet looks like, as far as it is known.
    first: *Look,
    stage: Stage = .first,
    /// Which layout is taken now.
    at: u32 = 0,
    /// Which sheet of the document each sheet of that layout is; none for one that is in none.
    numbers: []const ?u32 = &.{},

    const Stage = enum {
        /// The sheets are taken if the window is as large as the first of them, and all are as wide.
        first,
        /// The same, however large the window is.
        last,
        /// They are told alone.
        telling,
        taking,
        /// They were all as wide as one another, and are taken.
        taken,
    };

    /// (What sticks out of a sheet is between it and the next one, and is not seen there.)
    const gap = 256;
    const most_layouts = 32;

    /// How long the lines are on a sheet that looks like `own`.
    fn alongOf(self: *const Laying, own: *const Look) f64 {
        return own.area[@intFromBool(self.out.is_vertical)] / self.out.paper.scale;
    }

    /// Whether the sheets of the first list are of several widths.
    fn hasSeveral(self: *const Laying) bool {
        const its = &self.out.layouts.items[0];
        for (its.sheets, 0..) |*sheet, n| if (@abs(self.alongOf(self.out.contexts.lookOf(@intCast(n), sheet)) - its.along) > 0.01) return true;
        return false;
    }

    /// The document in sheets with lines `along` long; false where nothing lays it out.
    fn add(self: *Laying, along: f64, known: Layout.Known) Error!bool {
        const out = self.out;
        self.sheets = .empty;
        self.known, self.more = .{ known, 0 };
        const sheet: platform.PrintSheet = .{
            .width = along,
            .height = if (out.is_vertical) self.window.width else self.window.height,
            .window = self.window,
            .step = self.highest + gap,
            .most = self.most,
            .context = self,
            .look = look,
            .tell = tell,
        };
        try out.layouts.ensureUnusedCapacity(out.allocator, 1);
        if (self.stage != .taking) out.layouts.appendAssumeCapacity(.{ .marks = undefined, .along = along, .times = 1, .sheets = &.{}, .known = known });
        const made = try page_picture.make(self.document, .{ .paper = .{
            .sheet = sheet,
            .has_backgrounds = out.paper.has_backgrounds,
            .budget = &out.contexts.budget,
            .taker = .{ .context = self, .begin = isToBeTaken, .take = take, .wants = wants },
        } }, out.allocator) orelse return false;
        const own = self.layoutNow();
        own.kept, own.marks, own.times, own.sheets = .{ made[0], made[2], made[1].times, self.sheets.items };
        self.printed = made[1];
        try self.failure;
        return self.sheets.items.len != 0;
    }

    fn layoutNow(self: *Laying) *Layout {
        const all = self.out.layouts.items;
        return if (self.stage == .taking) &all[self.at] else &all[all.len - 1];
    }

    /// The layouts that there are.
    fn letGo(self: *Laying) void {
        for (self.out.layouts.items) |*own| if (own.kept) |*kept| kept.deinit();
        dropping.all(&self.out.layouts);
    }

    fn from(context: *anyopaque) *Laying {
        return @ptrCast(@alignCast(context));
    }

    fn take(context: *anyopaque, first: u32, count: u32, list: *const platform.display_list.List) page_picture.Taker.Failure!void {
        const self = from(context);
        for (first..first + count) |k| if (self.numbers[k]) |n| try self.taker.take(self.taker.context, self.out, n, list);
        self.taker.forget(self.taker.context);
    }

    fn wants(context: *anyopaque, k: u32) bool {
        const self = from(context);
        return if (self.numbers[k]) |n| self.taker.wants(self.taker.context, n) else false;
    }

    /// All sheets of this layout are told. Whether they are taken as they are: almost every document has one width for all of them.
    fn isToBeTaken(context: *anyopaque, all: *const platform.PrintedSheets) page_picture.Taker.Failure!bool {
        const self = from(context);
        const out = self.out;
        try self.failure;
        if (self.stage == .telling) return false;
        const own = self.layoutNow();
        own.sheets, own.times = .{ self.sheets.items, all.times };
        if (self.stage != .taking) {
            const now = out.contexts.lookOf(0, &own.sheets[0]);
            if (all.is_vertical != out.is_vertical or !std.meta.eql(now.area, self.first.area)) {
                if (self.stage == .first) return false;
                out.is_vertical = all.is_vertical;
            }
            self.first = now;
            if (self.hasSeveral()) return false;
            self.tellDirection();
            self.choose() catch |err| return switch (err) {
                error.OutOfMemory, error.TooLarge, error.GivenUp, error.WriteFailed => |same| same,
                // (A list of one width asks for no other.)
                else => error.OutOfMemory,
            };
            self.stage = .taken;
            if (!try self.taker.begin(self.taker.context, out)) return false;
        }
        const numbers = try out.arena.allocator().alloc(?u32, own.sheets.len);
        @memset(numbers, null);
        const at: u32 = if (self.stage == .taking) self.at else @intCast(out.layouts.items.len - 1);
        for (out.sheets.items, 0..) |*sheet, n| if (sheet.layout == at and sheet.n < numbers.len) {
            numbers[sheet.n] = @intCast(n);
        };
        self.numbers = numbers;
        return true;
    }

    /// The layout that is taken now, as it was laid out before.
    fn takeAgain(self: *Laying) Error!void {
        const own = &self.out.layouts.items[self.at];
        if (own.kept) |*kept| kept.deinit();
        own.kept = null;
        if (!try self.add(own.along, own.known)) return error.OutOfMemory;
    }

    /// Of two lines of a page one is to the left of the other where the sheets are.
    fn tellDirection(self: *Laying) void {
        const all = self.out.layouts.items[0].sheets;
        self.out.is_from_right = self.out.is_vertical and all.len > 1 and all[1].area.x < all[0].area.x;
    }

    fn look(context: ?*anyopaque, n: u32, sheet: *const platform.PrintedSheet, to: *platform.PrintPage) callconv(.c) void {
        const self: *Laying = @ptrCast(@alignCast(context));
        if (self.known.begins != 0 and sheet.begins == self.known.begins) self.more = self.known.more;
        const own = self.out.contexts.lookOf(@intCast(@max(0, n + self.more)), sheet);
        const scale = self.out.paper.scale;
        to.height = own.area[@intFromBool(!self.out.is_vertical)] / scale;
        to.is_right = self.out.contexts.isRight(@intCast(@max(0, n + self.more)));
        for (&to.around, own.paddings) |*more, padding| more.* = padding / scale;
    }

    fn tell(context: ?*anyopaque, n: u32, sheet: *const platform.PrintedSheet) callconv(.c) void {
        const self: *Laying = @ptrCast(@alignCast(context));
        // (The list may be written more than once.)
        if (n == 0) self.sheets = .empty;
        self.sheets.append(self.out.arena.allocator(), sheet.*) catch |err| {
            self.failure = err;
        };
    }

    /// Each sheet, from the list that is as wide as it is.
    fn choose(self: *Laying) Error!void {
        const out = self.out;
        const contexts = out.contexts;
        var kinds: std.ArrayList(platform.PrintedSheet) = .empty;
        var at: u32 = 0;
        var k: u32 = 0;
        while (true) {
            const n: u32 = @intCast(out.sheets.items.len);
            const own = out.layouts.items[at].sheets[k];
            const its_look = contexts.lookOf(n, &own);
            const along = self.alongOf(its_look);
            if (@abs(along - out.layouts.items[at].along) > 0.01 and own.begins != 0) if (try self.goOn(along, own.begins, n)) |there| {
                at, k = there;
            };
            try kinds.append(out.arena.allocator(), out.layouts.items[at].sheets[k]);
            try out.sheets.append(out.allocator, self.sheetOf(its_look, at, k));
            k += 1;
            // (Two lists that go back and forth between them are none that there are.)
            if (k == out.layouts.items[at].sheets.len or n > 1 << 20) break;
        }
        contexts.kinds = kinds.items;
        contexts.count = @intCast(out.sheets.items.len);
    }

    /// The list whose lines are `along` long, and which sheet of it begins with `begins`, for sheet `n` in the end.
    fn goOn(self: *Laying, along: f64, begins: u32, n: u32) Error!?struct { u32, u32 } {
        const out = self.out;
        for (0..2) |_| {
            for (out.layouts.items, 0..) |*own, at| if (@abs(own.along - along) <= 0.01) for (own.sheets, 0..) |*sheet, k| if (sheet.begins == begins) {
                // (Whether it is a left one or a right one there, and the first.)
                const taken = if (own.known.begins == begins) @as(i64, @intCast(k)) + own.known.more else @as(i64, @intCast(k));
                if (taken == n or self.isAnyNumber(sheet, n)) return .{ @intCast(at), @intCast(k) };
            };
            if (out.layouts.items.len >= most_layouts) return null;
            // Which one it would be there nobody knows before.
            var as_first: i64 = 0;
            for (out.layouts.items) |*own| if (@abs(own.along - along) <= 0.01) for (own.sheets, 0..) |*sheet, k| if (sheet.begins == begins) {
                as_first = @as(i64, n) - @as(i64, @intCast(k));
            };
            if (!try self.add(along, .{ .begins = begins, .more = as_first })) return null;
        }
        return null;
    }

    /// Whether a sheet like `sheet` is as high whatever its number is.
    fn isAnyNumber(self: *const Laying, sheet: *const platform.PrintedSheet, n: u32) bool {
        const contexts = self.out.contexts;
        const one = contexts.lookOf(n + 1, sheet);
        const other = contexts.lookOf(n + 2, sheet);
        return std.meta.eql(one.area, other.area);
    }

    fn sheetOf(self: *const Laying, its_look: *Look, at: u32, k: u32) Sheet {
        const paper = &self.out.paper;
        const box = its_look.size;
        var out: Sheet = .{ .look = its_look, .layout = at, .n = k, .size = box, .at = .{ 0, 0 }, .smaller = 1 };
        if (paper.is_of_page) return out;
        // A sheet may lie as the page wants it to. What is larger than it is made smaller, and stands in the middle.
        const turns = its_look.lies or its_look.says_size and (box[0] > box[1]) != (paper.width > paper.height);
        out.size = if (!its_look.says_size) box else if (turns) .{ paper.height, paper.width } else .{ paper.width, paper.height };
        out.smaller = @max(1, box[0] / out.size[0], box[1] / out.size[1]);
        for (&out.at, out.size, box) |*own, whole, its| own.* = (whole - its / out.smaller) / 2;
        return out;
    }
};
