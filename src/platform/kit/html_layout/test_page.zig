//! Pages for html_layout's own tests, written as HTML with `style` attributes:
//! the same text is a page for a browser, whose boxes are then what the layout
//! is held to (`Case.browser`). The part of HTML and CSS that these tests write,
//! read into a TestTree; a property or a value that it does not know fails the
//! test that wrote it.

const std = @import("std");
const platform = @import("platform");
const root = @import("root.zig");
const test_tree = @import("test_tree.zig");
const test_grid = @import("test_grid.zig");

const testing = std.testing;
const Allocator = std.mem.Allocator;
const TestTree = test_tree.TestTree;
const LayoutLength = platform.LayoutLength;
const LayoutStyle = platform.LayoutStyle;
const LayoutAlign = platform.LayoutAlign;

/// A page in the box that every one of them is in, 400 px wide and with text in
/// Ahem at 10 px, and where a browser has the elements that have a name (`t`):
/// "a=x,y,width,height" from that box's corner, one after the other.
pub const Case = struct {
    what: []const u8,
    page: []const u8,
    /// More of the style of the box around it.
    in: []const u8 = "",
    /// The page has no doctype.
    quirks: bool = false,
    /// Chrome's answer, or that of the browser that the case names.
    browser: []const u8,
};

/// Lays out each of `cases` and compares; every one that differs is printed.
pub fn expectBrowser(cases: []const Case) !void {
    return expect(cases, .bounds);
}

/// The same of every client rectangle of each element, of a box that is in several columns:
/// "a=x,y,width,height + x,y,width,height".
pub fn expectPieces(cases: []const Case) !void {
    return expect(cases, .pieces);
}

fn expect(cases: []const Case, of: Page.Of) !void {
    var failed: usize = 0;
    for (cases) |case| {
        var page = try Page.init(case.page, case.in);
        defer page.deinit();
        if (case.quirks) page.tree.quirks = .quirks;
        var answer: std.ArrayList(u8) = .empty;
        defer answer.deinit(testing.allocator);
        if (try page.differs(case.browser, of, &answer)) {
            failed += 1;
            std.debug.print("{s}\n    {s}\n    is   {s}\n    want {s}\n", .{ case.what, case.page, answer.items, case.browser });
        }
    }
    if (failed != 0) {
        std.debug.print("{d} of {d} pages differ\n", .{ failed, cases.len });
        return error.TestUnexpectedResult;
    }
}

/// How far a box may be from the browser's: Chrome counts in 64ths of a px, and
/// several of them add up.
const tolerance = 0.07;

pub const Page = struct {
    tree: TestTree,
    layout: root.Layout,
    /// The box that every page is in.
    host: u64,
    /// The elements with a name, in the document's order.
    names: std.ArrayList(Named) = .empty,
    /// The grids that its styles say, and the places in them.
    grids: std.heap.ArenaAllocator = .init(testing.allocator),

    pub const Named = struct { name: []const u8, node: u64 };

    pub fn init(html: []const u8, around: []const u8) !Page {
        var page: Page = .{ .tree = try TestTree.init(testing.allocator), .layout = .init(testing.allocator), .host = 0 };
        errdefer page.deinit();
        page.tree.viewport = .{ .width = 1280, .height = 720 };
        _, const body = try test_tree.page(&page.tree);
        var own = test_tree.block();
        own.position = .relative;
        own.width = LayoutLength.fixed(400);
        own.line_height = .{ .kind = .number, .value = 1 };
        try Style.read(page.grids.allocator(), &own, around, &page.tree.at(body).style);
        page.host = try page.tree.element(body, "div", own);
        var reader: Reader = .{ .page = &page, .text = html };
        try reader.children(page.host);
        if (reader.at != html.len) return error.UnexpectedEndTag;
        return page;
    }

    pub fn deinit(self: *Page) void {
        self.layout.deinit();
        self.tree.deinit();
        self.names.deinit(testing.allocator);
        self.grids.deinit();
    }

    pub fn node(self: *const Page, name: []const u8) u64 {
        for (self.names.items) |named| if (std.mem.eql(u8, named.name, name)) return named.node;
        std.debug.panic("no element of the page is called {s}", .{name});
    }

    /// The box around the client rectangles of `of`, from the corner of the box
    /// that the page is in.
    pub fn rect(self: *Page, of: u64) !platform.Rect {
        const from = try self.bounds(self.host);
        const own = try self.bounds(of);
        return .{ .x = own.x - from.x, .y = own.y - from.y, .width = own.width, .height = own.height };
    }

    /// Where its client rectangles are, for the caller to free.
    fn rectsOf(self: *Page, of: u64) ![]platform.Rect {
        if (self.layout.source == null) self.layout.setSource(self.tree.source());
        return self.layout.clientRects(TestTree.document, .{ .id = of }, testing.allocator);
    }

    pub fn bounds(self: *Page, of: u64) !platform.Rect {
        const rects = try self.rectsOf(of);
        defer testing.allocator.free(rects);
        if (rects.len == 0) return .{};
        var x0 = rects[0].x;
        var y0 = rects[0].y;
        var x1 = x0 + rects[0].width;
        var y1 = y0 + rects[0].height;
        for (rects[1..]) |r| {
            x0 = @min(x0, r.x);
            y0 = @min(y0, r.y);
            x1 = @max(x1, r.x + r.width);
            y1 = @max(y1, r.y + r.height);
        }
        return .{ .x = x0, .y = y0, .width = x1 - x0, .height = y1 - y0 };
    }

    /// What is compared of an element: the box around its client rectangles, or each of them.
    pub const Of = enum { bounds, pieces };

    /// Where element `node` is, from the corner of the box that the page is in, for the caller
    /// to free.
    fn placesOf(self: *Page, node_of: u64, of: Of) ![]platform.Rect {
        if (of == .bounds) return testing.allocator.dupe(platform.Rect, &.{try self.rect(node_of)});
        const from = try self.bounds(self.host);
        const rects = try self.rectsOf(node_of);
        for (rects) |*r| {
            r.x -= from.x;
            r.y -= from.y;
        }
        return rects;
    }

    /// Whether a box is elsewhere than `browser` says, with what there is in
    /// `out`, written as that is.
    pub fn differs(self: *Page, browser: []const u8, of: Of, out: *std.ArrayList(u8)) !bool {
        var any = false;
        var wanted = std.mem.splitSequence(u8, browser, " | ");
        for (self.names.items, 0..) |named, i| {
            try out.print(testing.allocator, "{s}{s}=", .{ if (i == 0) "" else " | ", named.name });
            const rects = try self.placesOf(named.node, of);
            defer testing.allocator.free(rects);
            const text = wanted.next() orelse "";
            const is_named = std.mem.startsWith(u8, text, named.name) and std.mem.startsWith(u8, text[named.name.len..], "=");
            if (!is_named) any = true;
            var places = std.mem.splitSequence(u8, if (is_named) text[named.name.len + 1 ..] else "", " + ");
            for (rects, 0..) |r, n| {
                try out.print(testing.allocator, "{s}{d},{d},{d},{d}", .{ if (n == 0) "" else " + ", thousandths(r.x), thousandths(r.y), thousandths(r.width), thousandths(r.height) });
                var numbers = std.mem.splitScalar(u8, places.next() orelse "", ',');
                for ([_]f64{ r.x, r.y, r.width, r.height }) |is| {
                    const want = std.fmt.parseFloat(f64, numbers.next() orelse "") catch std.math.nan(f64);
                    if (!(@abs(is - want) <= tolerance)) any = true;
                }
            }
            // (An element without a box has none: "a=".)
            if (places.next()) |rest| if (rest.len != 0) {
                any = true;
            };
        }
        return any or wanted.next() != null;
    }

    fn thousandths(value: f64) f64 {
        return @round(value * 1000) / 1000;
    }
};

