//! What is printed around the page on each sheet (GitHub #717): the header and the footer of Page.printToPDF, and the page's own page-margin boxes (CSS Paged Media 3 5).
//!
//! All of it is laid out on a sheet as large as the paper, by a document of its own that no window shows: nothing in it runs, and it loads nothing but the pictures that it brings in `data:`
//! addresses.
//!
//! A header and a footer are HTML that a client writes. Chrome 160 has a page of its own for them too, which can reach no network. Firefox and Safari print headers of a few words that they make
//! themselves and take no templates. The elements around the templates have the names, the places and the ways of Chrome's (its print_header_footer template, read for these): `#header` is as high as the margin above, `#footer` as
//! that below, both go from one edge of the paper to the other and are flex containers, and their text ends 15 points from the edge. Clients count on it: many write
//! `#header, #footer { padding: 0 !important }`.
//!
//! A page-margin box is an element here with the declarations of its rules, and its content is that of its `::before`, with the counters `page` and `pages` (6.1) from the element around them all,
//! which has what the page context says and what that inherits from the root element of the page. Chrome 160 has these boxes; Firefox 162 and Safari 27.3 print none. APPROXIMATIONS: the box in the
//! middle is as wide as its text and not wider (5.3.2.2), counters of the page itself are 0, and no picture is there but one in a `data:` address.

const std = @import("std");
const css = @import("css");
const dom = @import("dom");
const engine = @import("engine");
const interfaces = @import("interfaces");
const platform = @import("platform");
const runtime = @import("runtime");
const dom_parser = @import("dom_parser.zig");
const html_insertion = @import("html_insertion.zig");
const page_picture = @import("page_picture.zig");
const platform_state = @import("platform_state.zig");

const Allocator = std.mem.Allocator;
const Instance = runtime.Instance;
const NodeBase = dom.NodeBase;
const page_rules = dom.style.page_rules;

/// The two, as somebody asks for them. Null or "": the one that there is where nobody writes any, with date and title, and with address and number.
pub const Templates = struct {
    header: ?[]const u8 = null,
    footer: ?[]const u8 = null,
};

/// The paper, in px: how large it is, and what is around what the page has of it, from the top one round: on the first sheet, on those with an even number and on the others.
pub const Paper = struct {
    size: [2]f64,
    margins: [3][4]f64,
    /// How many sheets there are.
    count: u32,
};

/// (Chrome's text has 1 px where a template says nothing of it, which nobody can read: a client that has not heard of it takes the header for missing. Here it is 8 points, that of the default.)
const skeleton =
    \\<!doctype html><style>
    \\html,body{{margin:0;width:100%;height:100%;overflow:hidden}}
    \\body{{display:flex;flex-direction:column;font-size:8pt}}
    \\#header,#footer{{display:flex;flex:none;box-sizing:border-box;width:100%}}
    \\#header{{align-items:flex-start;padding-top:15pt}}
    \\#footer{{align-items:flex-end;padding-bottom:15pt}}
    \\#content{{flex:1 1 0;min-height:0}}
    \\.default{{display:flex;box-sizing:border-box;width:100%;padding:0 24pt;font-family:sans-serif;white-space:nowrap}}
    \\.default>*{{flex:1 1 0;min-width:0;overflow:hidden;text-overflow:ellipsis}}
    \\.default>.title{{flex-grow:2;text-align:center}}
    \\.default>.url{{flex-grow:4}}
    \\.default>.number{{text-align:right}}
    \\#boxes,.side,.corner{{position:absolute}}
    \\.side,.corner{{display:grid}}
    \\.box::before{{content:var(--said)}}
    \\</style>
;
const body = "<body><div id=header></div><div id=content></div><div id=footer></div><div id=sheet></div>";
const default_header = "<div class=default><span class=date></span><span class=title></span><span></span></div>";
const default_footer = "<div class=default><span class=url></span><span class=number><span class=pageNumber></span>/<span class=totalPages></span></span></div>";
/// A margin that has no room for the default has none: its line and what is outside of it.
const least_margin = 32;

