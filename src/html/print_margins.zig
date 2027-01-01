//! The header and the footer of Page.printToPDF (GitHub #717), around the page on each sheet. (What the page itself has there is page_contexts.zig.)
//!
//! They are laid out on a sheet as large as the paper, by a document of its own that no window shows: nothing in it runs, and it loads nothing but the pictures that it brings in `data:`
//! addresses.
//!
//! They are HTML that a client writes. Chrome 160 has a page of its own for them too, which can reach no network. Firefox and Safari print headers of a few words that they make
//! themselves and take no templates. The elements around the templates have the names, the places and the ways of Chrome's (its print_header_footer template, read for these): `#header` is as high as the margin above, `#footer` as
//! that below, both go from one edge of the paper to the other and are flex containers, and their text ends 15 points from the edge. Clients count on it: many write
//! `#header, #footer { padding: 0 !important }`.

const std = @import("std");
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

/// The two, as somebody asks for them. Null or "": the one that there is where nobody writes any, with date and title, and with address and number.
pub const Templates = struct {
    header: ?[]const u8 = null,
    footer: ?[]const u8 = null,
};

/// The paper, in px: how large it is, what is free above the page on it and below, and how many sheets of it there are.
pub const Paper = struct {
    size: [2]f64,
    above: f64,
    below: f64,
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
    \\</style>
;
const body = "<body><div id=header></div><div id=content></div><div id=footer></div>";
const default_header = "<div class=default><span class=date></span><span class=title></span><span></span></div>";
const default_footer = "<div class=default><span class=url></span><span class=number><span class=pageNumber></span>/<span class=totalPages></span></span></div>";
/// A margin that has no room for the default has none: its line and what is outside of it.
const least_margin = 32;

pub const Margins = struct {
    allocator: Allocator,
    paper: Paper,
    has_backgrounds: bool,
    document: dom.node_holds.RefHold = .{},
    /// Where the number of the sheet stands. BORROWED: the tree is as it was made.
    numbers: std.ArrayList(*NodeBase) = .empty,
    /// The one of all sheets, where none of them says which it is.
    same: ?page_picture.Picture = null,
    /// That of the page which they are around.
    budget: *platform.display_list.Budget,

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
        return self.numbers.items.len == 0;
    }

    /// What is around the page on sheet `number`, from 1: a list as large as the paper, the caller's; null for `same`.
    pub fn ofSheet(self: *Margins, number: u32) (Allocator.Error || platform.Error || error{ TooLarge, BadList })!?page_picture.Picture {
        const document = self.document.get() orelse return null;
        if (self.isSame() and self.same != null) return null;
        var making: Numbering = .{ .margins = self, .number = number };
        engine.runInRealm(document.ctx, Numbering.run, &making) catch return error.OutOfMemory;
        try making.failure;
        const made = try page_picture.make(document, .{ .paper = .{
            .sheet = .{ .width = self.paper.size[0], .height = self.paper.size[1], .window = .{ .width = self.paper.size[0], .height = self.paper.size[1] }, .step = self.paper.size[1] },
            .has_backgrounds = self.has_backgrounds,
            .budget = self.budget,
            .is_shown = false,
        } }, self.allocator) orelse return null;
        if (!self.isSame()) return made[0];
        self.same = made[0];
        return null;
    }
};

/// Those of the sheets that `page` is printed on. The caller's, at rest: it is in no address yet that a list knows.
pub fn make(page: *Instance, templates: Templates, paper: Paper, has_backgrounds: bool, budget: *platform.display_list.Budget, allocator: Allocator) (Allocator.Error || platform.Error)!Margins {
    var making: Making = .{ .page = page, .templates = templates, .margins = .{ .allocator = allocator, .paper = paper, .has_backgrounds = has_backgrounds, .budget = budget } };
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
    }
};

const Making = struct {
    page: *Instance,
    templates: Templates,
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
        const markup = try std.fmt.allocPrint(allocator, skeleton ++ "<style>#header{{height:{d}px}}#footer{{height:{d}px}}</style>" ++ body, .{ @max(0, paper.above), @max(0, paper.below) });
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
            const is_header = std.mem.eql(u8, id, "header");
            if (!is_header and !std.mem.eql(u8, id, "footer")) continue;
            const high = if (is_header) paper.above else paper.below;
            const own = (if (is_header) self.templates.header else self.templates.footer) orelse "";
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
pub fn replace(node: *NodeBase, markup: []const u8) !void {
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