/// HTML into the tree: elements with `style` and other attributes, texts, and the
/// end tags that belong to them.
const Reader = struct {
    page: *Page,
    text: []const u8,
    at: usize = 0,

    const void_elements = [_][]const u8{ "br", "img", "input", "col" };

    fn children(self: *Reader, parent: u64) anyerror!void {
        while (self.at < self.text.len) {
            const rest = self.text[self.at..];
            if (std.mem.startsWith(u8, rest, "</")) return;
            if (rest[0] == '<') {
                try self.element(parent);
                continue;
            }
            const end = std.mem.indexOfScalar(u8, rest, '<') orelse rest.len;
            _ = try self.page.tree.text(parent, rest[0..end]);
            self.at += end;
        }
    }

    fn element(self: *Reader, parent: u64) anyerror!void {
        const start = self.at;
        const end = std.mem.indexOfScalarPos(u8, self.text, start, '>') orelse return error.NoEndOfTag;
        const tag = self.text[start + 1 .. end];
        self.at = end + 1;
        const name_end = std.mem.indexOfScalar(u8, tag, ' ') orelse tag.len;
        const name = tag[0..name_end];
        const tree = &self.page.tree;
        const around = tree.at(parent).style;
        var style = inherited(&around);
        style.display = if (of(&.{ "span", "br", "canvas", "img", "input", "b", "svg" }, name)) .{ .outer = .inline_ } else .{ .outer = .block };
        ofTable(&style, name, &around);
        const formula = ofFormula(&style, name);
        var attributes = tag[name_end..];
        var declared: []const u8 = "";
        var named: []const u8 = "";
        var letter: []const u8 = "";
        var line: []const u8 = "";
        const created = try tree.element(parent, name, style);
        if (formula) |kind| tree.at(created).namespace, tree.at(created).math = .{ .mathml, .{ .kind = kind } };
        while (true) {
            attributes = std.mem.trimStart(u8, attributes, " \n");
            if (attributes.len == 0) break;
            const equals = std.mem.indexOfScalar(u8, attributes, '=') orelse return error.NoValue;
            const key = attributes[0..equals];
            const quoted = attributes.len > equals + 1 and attributes[equals + 1] == '"';
            const from = equals + 1 + @intFromBool(quoted);
            const to = std.mem.indexOfScalarPos(u8, attributes, from, if (quoted) '"' else ' ') orelse attributes.len;
            const value = attributes[from..to];
            attributes = attributes[@min(attributes.len, to + 1)..];
            if (std.mem.eql(u8, key, "style")) declared = value else if (std.mem.eql(u8, key, "t")) named = value else if (std.mem.eql(u8, key, "letter")) letter = value else if (std.mem.eql(u8, key, "line")) line = value else try tree.setAttribute(created, key, value);
        }
        // Its box is in that of the nearest one that has any.
        var up = parent;
        while (tree.at(up).style.display.box == .contents) up = tree.at(up).parent;
        const container = tree.at(up).style;
        if (std.mem.eql(u8, name, "svg")) declared = try self.drawing(created, declared);
        if (formula != null) try self.attributesOf(&style, created);
        self.ofListBox(&style, created);
        try Style.read(self.page.grids.allocator(), &style, declared, &container);
        // (`min-block-size: 1.2em`, of the font size that the page says.)
        const least = if (style.writing_mode == .horizontal_tb) &style.min_height else &style.min_width;
        if (std.mem.eql(u8, name, "option") and least.kind == .auto) least.* = LayoutLength.fixed(1.2 * style.font_size);
        // (`letter="..."`: what a rule for the ::first-letter of the element says. Its box is called "letter".)
        if (letter.len != 0) {
            const own = try self.page.grids.allocator().create(LayoutStyle);
            own.* = inherited(&style);
            own.display = .{ .outer = .inline_ };
            try Style.read(self.page.grids.allocator(), own, letter, &style);
            tree.at(created).letter = own;
            style.first_letter = .of_one;
        }
        // (`line="..."`: the same of its ::first-line.)
        if (line.len != 0) {
            const own = try self.page.grids.allocator().create(LayoutStyle);
            own.* = inherited(&style);
            try Style.read(self.page.grids.allocator(), own, line, &style);
            tree.at(created).line = own;
            style.has_first_line = true;
        }
        tree.at(created).style = style;
        // (The layout asks for round corners where a point is in a box: they are no part of a style.)
        if (std.mem.indexOf(u8, declared, "border-radius:")) |at| {
            const value = declared[at + "border-radius:".len ..];
            tree.at(created).corners = .{ .radii = @splat(@splat(try Style.pixels(value[0 .. std.mem.indexOfScalar(u8, value, ';') orelse value.len]))) };
        }
        if (named.len != 0) try self.page.names.append(testing.allocator, .{ .name = named, .node = created });
        if (letter.len != 0) try self.page.names.append(testing.allocator, .{ .name = "letter", .node = created | @TypeOf(tree.*).letter_node });
        if (of(&void_elements, name)) return;
        try self.children(created);
        const close = self.text[self.at..];
        const after = std.mem.indexOfScalar(u8, close, '>') orelse return error.NoEndTag;
        if (!std.mem.eql(u8, close[2..after], name)) return error.WrongEndTag;
        self.at += after + 1;
    }

    /// What the style sheet of the browser says of a list box, which element `node` is where that is answered, and of what is in one (html.css).
    fn ofListBox(self: *Reader, style: *LayoutStyle, node: u64) void {
        const tree = &self.page.tree;
        const name = tree.at(node).name;
        if (std.mem.eql(u8, name, "select")) {
            const rows = std.fmt.parseInt(u32, tree.attributeValue(node, "size") orelse "0", 10) catch 0;
            if (rows == 1 or rows == 0 and tree.attributeValue(node, "multiple") == null) {
                // (A drop-down box: `appearance: auto`.)
                style.appearance_none = false;
                return;
            }
            style.display = .{ .outer = .inline_, .inner = .flow_root };
            style.box_sizing = .border_box;
            style.border = @splat(1);
            style.overflow_x = .hidden;
            style.overflow_y = .scroll;
            style.vertical_align = .{ .kind = .text_bottom };
            style.white_space_collapse = .collapse;
            style.text_wrap_mode = .nowrap;
            return;
        }
        const is_option = std.mem.eql(u8, name, "option");
        if (!is_option and !std.mem.eql(u8, name, "optgroup")) return;
        if (tree.attributeValue(node, "label")) |label| tree.at(node).text = label;
        if (!is_option) return;
        const at_start = LayoutLength.fixed(if (std.mem.eql(u8, tree.at(tree.at(node).parent).name, "optgroup")) 20 else 2);
        const at_end = LayoutLength.fixed(2);
        const is_rtl = style.direction == .rtl;
        // (By the sides that its lines have.)
        style.padding = @import("turn.zig").Turn.of(style.writing_mode).sidesOut(LayoutLength, .{ .{}, if (is_rtl) at_start else at_end, LayoutLength.fixed(1), if (is_rtl) at_end else at_start });
    }

    /// What every browser's own sheet says of the elements of tables.
    fn ofTable(style: *LayoutStyle, name: []const u8, around: *const LayoutStyle) void {
        const Internal = platform.LayoutDisplay.Internal;
        if (std.mem.eql(u8, name, "table")) {
            style.display = .{ .outer = .block, .inner = .table };
            style.box_sizing = .border_box;
            style.border_spacing = @splat(2);
            return;
        }
        const parts = [_]struct { []const u8, Internal }{
            .{ "caption", .table_caption }, .{ "colgroup", .table_column_group }, .{ "col", .table_column }, .{ "thead", .table_header_group },
            .{ "tbody", .table_row_group }, .{ "tfoot", .table_footer_group },    .{ "tr", .table_row },     .{ "td", .table_cell },
            .{ "th", .table_cell },
        };
        const internal = for (parts) |part| {
            if (std.mem.eql(u8, name, part[0])) break part[1];
        } else return;
        style.display = .{ .box = .internal, .internal = internal };
        switch (internal) {
            .table_caption => style.text_align = .center,
            .table_header_group, .table_row_group, .table_footer_group => style.vertical_align = .{ .kind = .middle },
            // (Rows that are right in the table are in a `tbody` that the parser makes.)
            .table_row => style.vertical_align = if (around.display.box == .internal) around.vertical_align else .{ .kind = .middle },
            .table_cell => {
                style.vertical_align = around.vertical_align;
                style.padding = @splat(LayoutLength.fixed(1));
            },
            else => {},
        }
    }

    /// What the layout's source says of the elements of MathML (src/dom/layout_source.zig), and the sheet of MathML Core; null for any other element.
    fn ofFormula(style: *LayoutStyle, name: []const u8) ?platform.LayoutMath.Kind {
        const Kind = platform.LayoutMath.Kind;
        const kinds = [_]struct { []const u8, Kind }{
            .{ "math", .math },      .{ "mrow", .row },              .{ "mphantom", .row },               .{ "mstyle", .row },             .{ "mpadded", .padded }, .{ "mspace", .space },      .{ "mtext", .text },
            .{ "mfrac", .fraction }, .{ "msqrt", .square_root },     .{ "mroot", .root },                 .{ "msub", .sub },               .{ "msup", .super },     .{ "msubsup", .sub_super }, .{ "munder", .under },
            .{ "mover", .over },     .{ "munderover", .under_over }, .{ "mmultiscripts", .multiscripts }, .{ "mprescripts", .prescripts }, .{ "ms", .token },       .{ "mi", .token },          .{ "mn", .token },
            .{ "mo", .operator },    .{ "mtable", .table },          .{ "mtd", .cell },
        };
        const kind = for (kinds) |one| {
            if (std.mem.eql(u8, name, one[0])) break one[1];
        } else return if (std.mem.eql(u8, name, "mtr")) of_row: {
            style.display = .{ .box = .internal, .internal = .table_row };
            break :of_row .row;
        } else null;
        switch (kind) {
            .table => {
                style.display = .{ .outer = .inline_, .inner = .table };
                return kind;
            },
            // (The font of these pages has an `ex` of 0.8 em.)
            .cell => {
                style.display = .{ .box = .internal, .inner = .math, .internal = .table_cell };
                style.text_align = .center;
                style.text_wrap_mode = .nowrap;
                for (&style.padding) |*side| side.* = LayoutLength.fixed(0.4 * style.font_size);
                return kind;
            },
            else => {},
        }
        style.display = .{ .outer = if (kind == .math) .inline_ else .block, .inner = if (kind.isToken()) .math_text else .math };
        style.text_wrap_mode = .nowrap;
        if (kind == .math) style.direction = .ltr;
        return kind;
    }

    /// The attributes that element `node` of MathML has, each in px, and `display` and `dir`.
    fn attributesOf(self: *Reader, style: *LayoutStyle, node: u64) !void {
        const own = self.page.tree.at(node);
        for (own.attributes.items) |attribute| {
            const name, const value = attribute;
            if (std.mem.eql(u8, name, "display")) {
                style.display.outer = if (std.mem.eql(u8, value, "block")) .block else .inline_;
            } else if (std.mem.eql(u8, name, "dir")) {
                style.direction = if (std.mem.eql(u8, value, "rtl")) .rtl else .ltr;
            } else if (std.mem.eql(u8, name, "form")) {
                own.math.form = std.meta.stringToEnum(platform.LayoutMath.Form, value).?;
            } else inline for (.{ "stretchy", "symmetric", "largeop", "movablelimits" }) |known| {
                if (std.mem.eql(u8, name, known)) {
                    @field(own.math, known) = if (std.mem.eql(u8, value, "true")) .yes else .no;
                    break;
                }
            } else if (own.math.kind != .cell) {
                const said = try Style.length(value);
                if (std.mem.eql(u8, name, "width")) style.width = said else inline for (.{ "height", "depth", "lspace", "rspace", "voffset", "minsize", "maxsize" }, .{ "height", "depth", "lspace", "rspace", "voffset", "min_size", "max_size" }) |known, field_name| {
                    if (std.mem.eql(u8, name, known)) @field(own.math, field_name) = said;
                }
            }
        }
        // 3.2.5: an `mspace` is as high as the two together.
        if (own.math.kind == .space) {
            var high: f64 = 0;
            for ([_]LayoutLength{ own.math.height, own.math.depth }) |part| high += if (part.kind == .length) part.px else 0;
            style.height = LayoutLength.fixed(high);
        }
    }

    /// Svg element `node`: its `width` and its `height` are declared before `declared`, and
    /// are the size that its drawing has, whose ratio is of its `viewBox` where one is missing.
    /// (`overflow: hidden` is every browser's own sheet's.)
    fn drawing(self: *Reader, node: u64, declared: []const u8) ![]const u8 {
        const drawn = self.page.tree.at(node);
        drawn.namespace = .svg;
        const natural = &drawn.natural;
        var all = try std.fmt.allocPrint(self.page.grids.allocator(), "overflow:hidden;{s}", .{declared});
        for (drawn.attributes.items) |attribute| {
            const name, const value = attribute;
            if (std.mem.eql(u8, name, "viewBox")) {
                var numbers = std.mem.tokenizeScalar(u8, value, ' ');
                var each: [4]f64 = undefined;
                for (&each) |*number| number.* = try std.fmt.parseFloat(f64, numbers.next() orelse return error.NoValue);
                natural.ratio = each[2] / each[3];
                continue;
            }
            const across = std.mem.eql(u8, name, "width");
            if (!across and !std.mem.eql(u8, name, "height")) continue;
            all = try std.fmt.allocPrint(self.page.grids.allocator(), "{s}:{s}px;{s}", .{ name, value, all });
            if (across) natural.has_width = true else natural.has_height = true;
            (if (across) &natural.width else &natural.height).* = try std.fmt.parseFloat(f64, value);
        }
        if (natural.has_width and natural.has_height) natural.ratio = natural.width / natural.height;
        return all;
    }

    fn of(list: []const []const u8, name: []const u8) bool {
        for (list) |one| if (std.mem.eql(u8, one, name)) return true;
        return false;
    }

    fn inherited(around: *const LayoutStyle) LayoutStyle {
        var style = test_tree.block();
        style.font_size = around.font_size;
        style.line_height = around.line_height;
        style.direction = around.direction;
        style.writing_mode = around.writing_mode;
        style.letters = around.letters;
        style.text_align = around.text_align;
        style.text_indent = around.text_indent;
        style.aligns_blocks = around.aligns_blocks;
        style.visibility = around.visibility;
        style.white_space_collapse = around.white_space_collapse;
        style.text_wrap_mode = around.text_wrap_mode;
        style.text_box_over = around.text_box_over;
        style.text_box_under = around.text_box_under;
        style.orphans = around.orphans;
        style.widows = around.widows;
        return style;
    }
};