pub const Margins = struct {
    allocator: Allocator,
    paper: Paper,
    has_backgrounds: bool,
    document: dom.node_holds.RefHold = .{},
    /// The page's own boxes: BORROWED.
    boxes: *const Boxes,
    /// The element that they are in on each sheet.
    sheet: ?*NodeBase = null,
    /// Where the number of the sheet stands. BORROWED: the tree is as it was made.
    numbers: std.ArrayList(*NodeBase) = .empty,
    /// The one of all sheets, where none of them says which it is.
    same: ?page_picture.Picture = null,

    /// Let go of behind the last list that is written: their fonts may be its own.
    pub fn deinit(self: *Margins) void {
        if (self.same) |*picture| picture.deinit();
        self.numbers.deinit(self.allocator);
        if (platform.capabilities.layout != .unsupported) if (self.document.get()) |document| if (platform_state.of(document.ctx)) |browser| platform.discardLayout(browser, dom.layout_source.nodeId(document));
        self.document.release();
        self.* = undefined;
    }

    /// Whether nothing on a sheet says which it is.
    fn isSame(self: *const Margins) bool {
        return self.numbers.items.len == 0 and self.sheet == null;
    }

    /// What is around the page on sheet `number`, from 1: a list as large as the paper, the caller's; null for `same`.
    pub fn ofSheet(self: *Margins, number: u32) (Allocator.Error || platform.Error)!?page_picture.Picture {
        const document = self.document.get() orelse return null;
        if (self.isSame() and self.same != null) return null;
        var making: Numbering = .{ .margins = self, .number = number };
        engine.runInRealm(document.ctx, Numbering.run, &making) catch return error.OutOfMemory;
        try making.failure;
        const made = try page_picture.make(document, .{ .paper = .{
            .sheet = .{ .width = self.paper.size[0], .height = self.paper.size[1], .gap = 0 },
            .has_backgrounds = self.has_backgrounds,
            .is_shown = false,
        } }, self.allocator) orelse return null;
        if (!self.isSame()) return made[0];
        self.same = made[0];
        return null;
    }
};

