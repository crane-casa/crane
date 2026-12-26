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
    var failed: usize = 0;
    for (cases) |case| {
        var page = try Page.init(case.page, case.in);
        defer page.deinit();
        if (case.quirks) page.tree.quirks = .quirks;
        var answer: std.ArrayList(u8) = .empty;
        defer answer.deinit(testing.allocator);
        if (try page.differs(case.browser, &answer)) {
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

    const Named = struct { name: []const u8, node: u64 };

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

    pub fn bounds(self: *Page, of: u64) !platform.Rect {
        if (self.layout.source == null) self.layout.setSource(self.tree.source());
        const rects = try self.layout.clientRects(TestTree.document, .{ .id = of }, testing.allocator);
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

    /// Whether a box is elsewhere than `browser` says, with what there is in
    /// `out`, written as that is.
    fn differs(self: *Page, browser: []const u8, out: *std.ArrayList(u8)) !bool {
        var any = false;
        for (self.names.items, 0..) |named, i| {
            const r = try self.rect(named.node);
            try out.print(testing.allocator, "{s}{s}={d},{d},{d},{d}", .{ if (i == 0) "" else " | ", named.name, thousandths(r.x), thousandths(r.y), thousandths(r.width), thousandths(r.height) });
        }
        var wanted = std.mem.splitSequence(u8, browser, " | ");
        var i: usize = 0;
        while (wanted.next()) |text| : (i += 1) {
            if (i == self.names.items.len) return true;
            const equals = std.mem.indexOfScalar(u8, text, '=') orelse return true;
            if (!std.mem.eql(u8, text[0..equals], self.names.items[i].name)) return true;
            const r = try self.rect(self.names.items[i].node);
            var numbers = std.mem.splitScalar(u8, text[equals + 1 ..], ',');
            for ([_]f64{ r.x, r.y, r.width, r.height }) |is| {
                const want = try std.fmt.parseFloat(f64, numbers.next() orelse return true);
                if (@abs(is - want) > tolerance) any = true;
            }
        }
        return any or i != self.names.items.len;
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

    const void_elements = [_][]const u8{ "br", "img", "input" };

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
        var attributes = tag[name_end..];
        var declared: []const u8 = "";
        var named: []const u8 = "";
        const created = try tree.element(parent, name, style);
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
            if (std.mem.eql(u8, key, "style")) declared = value else if (std.mem.eql(u8, key, "t")) named = value else try tree.setAttribute(created, key, value);
        }
        // Its box is in that of the nearest one that has any.
        var up = parent;
        while (tree.at(up).style.display.box == .contents) up = tree.at(up).parent;
        const container = tree.at(up).style;
        if (std.mem.eql(u8, name, "svg")) declared = try self.drawing(created, declared);
        try Style.read(self.page.grids.allocator(), &style, declared, &container);
        tree.at(created).style = style;
        if (named.len != 0) try self.page.names.append(testing.allocator, .{ .name = named, .node = created });
        if (of(&void_elements, name)) return;
        try self.children(created);
        const close = self.text[self.at..];
        const after = std.mem.indexOfScalar(u8, close, '>') orelse return error.NoEndTag;
        if (!std.mem.eql(u8, close[2..after], name)) return error.WrongEndTag;
        self.at += after + 1;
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
        style.text_align = around.text_align;
        style.visibility = around.visibility;
        style.white_space_collapse = around.white_space_collapse;
        style.text_wrap_mode = around.text_wrap_mode;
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
        if (std.mem.startsWith(u8, name, "grid-") and try test_grid.declare(grids, out, name, value)) return;
        inline for (.{ "width", "height", "min-width", "min-height", "max-width", "max-height", "flex-basis", "column-gap", "row-gap" }) |known| {
            if (eql(u8, name, known)) {
                @field(out, field(known)) = try length(value);
                return;
            }
        }
        for (sides, 0..) |side, i| {
            if (eql(u8, name, side)) out.inset[i] = try length(value) else if (follows(name, "margin-", side)) out.margin[i] = try length(value) else if (follows(name, "padding-", side)) out.padding[i] = try length(value) else if (follows(name, "border-", side)) out.border[i] = try pixels(firstWord(value)) else continue;
            return;
        }
        // (What a form control of this page has anyway: the text of what it is in.)
        if (eql(u8, name, "font") and eql(u8, value, "inherit")) return;
        if (eql(u8, name, "margin")) return fourLengths(&out.margin, value);
        if (eql(u8, name, "padding")) return fourLengths(&out.padding, value);
        if (eql(u8, name, "inset")) return fourLengths(&out.inset, value);
        if (eql(u8, name, "border")) return @memset(&out.border, try pixels(firstWord(value)));
        if (eql(u8, name, "display")) out.display = try display(value) else if (eql(u8, name, "position")) out.position = try keyword(LayoutStyle.Position, value) else if (eql(u8, name, "float")) out.float = try keyword(LayoutStyle.Float, value) else if (eql(u8, name, "clear")) out.clear = try keyword(LayoutStyle.Clear, value) else if (eql(u8, name, "box-sizing")) out.box_sizing = try keyword(LayoutStyle.BoxSizing, value) else if (eql(u8, name, "overflow")) {
            out.overflow_x = try keyword(LayoutStyle.Overflow, value);
            out.overflow_y = out.overflow_x;
        } else if (eql(u8, name, "overflow-x")) out.overflow_x = try keyword(LayoutStyle.Overflow, value) else if (eql(u8, name, "overflow-y")) out.overflow_y = try keyword(LayoutStyle.Overflow, value) else if (eql(u8, name, "direction")) out.direction = try keyword(LayoutStyle.Direction, value) else if (eql(u8, name, "writing-mode")) out.writing_mode = try keyword(LayoutStyle.WritingMode, value) else if (eql(u8, name, "visibility")) out.visibility = try keyword(platform.LayoutStyle.BoxVisibility, value) else if (eql(u8, name, "text-align")) out.text_align = try keyword(LayoutStyle.TextAlign, value) else if (eql(u8, name, "font-size")) out.font_size = try pixels(value) else if (eql(u8, name, "line-height")) {
            out.line_height = if (std.mem.endsWith(u8, value, "px")) .{ .kind = .length, .value = try pixels(value) } else .{ .kind = .number, .value = try std.fmt.parseFloat(f64, value) };
        } else if (eql(u8, name, "white-space")) {
            if (eql(u8, value, "nowrap")) out.text_wrap_mode = .nowrap else if (eql(u8, value, "pre")) {
                out.white_space_collapse = .preserve;
                out.text_wrap_mode = .nowrap;
            } else return error.UnknownValue;
        } else if (eql(u8, name, "vertical-align")) out.vertical_align = .{ .kind = try keyword(platform.LayoutVerticalAlign.Kind, value) } else if (eql(u8, name, "z-index")) {
            out.z_index_auto = false;
            out.z_index = try std.fmt.parseInt(i32, value, 10);
        } else if (eql(u8, name, "contain")) {
            out.size_containment = if (eql(u8, value, "size")) .size else if (eql(u8, value, "inline-size")) .inline_size else return error.UnknownValue;
            out.contained = true;
        } else if (eql(u8, name, "transform")) {
            // (One that moves nothing: what is positioned in the box is held by it.)
            if (!eql(u8, value, "translate(0,0)")) return error.UnknownValue;
            out.holds = .transformable;
        } else if (eql(u8, name, "contain-intrinsic-width")) out.contain_intrinsic_width = try pixels(value) else if (eql(u8, name, "contain-intrinsic-height")) out.contain_intrinsic_height = try pixels(value) else if (eql(u8, name, "aspect-ratio")) {
            var numbers = std.mem.splitScalar(u8, value, '/');
            out.aspect_ratio_auto = false;
            out.aspect_ratio = try std.fmt.parseFloat(f64, std.mem.trim(u8, numbers.next().?, " "));
            if (numbers.next()) |by| out.aspect_ratio /= try std.fmt.parseFloat(f64, std.mem.trim(u8, by, " "));
        } else return flex(out, name, value);
    }

    fn flex(out: *LayoutStyle, name: []const u8, value: []const u8) !void {
        const eql = std.mem.eql;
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
        if (std.mem.eql(u8, value, "last baseline")) return .{ .position = .last_baseline };
        const safe = std.mem.startsWith(u8, value, "safe ");
        const unsafe = std.mem.startsWith(u8, value, "unsafe ");
        const own = if (safe) value["safe ".len..] else if (unsafe) value["unsafe ".len..] else value;
        return .{ .position = try keyword(LayoutAlign.Position, own), .safe = safe, .unsafe = unsafe };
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
        if (std.mem.endsWith(u8, value, "%")) return LayoutLength.percentage(try std.fmt.parseFloat(f64, value[0 .. value.len - 1]));
        return LayoutLength.fixed(try pixels(value));
    }

    /// How wide a border is: its style and its color are nothing to a layout.
    fn firstWord(value: []const u8) []const u8 {
        return value[0 .. std.mem.indexOfScalar(u8, value, ' ') orelse value.len];
    }

    fn pixels(value: []const u8) !f64 {
        return std.fmt.parseFloat(f64, if (std.mem.endsWith(u8, value, "px")) value[0 .. value.len - 2] else value);
    }
};