/// A `style` attribute into a LayoutStyle.
pub const Style = struct {
    /// `around`: the style of the box that its own is in. A grid goes to `grids`.
    pub fn read(grids: std.mem.Allocator, out: *LayoutStyle, declarations: []const u8, around: *const LayoutStyle) !void {
        var each = std.mem.splitScalar(u8, declarations, ';');
        while (each.next()) |declaration| {
            const text = std.mem.trim(u8, declaration, " \n");
            if (text.len == 0) continue;
            const colon = std.mem.indexOfScalar(u8, text, ':') orelse return error.NoColon;
            declare(grids, out, text[0..colon], std.mem.trim(u8, text[colon + 1 ..], " ")) catch |err| {
                std.debug.print("a page's style says {s}\n", .{text});
                return err;
            };
        }
        // (What `normal` is, which every container of columns says here that has no gap of its own.)
        out.columns_wrap = std.mem.indexOf(u8, declarations, "column-wrap:wrap") != null or !std.math.isNan(out.column_height) and std.mem.indexOf(u8, declarations, "column-wrap:nowrap") == null;
        if (out.columns_wrap and std.mem.indexOf(u8, declarations, "row-gap") == null and !std.mem.startsWith(u8, declarations, "gap:") and std.mem.indexOf(u8, declarations, ";gap:") == null) out.row_gap = LayoutLength.fixed(out.font_size);
        const is_normal = std.mem.indexOf(u8, declarations, "column-gap:normal") != null;
        const says_gap = if (is_normal) 0 else std.mem.count(u8, declarations, "gap") - std.mem.count(u8, declarations, "row-gap");
        if ((out.column_count != 0 or !std.math.isNan(out.column_width) or !std.math.isNan(out.column_height)) and says_gap == 0) out.column_gap = LayoutLength.fixed(out.font_size);
        if (out.grid) |grid| if ((grid.columns.subgrid or grid.rows.subgrid) and std.mem.indexOf(u8, declarations, "gap") == null) {
            out.column_gap = .{};
            out.row_gap = .{};
        };
        // CSS Display 4 2.7, CSS 2 9.7: what the source has done to `display`.
        const in_container = around.display.inner == .flex or around.display.inner == .grid;
        const positioned = out.position == .absolute or out.position == .fixed;
        if (in_container or positioned or out.float != .none) {
            if (positioned and out.display.outer == .inline_ and out.display.box == .normal) out.display.was_inline = true;
            if (out.display.box == .internal) out.display = .{ .outer = .block };
            if (out.display.box == .normal) {
                if (out.display.outer == .inline_ and out.display.inner == .flow_root) out.display.inner = .flow;
                out.display.outer = .block;
            }
        }
        // CSS Overflow 3 3.1: `visible` beside a scrolling axis computes to `auto`.
        if (out.overflow_x == .visible and scrolls(out.overflow_y)) out.overflow_x = .auto;
        if (out.overflow_y == .visible and scrolls(out.overflow_x)) out.overflow_y = .auto;
    }

    fn scrolls(overflow: LayoutStyle.Overflow) bool {
        return overflow == .hidden or overflow == .scroll or overflow == .auto;
    }

    const sides = [_][]const u8{ "top", "right", "bottom", "left" };

    fn declare(grids: std.mem.Allocator, out: *LayoutStyle, name: []const u8, value: []const u8) !void {
        const eql = std.mem.eql;
        if (std.mem.startsWith(u8, name, "anchor-")) {
            var names: std.ArrayList(platform.LayoutAnchors.Name) = .empty;
            const says = try anchorsOf(grids, out);
            var each = std.mem.tokenizeAny(u8, value, ", ");
            while (each.next()) |one| try names.append(grids, if (eql(u8, one, "all")) .{} else nameOf(one));
            if (eql(u8, name, "anchor-name")) {
                says.names = names.items.ptr;
                says.name_count = @intCast(names.items.len);
            } else {
                says.scopes = names.items.ptr;
                says.scope_count = @intCast(names.items.len);
            }
            return;
        }
        if (eql(u8, name, "position-area")) {
            if (eql(u8, value, "none")) return;
            const says = try anchorsOf(grids, out);
            // (With one keyword the other axis has all, or the same; and the one of the block axis or of the horizontal one is the first.)
            var words = std.mem.tokenizeScalar(u8, value, ' ');
            const one = words.next().?;
            const is_known = for ([_][]const u8{ "left", "right", "top", "bottom", "x-", "y-", "block-", "inline-" }) |axis| {
                if (std.mem.indexOf(u8, one, axis) != null) break true;
            } else false;
            const other = words.next() orelse if (is_known) "span-all" else one;
            says.area = .of(one, other);
            if (says.default == .none) says.default = .auto;
            return;
        }
        if (eql(u8, name, "position-try-order")) {
            (try anchorsOf(grids, out)).order = try keyword(platform.LayoutAnchors.Order, value);
            return;
        }
        if (eql(u8, name, "position-try-fallbacks")) {
            const says = try anchorsOf(grids, out);
            var options: std.ArrayList(platform.LayoutAnchors.Option) = .empty;
            var each = std.mem.splitSequence(u8, value, ", ");
            while (each.next()) |one| {
                var option: platform.LayoutAnchors.Option = .{};
                var words = std.mem.tokenizeScalar(u8, one, ' ');
                if (std.mem.startsWith(u8, one, "flip-")) {
                    while (words.next()) |word| {
                        option.tactics[option.tactic_count] = try keyword(platform.LayoutAnchors.Tactic, word);
                        option.tactic_count += 1;
                    }
                } else {
                    const first = words.next().?;
                    option.area = .of(first, words.next() orelse "span-all");
                }
                try options.append(grids, option);
            }
            says.options = options.items.ptr;
            says.option_count = @intCast(options.items.len);
            return;
        }
        if (eql(u8, name, "position-anchor")) {
            const says = try anchorsOf(grids, out);
            if (eql(u8, value, "match-parent")) says.default = .match_parent else {
                says.default = .named;
                says.default_name = nameOf(value);
            }
            return;
        }
        if (std.mem.indexOf(u8, value, "anchor") != null and !std.mem.endsWith(u8, value, "anchor-center")) {
            const slot = for (sides, 0..) |side, i| {
                if (eql(u8, name, side)) break &out.inset[i];
                if (follows(name, "margin-", side)) break &out.margin[i];
            } else inline for (.{ "width", "height", "min-width", "min-height", "max-width", "max-height" }) |known| {
                if (eql(u8, name, known)) break &@field(out, field(known));
            } else return error.UnknownProperty;
            slot.* = try anchored(grids, out, value);
            return;
        }
        if (std.mem.startsWith(u8, name, "grid-") and try test_grid.declare(grids, out, name, value)) return;
        inline for (.{ "width", "height", "min-width", "min-height", "max-width", "max-height", "flex-basis", "column-gap", "row-gap" }) |known| {
            if (eql(u8, name, known)) {
                @field(out, field(known)) = if (eql(u8, value, "normal")) .{} else try length(value);
                return;
            }
        }
        for (sides, 0..) |side, i| {
            if (eql(u8, name, side)) out.inset[i] = try length(value) else if (follows(name, "margin-", side)) out.margin[i] = try length(value) else if (follows(name, "padding-", side)) out.padding[i] = try length(value) else if (follows(name, "border-", side)) out.border[i] = try pixels(firstWord(value)) else continue;
            return;
        }
        // (What a form control of this page has anyway: the text of what it is in.)
        if (eql(u8, name, "font") and eql(u8, value, "inherit") or eql(u8, name, "border-radius")) return;
        if (try columns(out, name, value) or try tables(out, name, value)) return;
        if (eql(u8, name, "margin")) return fourLengths(&out.margin, value);
        if (eql(u8, name, "padding")) return fourLengths(&out.padding, value);
        if (eql(u8, name, "inset")) return fourLengths(&out.inset, value);
        if (eql(u8, name, "writing-mode")) {
            out.writing_mode = try keyword(LayoutStyle.WritingMode, value);
            const is_vertical = out.writing_mode == .vertical_rl or out.writing_mode == .vertical_lr;
            if (!is_vertical) out.letters = .along_lines else if (out.letters == .along_lines) out.letters = .mixed;
            return;
        }
        if (eql(u8, name, "text-orientation")) {
            // (After `writing-mode`: in the other modes it says nothing.)
            const is_vertical = out.writing_mode == .vertical_rl or out.writing_mode == .vertical_lr;
            out.letters = if (!is_vertical or eql(u8, value, "sideways")) .along_lines else try keyword(LayoutStyle.Letters, value);
            return;
        }
        if (eql(u8, name, "text-combine-upright")) {
            out.combines = eql(u8, value, "all");
            return;
        }
        if (eql(u8, name, "overflow-anchor")) {
            out.overflow_anchor_none = eql(u8, value, "none");
            return;
        }
        if (eql(u8, name, "text-indent")) {
            out.text_indent = try length(value);
            return;
        }
        // (`place-items: a b`: the one across the lines first.)
        inline for (.{ "content", "items", "self" }) |what| if (eql(u8, name, "place-" ++ what)) {
            const at = std.mem.indexOfScalar(u8, value, ' ') orelse value.len;
            try declare(grids, out, "align-" ++ what, value[0..at]);
            return declare(grids, out, "justify-" ++ what, if (at == value.len) value else value[at + 1 ..]);
        };
        if (eql(u8, name, "vertical-align") and std.mem.endsWith(u8, value, "px")) {
            out.vertical_align = .{ .kind = .length, .length = try length(value) };
            return;
        }
        if (eql(u8, name, "border")) return @memset(&out.border, try pixels(firstWord(value)));
        if (eql(u8, name, "display")) {
            out.is_webkit_box = eql(u8, value, "-webkit-box");
            out.display = try display(if (out.is_webkit_box) "flex" else value);
        } else if (eql(u8, name, "position")) out.position = try keyword(LayoutStyle.Position, value) else if (eql(u8, name, "float")) out.float = try keyword(LayoutStyle.Float, value) else if (eql(u8, name, "clear")) out.clear = try keyword(LayoutStyle.Clear, value) else if (eql(u8, name, "box-sizing")) out.box_sizing = try keyword(LayoutStyle.BoxSizing, value) else if (eql(u8, name, "overflow")) {
            out.overflow_x = try keyword(LayoutStyle.Overflow, value);
            out.overflow_y = out.overflow_x;
        } else if (eql(u8, name, "overflow-x")) out.overflow_x = try keyword(LayoutStyle.Overflow, value) else if (eql(u8, name, "overflow-y")) out.overflow_y = try keyword(LayoutStyle.Overflow, value) else if (eql(u8, name, "direction")) out.direction = try keyword(LayoutStyle.Direction, value) else if (eql(u8, name, "visibility")) out.visibility = try keyword(platform.LayoutStyle.BoxVisibility, value) else if (eql(u8, name, "text-align")) {
            // (`-webkit-center` and its like, which `align` says, have the blocks in there too.)
            out.aligns_blocks = std.mem.startsWith(u8, value, "-webkit-");
            out.text_align = try keyword(LayoutStyle.TextAlign, if (out.aligns_blocks) value["-webkit-".len..] else value);
        } else if (eql(u8, name, "text-box-trim")) {
            out.text_box_trim_start = eql(u8, value, "trim-start") or eql(u8, value, "trim-both");
            out.text_box_trim_end = eql(u8, value, "trim-end") or eql(u8, value, "trim-both");
        } else if (eql(u8, name, "initial-letter")) {
            var both = std.mem.splitScalar(u8, value, ' ');
            out.initial_size = try std.fmt.parseFloat(f32, both.next().?);
            const sink = both.next() orelse "drop";
            out.initial_sink = if (eql(u8, sink, "drop")) 0 else if (eql(u8, sink, "raise")) 1 else try std.fmt.parseInt(u32, sink, 10);
        } else if (eql(u8, name, "text-box-edge")) {
            // "If only one value is specified, both edges are assigned that same keyword if possible; else text is assumed as the missing value."
            var edges = std.mem.splitScalar(u8, if (eql(u8, value, "auto")) "text" else value, ' ');
            const first = try keyword(platform.TextEdge, edges.next().?);
            const second = if (edges.next()) |edge| try keyword(platform.TextEdge, edge) else first;
            out.text_box_over = if (first == .alphabetic) .text else first;
            out.text_box_under = if (second == .cap or second == .ex) .text else second;
        } else if (eql(u8, name, "text-indent")) out.text_indent = try length(value) else if (eql(u8, name, "font-size")) out.font_size = try pixels(value) else if (eql(u8, name, "line-height")) {
            out.line_height = if (std.mem.endsWith(u8, value, "px")) .{ .kind = .length, .value = try pixels(value) } else .{ .kind = .number, .value = try std.fmt.parseFloat(f64, value) };
        } else if (eql(u8, name, "white-space")) {
            if (eql(u8, value, "nowrap")) out.text_wrap_mode = .nowrap else if (eql(u8, value, "pre")) {
                out.white_space_collapse = .preserve;
                out.text_wrap_mode = .nowrap;
            } else return error.UnknownValue;
        } else if (eql(u8, name, "vertical-align")) out.vertical_align = .{ .kind = try keyword(platform.LayoutVerticalAlign.Kind, value) } else if (eql(u8, name, "z-index")) {
            out.z_index_auto = false;
            out.z_index = try std.fmt.parseInt(i32, value, 10);
        } else if (eql(u8, name, "overflow-clip-margin")) out.overflow_clip_margin = @floatCast(try pixels(value)) else if (eql(u8, name, "contain")) {
            out.contained = true;
            if (eql(u8, value, "paint")) {
                out.paint_containment = true;
                return;
            }
            // (As layout_source.zig `Containment` has it: a table and its parts have none.)
            const has_none = out.display.inner == .table or (out.display.box == .internal and out.display.internal != .table_caption);
            out.size_containment = if (has_none) .none else if (eql(u8, value, "size")) .size else if (eql(u8, value, "inline-size")) .inline_size else return error.UnknownValue;
        } else if (eql(u8, name, "transform")) {
            // (One that moves nothing: what is positioned in the box is held by it.)
            if (!eql(u8, value, "translate(0,0)")) return error.UnknownValue;
            out.holds = .transformable;
        } else if (eql(u8, name, "clip-path")) {
            // (What it cuts off, the test's source says.)
            out.clip_path = !eql(u8, value, "none");
            out.stacks = out.clip_path;
        } else if (eql(u8, name, "contain-intrinsic-width")) out.contain_intrinsic_width = try pixels(value) else if (eql(u8, name, "contain-intrinsic-height")) out.contain_intrinsic_height = try pixels(value) else if (eql(u8, name, "aspect-ratio")) {
            out.aspect_ratio_auto = std.mem.startsWith(u8, value, "auto ");
            var numbers = std.mem.splitScalar(u8, if (out.aspect_ratio_auto) value["auto ".len..] else value, '/');
            out.aspect_ratio = try std.fmt.parseFloat(f64, std.mem.trim(u8, numbers.next().?, " "));
            if (numbers.next()) |by| out.aspect_ratio /= try std.fmt.parseFloat(f64, std.mem.trim(u8, by, " "));
        } else return flex(out, name, value);
    }

    /// CSS Multicol 1 and CSS Fragmentation 3; whether `name` is of these.
    fn columns(out: *LayoutStyle, name: []const u8, value: []const u8) !bool {
        const eql = std.mem.eql;
        if (eql(u8, name, "columns")) {
            var parts = std.mem.splitScalar(u8, value, '/');
            var words = std.mem.tokenizeScalar(u8, parts.first(), ' ');
            if (parts.next()) |high| out.column_height = try pixels(std.mem.trim(u8, high, " "));
            while (words.next()) |word| if (std.mem.endsWith(u8, word, "px")) {
                out.column_width = try pixels(word);
            } else if (!eql(u8, word, "auto")) {
                out.column_count = try std.fmt.parseInt(u32, word, 10);
            };
        } else if (eql(u8, name, "column-count")) {
            out.column_count = if (eql(u8, value, "auto")) 0 else try std.fmt.parseInt(u32, value, 10);
        } else if (eql(u8, name, "column-width")) {
            out.column_width = if (eql(u8, value, "auto")) std.math.nan(f64) else try pixels(value);
        } else if (eql(u8, name, "column-height")) {
            out.column_height = if (eql(u8, value, "auto")) std.math.nan(f64) else try pixels(value);
        } else if (eql(u8, name, "column-wrap")) {
            // (`parse` says what it comes to, for `auto` goes by `column-height`.)
        } else if (eql(u8, name, "column-fill")) {
            out.column_fill_auto = eql(u8, value, "auto");
        } else if (eql(u8, name, "column-span")) {
            out.column_span = eql(u8, value, "all");
        } else if (eql(u8, name, "break-before")) {
            out.break_before = try columnBreak(value);
        } else if (eql(u8, name, "break-after")) {
            out.break_after = try columnBreak(value);
        } else if (eql(u8, name, "break-inside")) {
            const own = try columnBreak(value);
            out.avoids_break = own == .avoid or own == .avoid_column;
            out.avoids_page_break = own == .avoid or own == .avoid_page;
        } else if (eql(u8, name, "box-decoration-break")) {
            out.frames_each_piece = eql(u8, value, "clone");
        } else if (eql(u8, name, "orphans")) {
            out.orphans = try std.fmt.parseInt(u16, value, 10);
        } else if (eql(u8, name, "widows")) {
            out.widows = try std.fmt.parseInt(u16, value, 10);
        } else return false;
        return true;
    }

    /// CSS Tables 3; whether `name` is of it.
    fn tables(out: *LayoutStyle, name: []const u8, value: []const u8) !bool {
        const eql = std.mem.eql;
        if (eql(u8, name, "border-spacing")) {
            var words = std.mem.tokenizeScalar(u8, value, ' ');
            out.border_spacing = @splat(try pixels(words.next().?));
            if (words.next()) |second| out.border_spacing[1] = try pixels(second);
        } else if (eql(u8, name, "border-collapse")) {
            out.border_collapse = eql(u8, value, "collapse");
        } else if (eql(u8, name, "caption-side")) {
            out.caption_bottom = eql(u8, value, "bottom");
        } else if (eql(u8, name, "table-layout")) {
            out.table_layout_fixed = eql(u8, value, "fixed");
        } else return false;
        return true;
    }

    fn columnBreak(value: []const u8) !LayoutStyle.ColumnBreak {
        inline for (@typeInfo(LayoutStyle.ColumnBreak).@"enum".field_names) |name| if (std.mem.eql(u8, value, comptime spelled: {
            var out = name[0..name.len].*;
            std.mem.replaceScalar(u8, &out, '_', '-');
            const own = out;
            break :spelled &own;
        })) return @field(LayoutStyle.ColumnBreak, name);
        return error.UnknownValue;
    }

    fn flex(out: *LayoutStyle, name: []const u8, value: []const u8) !void {
        const eql = std.mem.eql;
        if (eql(u8, name, "flex-line-count")) {
            out.flex_line_count = try std.fmt.parseInt(u16, value, 10);
            return;
        }
        if (eql(u8, name, "flex-direction")) out.flex_direction = try keyword(LayoutStyle.FlexDirection, value) else if (eql(u8, name, "flex-wrap")) out.flex_wrap = try keyword(LayoutStyle.FlexWrap, value) else if (eql(u8, name, "flex-flow")) {
            var words = std.mem.tokenizeScalar(u8, value, ' ');
            while (words.next()) |word| if (keyword(LayoutStyle.FlexDirection, word)) |direction| {
                out.flex_direction = direction;
            } else |_| {
                out.flex_wrap = try keyword(LayoutStyle.FlexWrap, word);
            };
        } else if (eql(u8, name, "flex-grow")) out.flex_grow = try std.fmt.parseFloat(f32, value) else if (eql(u8, name, "flex-shrink")) out.flex_shrink = try std.fmt.parseFloat(f32, value) else if (eql(u8, name, "order")) out.order = try std.fmt.parseInt(i32, value, 10) else if (eql(u8, name, "gap")) {
            var words = std.mem.tokenizeScalar(u8, value, ' ');
            out.row_gap = try length(words.next().?);
            out.column_gap = if (words.next()) |second| try length(second) else out.row_gap;
        } else if (eql(u8, name, "flex")) {
            // CSS Flexbox 1 7.1.
            out.flex_grow = 1;
            out.flex_shrink = 1;
            out.flex_basis = LayoutLength.percentage(0);
            if (eql(u8, value, "none")) {
                out.flex_grow = 0;
                out.flex_shrink = 0;
                out.flex_basis = .{};
                return;
            }
            var numbers: usize = 0;
            var words = std.mem.tokenizeScalar(u8, value, ' ');
            while (words.next()) |word| {
                if (std.fmt.parseFloat(f32, word)) |factor| {
                    if (numbers == 0) out.flex_grow = factor else out.flex_shrink = factor;
                    numbers += 1;
                } else |_| out.flex_basis = try length(word);
            }
        } else inline for (.{ "align-content", "align-items", "align-self", "justify-content", "justify-items", "justify-self" }) |known| {
            if (eql(u8, name, known)) {
                @field(out, field(known)) = try alignment(value);
                return;
            }
        } else return error.UnknownProperty;
    }

    fn alignment(value: []const u8) !LayoutAlign {
        if (std.mem.indexOf(u8, value, "anchor-center") != null) return .{ .position = .center, .by_anchor = true, .safe = std.mem.startsWith(u8, value, "safe "), .unsafe = std.mem.startsWith(u8, value, "unsafe ") };
        if (std.mem.eql(u8, value, "last baseline")) return .{ .position = .last_baseline };
        const safe = std.mem.startsWith(u8, value, "safe ");
        const unsafe = std.mem.startsWith(u8, value, "unsafe ");
        const own = if (safe) value["safe ".len..] else if (unsafe) value["unsafe ".len..] else value;
        // (`flow-start` and `flow-end` are of this layout's only writing mode.)
        const position = if (std.mem.eql(u8, own, "flow-start")) "start" else if (std.mem.eql(u8, own, "flow-end")) "end" else own;
        return .{ .position = try keyword(LayoutAlign.Position, position), .safe = safe, .unsafe = unsafe };
    }

    fn display(value: []const u8) !platform.LayoutDisplay {
        const Entry = struct { []const u8, platform.LayoutDisplay };
        const known = [_]Entry{
            .{ "block", .{ .outer = .block } },
            .{ "inline", .{ .outer = .inline_ } },
            .{ "inline-block", .{ .outer = .inline_, .inner = .flow_root } },
            .{ "flow-root", .{ .outer = .block, .inner = .flow_root } },
            .{ "flex", .{ .outer = .block, .inner = .flex } },
            .{ "inline-flex", .{ .outer = .inline_, .inner = .flex } },
            .{ "grid", .{ .outer = .block, .inner = .grid } },
            .{ "inline-grid", .{ .outer = .inline_, .inner = .grid } },
            .{ "table", .{ .outer = .block, .inner = .table } },
            .{ "inline-table", .{ .outer = .inline_, .inner = .table } },
            .{ "list-item", .{ .outer = .block, .list_item = true } },
            .{ "table-caption", .{ .box = .internal, .internal = .table_caption } },
            .{ "table-column-group", .{ .box = .internal, .internal = .table_column_group } },
            .{ "table-column", .{ .box = .internal, .internal = .table_column } },
            .{ "table-header-group", .{ .box = .internal, .internal = .table_header_group } },
            .{ "table-row-group", .{ .box = .internal, .internal = .table_row_group } },
            .{ "table-footer-group", .{ .box = .internal, .internal = .table_footer_group } },
            .{ "table-row", .{ .box = .internal, .internal = .table_row } },
            .{ "table-cell", .{ .box = .internal, .internal = .table_cell } },
            .{ "none", .{ .box = .none } },
            .{ "contents", .{ .box = .contents } },
        };
        for (known) |entry| if (std.mem.eql(u8, entry[0], value)) return entry[1];
        return error.UnknownValue;
    }

    /// "margin-" and "left" make `name`.
    fn follows(name: []const u8, first: []const u8, second: []const u8) bool {
        return std.mem.startsWith(u8, name, first) and std.mem.eql(u8, name[first.len..], second);
    }

    /// The field of a property.
    fn field(comptime property: []const u8) []const u8 {
        comptime {
            var out: [property.len]u8 = undefined;
            for (property, &out) |c, *o| o.* = if (c == '-') '_' else c;
            const name = out;
            return &name;
        }
    }

    /// The value of an enum that is called so in CSS.
    fn keyword(comptime T: type, value: []const u8) error{UnknownValue}!T {
        inline for (@typeInfo(T).@"enum".field_names) |name| {
            if (name.len == value.len and for (name, value) |a, b| {
                if (a != b and !(a == '_' and b == '-')) break false;
            } else true) return @field(T, name);
        }
        return error.UnknownValue;
    }

    fn fourLengths(out: *[4]LayoutLength, value: []const u8) !void {
        var given: [4]LayoutLength = undefined;
        var count: usize = 0;
        var words = std.mem.tokenizeScalar(u8, value, ' ');
        while (words.next()) |word| : (count += 1) given[count] = try length(word);
        const from: [4]usize = switch (count) {
            1 => .{ 0, 0, 0, 0 },
            2 => .{ 0, 1, 0, 1 },
            3 => .{ 0, 1, 2, 1 },
            4 => .{ 0, 1, 2, 3 },
            else => return error.UnknownValue,
        };
        for (out, from) |*side, i| side.* = given[i];
    }

    pub fn length(value: []const u8) !LayoutLength {
        const Entry = struct { []const u8, LayoutLength.Kind };
        const known = [_]Entry{
            .{ "auto", .auto },               .{ "none", .none },               .{ "min-content", .min_content },
            .{ "max-content", .max_content }, .{ "fit-content", .fit_content }, .{ "stretch", .stretch },
            .{ "content", .content },
        };
        for (known) |entry| if (std.mem.eql(u8, entry[0], value)) return .{ .kind = entry[1] };
        if (std.mem.startsWith(u8, value, "calc(")) return calculation(value["calc(".len .. value.len - 1]);
        if (std.mem.startsWith(u8, value, "fit-content(")) {
            var said = try length(value["fit-content(".len .. value.len - 1]);
            said.kind = .fit_content;
            said.says_room = true;
            return said;
        }
        if (std.mem.endsWith(u8, value, "%")) return LayoutLength.percentage(try std.fmt.parseFloat(f64, value[0 .. value.len - 1]));
        return LayoutLength.fixed(try pixels(value));
    }

    fn anchorsOf(grids: std.mem.Allocator, out: *LayoutStyle) !*platform.LayoutAnchors {
        if (out.anchors) |own| return @constCast(own);
        const own = try grids.create(platform.LayoutAnchors);
        own.* = .{};
        out.anchors = own;
        return own;
    }

    fn nameOf(name: []const u8) platform.LayoutAnchors.Name {
        return .{ .name = std.hash.Wyhash.hash(1, name) };
    }

    /// A length with `anchor()` or `anchor-size()` in it: one of those, or `max()`, `min()` or a sum of two (`calc(a + b)`).
    fn anchored(grids: std.mem.Allocator, out: *LayoutStyle, value: []const u8) !LayoutLength {
        var steps: std.ArrayList(platform.LayoutStep) = .empty;
        if (out.steps) |own| try steps.appendSlice(grids, own[0..out.step_count]);
        var list: @import("calculation").List = .begin(&steps, grids);
        try term(grids, out, &list, value);
        out.steps = steps.items.ptr;
        out.step_count = @intCast(steps.items.len);
        return .{ .kind = .length, .has_percent = true, .first_step = @intCast(list.start), .step_count = @intCast(list.made().len) };
    }

    fn term(grids: std.mem.Allocator, out: *LayoutStyle, list: *@import("calculation").List, value: []const u8) !void {
        const eql = std.mem.eql;
        const open = std.mem.indexOfScalar(u8, value, '(') orelse {
            const known = try length(value);
            return list.value(known.px, known.percent);
        };
        const what = value[0..open];
        const inside = value[open + 1 .. value.len - 1];
        if (!std.mem.startsWith(u8, what, "anchor")) {
            const cut = splitAt(inside, if (eql(u8, what, "calc")) '+' else ',') orelse return error.UnknownValue;
            try term(grids, out, list, std.mem.trim(u8, inside[0..cut], " "));
            try term(grids, out, list, std.mem.trim(u8, inside[cut + 1 ..], " "));
            return if (eql(u8, what, "calc")) list.add() else list.compare(if (eql(u8, what, "min")) .min else .max);
        }
        const cut = splitAt(inside, ',');
        var question: platform.LayoutAnchors.Question = .{ .what = if (eql(u8, what, "anchor-size")) .size else .part };
        var words = std.mem.tokenizeScalar(u8, inside[0 .. cut orelse inside.len], ' ');
        while (words.next()) |word| {
            if (std.mem.startsWith(u8, word, "--")) question.name = nameOf(word) else if (eql(u8, word, "start")) question.part = 0 else if (eql(u8, word, "end")) question.part = 1 else if (eql(u8, word, "center")) question.part = 0.5 else if (std.mem.endsWith(u8, word, "%")) question.part = try std.fmt.parseFloat(f64, word[0 .. word.len - 1]) / 100 else question.what = try keyword(platform.LayoutAnchors.Question.What, word);
        }
        if (cut) |at| try term(grids, out, list, std.mem.trim(u8, inside[at + 1 ..], " "));
        const says = try anchorsOf(grids, out);
        const all = try grids.alloc(platform.LayoutAnchors.Question, says.question_count + 1);
        @memcpy(all[0..says.question_count], says.questionsOf());
        all[says.question_count] = question;
        says.questions = all.ptr;
        says.question_count += 1;
        try list.ask(says.question_count - 1, cut != null);
    }

    /// Where the first `mark` is that is in no brackets.
    fn splitAt(value: []const u8, mark: u8) ?usize {
        var depth: usize = 0;
        for (value, 0..) |c, i| switch (c) {
            '(' => depth += 1,
            ')' => depth -= 1,
            else => if (c == mark and depth == 0) return i,
        };
        return null;
    }

    /// `<percentage> + <length>`, or `-`, which every calculation is without a function in it.
    fn calculation(value: []const u8) !LayoutLength {
        var words = std.mem.tokenizeScalar(u8, value, ' ');
        const percent = words.next() orelse return error.UnknownValue;
        const sign = words.next() orelse return error.UnknownValue;
        const by = try pixels(words.next() orelse return error.UnknownValue);
        if (!std.mem.endsWith(u8, percent, "%") or words.next() != null) return error.UnknownValue;
        var out = LayoutLength.percentage(try std.fmt.parseFloat(f64, percent[0 .. percent.len - 1]));
        out.px = if (std.mem.eql(u8, sign, "-")) -by else by;
        return out;
    }

    /// How wide a border is: its style and its color are nothing to a layout.
    fn firstWord(value: []const u8) []const u8 {
        return value[0 .. std.mem.indexOfScalar(u8, value, ' ') orelse value.len];
    }

    fn pixels(value: []const u8) !f64 {
        return std.fmt.parseFloat(f64, if (std.mem.endsWith(u8, value, "px")) value[0 .. value.len - 2] else value);
    }
};