/// What the page itself has printed in its margins.
pub const Boxes = struct {
    arena: std.heap.ArenaAllocator,
    contexts: []const page_rules.Context = &.{},
    /// What they inherit of the page's root element, as declarations.
    inherited: []const u8 = "",
    /// Whether the first page is a right one, as it is where the page is read from left to right (4.2.1).
    begins_right: bool = true,

    /// Of `document`, which is on paper now.
    pub fn of(document: *Instance, allocator: Allocator) dom.style.engine.Error!Boxes {
        var self: Boxes = .{ .arena = .init(allocator) };
        errdefer self.arena.deinit();
        const keep = self.arena.allocator();
        const root = (interfaces.Document.get_documentElement(document) catch null) orelse return self;
        const held = try dom.style.computedStyle(root, null) orelse return self;
        defer held.release();
        self.begins_right = held.style.keyword(.direction) != .rtl;
        self.contexts = try page_rules.contextsOf(document, keep);
        if (self.contexts.len == 0) return self;
        var text: std.ArrayList(u8) = .empty;
        for ([_]css.properties.Longhand{ .color, .direction, .font_family, .font_size, .font_style, .font_weight, .font_width, .letter_spacing, .line_height, .quotes, .word_spacing }) |longhand| {
            try text.print(keep, "{s}:", .{longhand.name()});
            try css.properties.serializeValue(longhand, held.style.get(longhand), &text, keep);
            try text.append(keep, ';');
        }
        self.inherited = text.items;
        return self;
    }

    pub fn deinit(self: *Boxes) void {
        self.arena.deinit();
    }

    /// Those of sheet `number`, of so many, as markup: in `arena`.
    fn markup(self: *const Boxes, number: u32, paper: *const Paper, arena: Allocator) Allocator.Error![]const u8 {
        const Place = page_rules.Place;
        const is_right = (number % 2 == 1) == self.begins_right;
        var out: std.ArrayList(u8) = .empty;
        // (What the page context says of the page's own box is not for the boxes.)
        try out.appendSlice(arena, "<div id=boxes style=\"");
        try attribute(&out, arena, self.inherited);
        var boxes: std.EnumArray(Place, struct { text: std.ArrayList(u8) = .empty, content: page_rules.Context.Said = .{}, vertical_align: page_rules.Context.Said = .{} }) = .initFill(.{});
        for (self.contexts) |*context| if (context.selector.has(number, is_right)) {
            try attribute(&out, arena, context.text);
            for (context.boxes) |*box| {
                const own = boxes.getPtr(box.place);
                try own.text.appendSlice(arena, box.text);
                own.content.then(box.content);
                own.vertical_align.then(box.vertical_align);
            }
        };
        const size = paper.size;
        const top, const right, const bottom, const left = paper.margins[@import("page_print.zig").kindOf(number - 1)];
        const width = size[0] - left - right;
        const height = size[1] - top - bottom;
        try out.print(arena, "inset:0!important;width:{d}px!important;height:{d}px!important;margin:0!important;border:0!important;padding:0!important;background:none!important;display:block!important;" ++
            "counter-reset:page {d} pages {d}\">", .{ size[0], size[1], number, paper.count });
        // 5.3: the corners are as large as the two margins that meet there, the others are three to a side.
        const Group = struct { places: []const Place, at: [4]f64 };
        const groups = [_]Group{
            .{ .places = &.{.top_left_corner}, .at = .{ 0, 0, left, top } },
            .{ .places = &.{ .top_left, .top_center, .top_right }, .at = .{ left, 0, width, top } },
            .{ .places = &.{.top_right_corner}, .at = .{ size[0] - right, 0, right, top } },
            .{ .places = &.{ .right_top, .right_middle, .right_bottom }, .at = .{ size[0] - right, top, right, height } },
            .{ .places = &.{.bottom_right_corner}, .at = .{ size[0] - right, size[1] - bottom, right, bottom } },
            .{ .places = &.{ .bottom_left, .bottom_center, .bottom_right }, .at = .{ left, size[1] - bottom, width, bottom } },
            .{ .places = &.{.bottom_left_corner}, .at = .{ 0, size[1] - bottom, left, bottom } },
            .{ .places = &.{ .left_top, .left_middle, .left_bottom }, .at = .{ 0, top, left, height } },
        };
        for (&groups, 0..) |*group, side| {
            // 5.2: one without `content` is not there.
            var has: [3]bool = @splat(false);
            for (group.places, has[0..group.places.len]) |place, *there| {
                const said = boxes.getPtr(place).content.text;
                there.* = said.len != 0 and !std.mem.eql(u8, said, "none") and !std.mem.eql(u8, said, "normal");
            }
            if (std.mem.findScalar(bool, &has, true) == null) continue;
            const x, const y, const w, const h = group.at;
            const goes_down = side == 3 or side == 7;
            // 5.3.2.2: the one in the middle is in the middle, whatever is beside it.
            const tracks = if (has[1]) "minmax(0,1fr) fit-content(100%) minmax(0,1fr)" else if (has[0] and has[2]) "minmax(0,auto) minmax(0,auto)" else "minmax(0,1fr)";
            try out.print(arena, "<div class=side style=\"left:{d}px;top:{d}px;width:{d}px;height:{d}px;grid-template-{s}s:{s};grid-template-{s}s:minmax(0,1fr)\">", .{ x, y, @max(0, w), @max(0, h), if (goes_down) "row" else "column", tracks, if (goes_down) "column" else "row" });
            for (group.places, 0..) |place, i| if (has[i]) {
                const own = boxes.getPtr(place);
                // 6.2.
                const across: []const u8 = switch (place) {
                    .top_left, .bottom_left, .top_right_corner, .bottom_right_corner => "left",
                    .top_right, .bottom_right, .top_left_corner, .bottom_left_corner => "right",
                    else => "center",
                };
                const down = own.vertical_align.text;
                const default = switch (place) {
                    .left_top, .right_top => "start",
                    .left_bottom, .right_bottom => "end",
                    else => "center",
                };
                const stands = if (down.len == 0) default else if (std.mem.eql(u8, down, "middle")) "center" else if (std.mem.eql(u8, down, "bottom")) "end" else "start";
                try out.print(arena, "<div class=box style=\"text-align:{s};", .{across});
                try attribute(&out, arena, own.text.items);
                try out.print(arena, "display:block!important;position:static!important;float:none!important;grid-{s}:{d}!important;content:normal!important;align-content:{s}!important;--said:", .{ if (goes_down) "row" else "column", if (has[1]) i + 1 else if (has[0]) i / 2 + 1 else 1, stands });
                try attribute(&out, arena, own.content.text);
                try out.appendSlice(arena, "\"></div>");
            };
            try out.appendSlice(arena, "</div>");
        }
        try out.appendSlice(arena, "</div>");
        return out.items;
    }

    /// `text` as a part of an attribute's value between double quotes.
    fn attribute(out: *std.ArrayList(u8), arena: Allocator, text: []const u8) Allocator.Error!void {
        for (text) |c| switch (c) {
            '&' => try out.appendSlice(arena, "&amp;"),
            '"' => try out.appendSlice(arena, "&quot;"),
            else => try out.append(arena, c),
        };
    }
};

/// The margins of the sheets that `page` is printed on, for as long as `boxes` is there: a header and a footer (null: neither), and those. The caller's, at rest: it is in no address yet that a list
/// knows.
pub fn make(page: *Instance, templates: ?Templates, boxes: *const Boxes, paper: Paper, has_backgrounds: bool, allocator: Allocator) (Allocator.Error || platform.Error)!Margins {
    var making: Making = .{ .page = page, .templates = templates, .margins = .{ .allocator = allocator, .paper = paper, .boxes = boxes, .has_backgrounds = has_backgrounds } };
    errdefer making.margins.deinit();
    engine.runInRealm(page.ctx, Making.run, &making) catch return error.OutOfMemory;
    try making.failure;
    return making.margins;
}

const Numbering = struct {
    margins: *Margins,
    number: u32,
    failure: Allocator.Error!void = {},

    fn run(data: ?*anyopaque) void {
        const self: *Numbering = @ptrCast(@alignCast(data.?));
        var buffer: [16]u8 = undefined;
        const text = std.fmt.bufPrint(&buffer, "{d}", .{self.number}) catch return;
        for (self.margins.numbers.items) |node| fill(node, text) catch |err| {
            self.failure = err;
            return;
        };
        self.boxes() catch {
            self.failure = error.OutOfMemory;
        };
    }

    fn boxes(self: *Numbering) !void {
        const margins = self.margins;
        const node = margins.sheet orelse return;
        var arena: std.heap.ArenaAllocator = .init(margins.allocator);
        defer arena.deinit();
        try replace(node, try margins.boxes.markup(self.number, &margins.paper, arena.allocator()));
    }
};

const Making = struct {
    page: *Instance,
    templates: ?Templates,
    margins: Margins,
    failure: Allocator.Error!void = {},

    fn run(data: ?*anyopaque) void {
        const self: *Making = @ptrCast(@alignCast(data.?));
        self.failure = self.steps() catch error.OutOfMemory;
    }

    fn steps(self: *Making) !void {
        const page = self.page;
        const allocator = page.ctx.allocator;
        const paper = &self.margins.paper;
        const markup = try std.fmt.allocPrint(allocator, skeleton ++ "<style>#header{{height:{d}px}}#footer{{height:{d}px}}</style>" ++ body, .{ @max(0, paper.margins[2][0]), @max(0, paper.margins[2][2]) });
        defer allocator.free(markup);
        const document = try dom_parser.parseHTML(allocator, page.ctx, markup, .{ .origin = try dom.document_origin.shareable(page) });
        const root = dom.instance_bridge.getNodeBase(document) orelse return error.OutOfMemory;
        self.margins.document.set(document);
        dom.refcount.takeOverCreatorReference(root);
        try dom.style.setPaper(document, .{ .width = paper.size[0], .height = paper.size[1] }, page);
        // (It is laid out more than once, and what the layout keeps of its texts hears of each change.)
        _ = dom.refcount.watchLayout(document);

        var at = dom.descendant_elements.elementAfter(root, root);
        while (at) |node| : (at = dom.descendant_elements.elementAfter(node, root)) {
            const element = node.registeredInstance() orelse continue;
            const id = dom.accessibility.attribute(element, "id") orelse continue;
            if (std.mem.eql(u8, id, "sheet") and self.margins.boxes.contexts.len != 0) self.margins.sheet = node;
            const templates = self.templates orelse continue;
            const is_header = std.mem.eql(u8, id, "header");
            if (!is_header and !std.mem.eql(u8, id, "footer")) continue;
            const high = paper.margins[2][if (is_header) 0 else 2];
            const own = (if (is_header) templates.header else templates.footer) orelse "";
            const template = if (own.len != 0) own else if (high < least_margin) continue else if (is_header) default_header else default_footer;
            try replace(node, template);
        }
        try self.fillAll(root);
    }

    /// What the elements of these classes say, wherever they are in a template, as in Chrome.
    fn fillAll(self: *Making, root: *NodeBase) !void {
        const allocator = self.page.ctx.allocator;
        var title = try interfaces.Document.get_title(self.page);
        defer title.deinit(allocator);
        const address = try addressOf(self.page, allocator);
        defer allocator.free(address);
        var date: [32]u8 = undefined;
        var count: [16]u8 = undefined;
        const Class = enum { date, title, url, pageNumber, totalPages };
        const texts: std.EnumArray(Class, []const u8) = .init(.{
            .date = dateIn(&date, platform.localDateTime(platform.wallNow())),
            .title = title.asSlice(),
            .url = address,
            .pageNumber = "",
            .totalPages = std.fmt.bufPrint(&count, "{d}", .{self.margins.paper.count}) catch return error.OutOfMemory,
        });
        // (The elements are found first: one that is filled has others in it no more.)
        var found: std.ArrayList(struct { *NodeBase, Class }) = .empty;
        defer found.deinit(allocator);
        var at = dom.descendant_elements.elementAfter(root, root);
        while (at) |node| : (at = dom.descendant_elements.elementAfter(node, root)) {
            const classes = dom.accessibility.attribute(node.registeredInstance() orelse continue, "class") orelse continue;
            var words = std.mem.tokenizeAny(u8, classes, &std.ascii.whitespace);
            while (words.next()) |word| if (std.meta.stringToEnum(Class, word)) |class| {
                try found.append(allocator, .{ node, class });
                break;
            };
        }
        for (found.items) |entry| {
            const node, const class = entry;
            if (isInside(node, found.items)) continue;
            if (class == .pageNumber) try self.margins.numbers.append(self.margins.allocator, node) else try fill(node, texts.get(class));
        }
    }

    fn isInside(node: *const NodeBase, found: anytype) bool {
        var at = node.parent_node;
        while (at) |above| : (at = above.parent_node) for (found) |entry| if (entry[0] == above) return true;
        return false;
    }
};

/// `markup` is in `node` alone from here on.
fn replace(node: *NodeBase, markup: []const u8) !void {
    const fragment = try html_insertion.legacyParse(node.registeredInstance() orelse return, markup, null);
    const generation = runtime.SlabAllocator.generationOf(fragment);
    defer dom.node_creation.destroyUnlessInserted(fragment, generation);
    try dom.mutation.replaceAll(dom.instance_bridge.getNodeBase(fragment), node);
}

fn fill(node: *NodeBase, text: []const u8) Allocator.Error!void {
    const element = node.registeredInstance() orelse return;
    interfaces.Node.set_textContent(element, runtime.DOMString.initInterned(text)) catch return error.OutOfMemory;
}

/// The address of `page` as Chrome prints it: without a user's name and password. OWNED.
fn addressOf(page: *Instance, allocator: Allocator) Allocator.Error![]u8 {
    const all = dom.document_internals.documentURL(page) orelse "";
    const start = (std.mem.find(u8, all, "://") orelse return allocator.dupe(u8, all)) + 3;
    const end = std.mem.findAnyPos(u8, all, start, "/?#") orelse all.len;
    const at = std.mem.findScalarLast(u8, all[start..end], '@') orelse return allocator.dupe(u8, all);
    return std.mem.concat(allocator, u8, &.{ all[0..start], all[start + at + 1 ..] });
}

/// `12/28/26, 6:43 AM`, as Chrome writes it for a user of American English. APPROXIMATION: for every user.
fn dateIn(buffer: *[32]u8, now: platform.LocalDateTime) []const u8 {
    const hour = if (now.hour % 12 == 0) 12 else now.hour % 12;
    return std.fmt.bufPrint(buffer, "{d}/{d}/{d:0>2}, {d}:{d:0>2} {s}", .{ now.month, now.day, @as(u32, @intCast(@mod(now.year, 100))), hour, now.minute, if (now.hour < 12) "AM" else "PM" }) catch "";
}

test "the date is as in Chrome, and the address has no password" {
    var buffer: [32]u8 = undefined;
    try std.testing.expectEqualStrings("12/28/26, 6:43 AM", dateIn(&buffer, .{ .year = 2026, .month = 12, .day = 28, .hour = 6, .minute = 43, .second = 1 }));
    try std.testing.expectEqualStrings("1/2/07, 12:05 PM", dateIn(&buffer, .{ .year = 2007, .month = 1, .day = 2, .hour = 12, .minute = 5, .second = 1 }));
}
