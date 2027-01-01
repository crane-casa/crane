//! HTML's attribute presentational hints that are algorithms rather than CSS
//! rules (HTML 15 "Rendering", specs/whatwg/html.md; GitHub #522, #238,
//! #1374, #1375): attributes that "map to the pixel length property", "map to
//! the dimension property" (or "ignoring zero") and "map to the aspect-ratio
//! property" (or "using dimension rules"), those whose value is a color by
//! "the rules for parsing a legacy color value", and a table's border, whose
//! rules hold "only if border is not equivalent to zero", which no selector
//! can say. They enter the cascade as one
//! declaration block at the presentational hint origin, cached on the
//! element's style state the way font_hints.zig caches the font element's.
//!
//! - 15.3.2 The page: the body's margins (`bodyMargins`), above and below from
//!   its marginheight, its topmargin or the marginheight of the frame that it is
//!   in, and at the sides from marginwidth, leftmargin or the frame's
//!   marginwidth (`takeFrameOf`), as a pixel length. The 8px default is
//!   html.css's `body { margin: 8px }`, as Chrome's, Firefox's and Safari's UA
//!   sheets put it (Blink's html.css and
//!   HTMLBodyElement::CollectStyleForPresentationAttribute; read for the
//!   rule). Its bgcolor and text as background-color and color. Its link, vlink
//!   and alink are no style of its own but the document's LinkText, VisitedText
//!   and ActiveText (`linkColors`).
//! - 15.3.8 Tables: table cellspacing (border-spacing), cellpadding (the
//!   padding of its td and th cells: #238), height, width (ignoring zero) and
//!   border (its border widths; 1px when present but unparsable; not zero, an
//!   outset border, and one of an inset pixel for its cells: #1375); col width;
//!   thead, tbody, tfoot and tr height; td and th width and height (ignoring
//!   zero); the bgcolor of all of them but col, and a table's bordercolor, for
//!   its cells too.
//! - 15.3.11 The hr element: size (one: a zero bottom border; more: a height
//!   two less; beside color or noshade: borders half as wide), width and color.
//! - 15.5.13 The marquee element: bgcolor.
//! - 15.4.3 Embedded content: hspace and vspace (img, embed, object, input
//!   type=image, marquee) as margins; iframe frameborder (zero or an error:
//!   no borders); img, object and input type=image border (solid borders of
//!   that width); width and height of img, embed, iframe, object, video,
//!   input type=image and marquee; the aspect ratio from width and height of
//!   img, video and input type=image (dimension rules) and canvas (integers).
//!   An img's width and height are those of its "dimension attribute source":
//!   the source of its picture that names its image, where that has one of the
//!   two, and else the img itself (`takeSourceOf`).

const std = @import("std");
const invariant = @import("invariant");
const css = @import("css");
const ElementStyle = @import("element_style.zig").ElementStyle;
const Hint = @import("element_style.zig").Hint;
const runtime = @import("runtime");
const instance_bridge = @import("../instance_bridge.zig");
const NodeBase = @import("../node_base.zig").NodeBase;
const element_data = @import("../element_data.zig");
const interfaces = @import("interfaces");
const navigable_container = @import("../navigable_container.zig");
const image_sources = @import("../image_sources.zig");
const font_hints = @import("font_hints.zig");
const reflection = @import("../reflection.zig");

const Allocator = std.mem.Allocator;
const DeclarationBlock = css.declarations.DeclarationBlock;

/// The attributes a hint reads, by name; index into `Attributes.values`.
pub const Name = enum(u8) {
    width,
    height,
    hspace,
    vspace,
    border,
    size,
    cellspacing,
    marginheight,
    marginwidth,
    topmargin,
    leftmargin,
    frameborder,
    type,
    bgcolor,
    text,
    color,
    bordercolor,
    rules,
    frame,
    noshade,
    /// Not the element's own: a td's or th's table's cellpadding, border,
    /// rules and bordercolor (`takeTableOf`), and a body's frame's marginheight
    /// and marginwidth (`takeFrameOf`).
    table_cellpadding,
    table_border,
    table_rules,
    table_bordercolor,
    frame_marginheight,
    frame_marginwidth,

    /// Whether it is the name of an attribute of the element itself.
    fn isOwn(self: Name) bool {
        return switch (self) {
            .table_cellpadding, .table_border, .table_rules, .table_bordercolor, .frame_marginheight, .frame_marginwidth => false,
            else => true,
        };
    }
};

const name_count = @typeInfo(Name).@"enum".field_names.len;

/// The HTML elements that take a hint here.
pub fn eligible(local: []const u8) bool {
    const tags = [_][]const u8{ "body", "table", "col", "colgroup", "thead", "tbody", "tfoot", "tr", "td", "th", "hr", "img", "embed", "object", "iframe", "video", "canvas", "input", "marquee" };
    for (tags) |tag| if (std.mem.eql(u8, tag, local)) return true;
    return false;
}

/// An element's hint attribute values, as the style engine's attribute scan
/// finds them (borrowed for the resolve).
pub const Attributes = struct {
    values: [name_count]?[]const u8 = @splat(null),

    /// Note the no-namespace attribute `name` = `value` if a hint reads it.
    pub fn take(self: *Attributes, name: []const u8, value: []const u8) void {
        inline for (@typeInfo(Name).@"enum".field_names, 0..) |field, i| {
            if (comptime !@field(Name, field).isOwn()) continue;
            if (std.mem.eql(u8, name, field)) {
                self.values[i] = value;
                return;
            }
        }
    }

    pub fn get(self: Attributes, name: Name) ?[]const u8 {
        return self.values[@backingInt(name)];
    }

    pub fn set(self: *Attributes, name: Name, value: ?[]const u8) void {
        self.values[@backingInt(name)] = value;
    }

    /// What the table cell `cell` has from its table: its row's parent when
    /// that is a table, else the row group's parent (HTML 4.9's table model: a
    /// cell's row is a tr child of the table or of a thead, tbody or tfoot
    /// child of it).
    pub fn takeTableOf(self: *Attributes, cell: *NodeBase) void {
        const row = cell.parent_node orelse return;
        if (!isHtmlNamed(row, "tr")) return;
        var table = row.parent_node orelse return;
        if (isHtmlNamed(table, "thead") or isHtmlNamed(table, "tbody") or isHtmlNamed(table, "tfoot")) table = table.parent_node orelse return;
        if (!isHtmlNamed(table, "table")) return;
        const data = element_data.of(table.registeredInstance() orelse return) orelse return;
        self.set(.table_cellpadding, data.findValue(null, "cellpadding"));
        self.set(.table_bordercolor, data.findValue(null, "bordercolor"));
        const border = data.findValue(null, "border") orelse return;
        self.set(.table_border, border);
        self.set(.table_rules, data.findValue(null, "rules"));
    }

    /// What the image `node`, `image`, has from the source of its picture that is its *dimension attribute source* (HTML 4.8.4.3.9
    /// "update the source set", step 5.12): the width and the height of that alone, none of the image's own. (Chrome 160, Firefox 162
    /// and Safari 27.3 keep what the image's own attribute maps to where the source's is there and maps to nothing, as a percentage
    /// does to the aspect ratio. Its image is another one, with another shape: by the text the source's stand in their place.)
    pub fn takeSourceOf(self: *Attributes, image: *runtime.Instance, node: *NodeBase) void {
        if (!isHtmlNamed(node.parent_node orelse return, "picture")) return;
        const data = element_data.of(image_sources.dimensionSource(image) orelse return) orelse return;
        self.set(.width, data.findValue(null, "width"));
        self.set(.height, data.findValue(null, "height"));
    }

    /// What each body element of `document` has from its "container frame element" (15.3.2): the iframe or the frame that the document is in, whose
    /// page may be of another origin. "The above requirements imply that a page can change the margins of another page (including one from another
    /// origin)", as in Chrome 160 and Safari 27.3; in Firefox 162 where the two are in one process.
    pub fn takeFrameOf(self: *Attributes, document: *runtime.Instance) void {
        const window = (interfaces.Document.get_defaultView(document) catch null) orelse return;
        const data = element_data.of(navigable_container.of(window) orelse return) orelse return;
        if (!data.name.is(.html, "iframe") and !data.name.is(.html, "frame")) return;
        self.set(.frame_marginheight, data.findValue(null, "marginheight"));
        self.set(.frame_marginwidth, data.findValue(null, "marginwidth"));
    }

    /// The first of `names` that is there and a pixel length ("the rules for parsing non-negative integers").
    fn pixels(self: Attributes, names: []const Name) ?i64 {
        for (names) |name| if (self.get(name)) |input| if (reflection.parseNonNegativeInteger(input)) |value| return value;
        return null;
    }

    pub fn any(self: Attributes) bool {
        for (self.values) |v| if (v != null) return true;
        return false;
    }
};

/// One element's hint: the inputs it was built from (owned copies) and the
/// declarations. No DOM or realm back link.
pub const DimensionHint = struct {
    /// The slot's header (element_style.Hint).
    header: Hint = .{ .kind = .dimension },
    allocator: Allocator,
    local: []u8,
    /// The attributes that were there, one behind the other in the order of
    /// `Name`: its number, the length of the value in four bytes, the value.
    /// (An element has one or two of the names, and a place for each of them
    /// here would be most of what the hint takes.)
    inputs: []u8,
    block: DeclarationBlock,

    const input_head = 1 + @sizeOf(u32);

    pub fn destroy(self: *DimensionHint) void {
        self.block.deinit();
        self.allocator.free(self.inputs);
        self.allocator.free(self.local);
        self.allocator.destroy(self);
    }

    fn copyInputs(allocator: Allocator, attributes: Attributes) Allocator.Error![]u8 {
        var length: usize = 0;
        for (attributes.values) |value| length += if (value) |v| input_head + v.len else 0;
        const inputs = try allocator.alloc(u8, length);
        var at: usize = 0;
        for (attributes.values, 0..) |value, i| {
            const v = value orelse continue;
            inputs[at] = @intCast(i);
            std.mem.writeInt(u32, inputs[at + 1 ..][0..4], @intCast(v.len), .little);
            @memcpy(inputs[at + input_head ..][0..v.len], v);
            at += input_head + v.len;
        }
        return inputs;
    }

    fn matches(self: *const DimensionHint, local: []const u8, attributes: Attributes) bool {
        if (!std.mem.eql(u8, self.local, local)) return false;
        var rest: []const u8 = self.inputs;
        for (attributes.values, 0..) |value, i| {
            const v = value orelse continue;
            if (rest.len < input_head + v.len or rest[0] != i or std.mem.readInt(u32, rest[1..5], .little) != v.len) return false;
            if (!std.mem.eql(u8, rest[input_head..][0..v.len], v)) return false;
            rest = rest[input_head + v.len ..];
        }
        return rest.len == 0;
    }
};

/// The presentational hint block of HTML element `local` with `attributes`,
/// cached on `state` and rebuilt only when an input changes; null when no
/// attribute gives a hint (the cache is dropped then).
pub fn dimensionHint(state: *ElementStyle, local: []const u8, attributes: Attributes) Allocator.Error!?*const DeclarationBlock {
    if (!attributes.any()) {
        state.dropDimensionHint();
        return null;
    }
    if (state.dimensionHint()) |old| {
        if (old.matches(local, attributes)) return &old.block;
    }
    const allocator = state.allocator;
    const hint = try allocator.create(DimensionHint);
    errdefer allocator.destroy(hint);
    hint.* = .{ .allocator = allocator, .local = &.{}, .inputs = &.{}, .block = DeclarationBlock.init(allocator) };
    errdefer {
        hint.block.deinit();
        allocator.free(hint.inputs);
        allocator.free(hint.local);
    }
    hint.local = try allocator.dupe(u8, local);
    hint.inputs = try DimensionHint.copyInputs(allocator, attributes);
    var builder: Builder = .{ .allocator = allocator, .block = &hint.block };
    try build(&builder, local, attributes);
    if (hint.block.entries.items.len == 0) {
        // Attributes present, none giving a hint (a value that does not
        // parse): nothing to cascade.
        hint.destroy();
        state.dropDimensionHint();
        return null;
    }
    state.setHint(&hint.header);
    return &hint.block;
}

/// `marginheight` or `marginwidth` of the frame that `document` is in is another one: the margins of each body element in it are (`takeFrameOf`), and
/// nothing in the document says so.
pub fn frameMarginsChanged(document: *runtime.Instance) void {
    const node = instance_bridge.getNodeBase(document) orelse return;
    // (No style was made in it yet.)
    if (!node.documentBits().styles_read) return;
    var walk: @import("../tree_helpers.zig").ShadowIncludingWalk = .init(node);
    while (walk.next()) |at| {
        if (at.node_type != NodeBase.ELEMENT_NODE or !element_data.ofElement(at).name.is(.html, "body")) continue;
        @import("engine.zig").hintsChanged(at.registeredInstance() orelse continue);
    }
}

const Builder = struct {
    allocator: Allocator,
    block: *DeclarationBlock,

    fn set(self: *Builder, property: []const u8, text: []const u8) Allocator.Error!void {
        _ = try self.block.setProperty(.{ .allocator = self.allocator }, property, text, "");
    }

    fn px(self: *Builder, property: []const u8, value: f64) Allocator.Error!void {
        var buffer: [48]u8 = undefined;
        const text = std.fmt.bufPrint(&buffer, "{d}px", .{value}) catch return;
        try self.set(property, text);
    }

    /// "Parsed using the rules for parsing a legacy color value", and no hint
    /// where that fails.
    fn legacyColor(self: *Builder, input: ?[]const u8, properties: []const []const u8) Allocator.Error!void {
        const color = font_hints.parseLegacyColor(input orelse return, font_hints.cssNamedColor) orelse return;
        var buffer: [32]u8 = undefined;
        const text = std.fmt.bufPrint(&buffer, "rgb({d}, {d}, {d})", .{ color.r, color.g, color.b }) catch |err| invariant.unexpected(err, @src());
        for (properties) |property| try self.set(property, text);
    }

    fn dimension(self: *Builder, property: []const u8, value: Dimension) Allocator.Error!void {
        var buffer: [48]u8 = undefined;
        const text = std.fmt.bufPrint(&buffer, "{d}{s}", .{ value.value, if (value.percentage) "%" else "px" }) catch return;
        try self.set(property, text);
    }

    /// "maps to the pixel length property": the rules for parsing
    /// non-negative integers, as a pixel length.
    fn pixelLength(self: *Builder, input: ?[]const u8, properties: []const []const u8) Allocator.Error!void {
        const value = reflection.parseNonNegativeInteger(input orelse return) orelse return;
        for (properties) |property| try self.px(property, @floatFromInt(value));
    }

    /// "maps to the dimension property": the rules for parsing dimension
    /// values, a pixel length or a percentage.
    fn dimensionProperty(self: *Builder, input: ?[]const u8, properties: []const []const u8) Allocator.Error!void {
        const value = parseDimension(input orelse return) orelse return;
        for (properties) |property| try self.dimension(property, value);
    }

    /// "maps to the dimension property (ignoring zero)".
    fn nonzeroDimensionProperty(self: *Builder, input: ?[]const u8, properties: []const []const u8) Allocator.Error!void {
        const value = parseNonzeroDimension(input orelse return) orelse return;
        for (properties) |property| try self.dimension(property, value);
    }

    /// "map to the aspect-ratio property (using dimension rules)": both
    /// parse, neither as a percentage - `auto w / h`.
    fn aspectRatioDimensions(self: *Builder, w_input: ?[]const u8, h_input: ?[]const u8) Allocator.Error!void {
        const w = parseDimension(w_input orelse return) orelse return;
        const h = parseDimension(h_input orelse return) orelse return;
        if (w.percentage or h.percentage) return;
        try self.aspectRatio(w.value, h.value);
    }

    /// "map to the aspect-ratio property": the rules for parsing
    /// non-negative integers for both.
    fn aspectRatioIntegers(self: *Builder, w_input: ?[]const u8, h_input: ?[]const u8) Allocator.Error!void {
        const w = reflection.parseNonNegativeInteger(w_input orelse return) orelse return;
        const h = reflection.parseNonNegativeInteger(h_input orelse return) orelse return;
        try self.aspectRatio(@floatFromInt(w), @floatFromInt(h));
    }

    fn aspectRatio(self: *Builder, w: f64, h: f64) Allocator.Error!void {
        var buffer: [80]u8 = undefined;
        const text = std.fmt.bufPrint(&buffer, "auto {d} / {d}", .{ w, h }) catch return;
        try self.set("aspect-ratio", text);
    }
};

/// 15.3.2: the colors that the body of `document` names for its links, by the
/// rules for parsing a legacy color value.
///
/// Which body, where there are several, or one that is not in the document, the
/// specification leaves open (whatwg/html#13306). It is to be the body element
/// alone, as is proposed there and an editor agrees with: so what a page has
/// comes from its tree, and not from the order in which it was written. (Gecko
/// has the colors of the body that it mapped last, and takes none back.)
pub fn linkColors(document: *runtime.Instance) css.color.LinkColors {
    const data = element_data.of(bodyOf(document) orelse return .{}) orelse return .{};
    return .{
        .link = linkColor(data.findValue(null, "link")),
        .visited = linkColor(data.findValue(null, "vlink")),
        .active = linkColor(data.findValue(null, "alink")),
    };
}

/// The first body element that is a child of the root of `document`, an html element.
pub fn bodyOf(document: *runtime.Instance) ?*runtime.Instance {
    const node = instance_bridge.getNodeBase(document) orelse return null;
    const root = node.firstElementChild() orelse return null;
    if (!isHtmlNamed(root, "html")) return null;
    var child = root.firstChild();
    return while (child) |c| : (child = c.next_sibling) {
        if (isHtmlNamed(c, "body")) break c.registeredInstance();
    } else null;
}

fn linkColor(input: ?[]const u8) ?u24 {
    const color = font_hints.parseLegacyColor(input orelse return null, font_hints.cssNamedColor) orelse return null;
    return @as(u24, color.r) << 16 | @as(u24, color.g) << 8 | color.b;
}

fn isHtmlNamed(node: *NodeBase, local: []const u8) bool {
    if (node.node_type != NodeBase.ELEMENT_NODE) return false;
    const data = element_data.of(node.registeredInstance() orelse return false) orelse return false;
    return data.name.isHtml() and eql(data.localName(), local);
}

/// The width that a table's border attribute maps to: 1 when it is there and
/// not a non-negative integer (15.3.8). Zero is "equivalent to zero".
fn tableBorder(input: []const u8) i64 {
    return reflection.parseNonNegativeInteger(input) orelse 1;
}

/// Whether `input` is one of the values that the rules of html-hints.css for
/// the attribute name. (They stand behind those for `border` in the
/// specification's sheet, so an attribute with such a value has the last word.)
fn isOneOf(input: ?[]const u8, comptime values: []const []const u8) bool {
    const value = input orelse return false;
    inline for (values) |one| if (std.ascii.eqlIgnoreCase(value, one)) return true;
    return false;
}

const frame_values = [_][]const u8{ "void", "above", "below", "hsides", "lhs", "rhs", "vsides", "box", "border" };
const rules_values = [_][]const u8{ "none", "groups", "rows", "cols", "all" };

const margins_horizontal = [_][]const u8{ "margin-left", "margin-right" };
const margins_vertical = [_][]const u8{ "margin-top", "margin-bottom" };
const border_widths = [_][]const u8{ "border-top-width", "border-right-width", "border-bottom-width", "border-left-width" };
const border_styles = [_][]const u8{ "border-top-style", "border-right-style", "border-bottom-style", "border-left-style" };
const border_colors = [_][]const u8{ "border-top-color", "border-right-color", "border-bottom-color", "border-left-color" };
const paddings = [_][]const u8{ "padding-top", "padding-right", "padding-bottom", "padding-left" };

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// Whether an input element's type attribute is in the Image Button state.
fn isImageButton(type_value: ?[]const u8) bool {
    const value = type_value orelse return false;
    return std.ascii.eqlIgnoreCase(std.mem.trim(u8, value, " \t\n\r\x0c"), "image");
}

/// 15.3.2: "the first attribute that exists maps to the pixel length property", and one is of two sides: `marginheight` of the body, its `topmargin`, or
/// `marginheight` of the frame that it is in, of the margins above and below; `marginwidth`, `leftmargin` or the frame's `marginwidth` of those at the
/// sides. The body's own stand first, as in Firefox 162; in Chrome 160 and Safari 27.3 the frame's do.
///
/// In one thing that is not the text (docs/deviations.md): an attribute that is no such length is passed over, and not taken for 8px, as in all three browsers.
/// (`bottommargin` and `rightmargin`, which old pages have beside the others, say nothing: the text, Chrome and Firefox. In Safari each is of its own side.)
fn bodyMargins(b: *Builder, a: Attributes) Allocator.Error!void {
    const height = a.pixels(&.{ .marginheight, .topmargin, .frame_marginheight });
    const width = a.pixels(&.{ .marginwidth, .leftmargin, .frame_marginwidth });
    if (height) |value| for ([_][]const u8{ "margin-top", "margin-bottom" }) |property| try b.px(property, @floatFromInt(value));
    if (width) |value| for ([_][]const u8{ "margin-left", "margin-right" }) |property| try b.px(property, @floatFromInt(value));
}

fn build(b: *Builder, local: []const u8, a: Attributes) Allocator.Error!void {
    if (eql(local, "body")) {
        try bodyMargins(b, a);
        try b.legacyColor(a.get(.bgcolor), &.{"background-color"});
        try b.legacyColor(a.get(.text), &.{"color"});
    } else if (eql(local, "table")) {
        try b.pixelLength(a.get(.cellspacing), &.{"border-spacing"});
        try b.dimensionProperty(a.get(.height), &.{"height"});
        try b.nonzeroDimensionProperty(a.get(.width), &.{"width"});
        // "table[rules=none i], ... { border-style: hidden; }", which those for
        // `border` and for `frame` follow.
        var line: ?[]const u8 = if (isOneOf(a.get(.rules), &rules_values)) "hidden" else null;
        // 15.3.8: border maps to the pixel length properties of the border
        // widths, 1px when present but not a non-negative integer.
        if (a.get(.border)) |input| {
            const value = tableBorder(input);
            for (border_widths) |property| try b.px(property, @floatFromInt(value));
            // "table[border] { border-style: outset; } /* only if border is
            // not equivalent to zero */", which the rules for `frame` follow.
            if (value != 0) line = "outset";
        }
        if (line) |own| if (!isOneOf(a.get(.frame), &frame_values)) for (border_styles) |property| try b.set(property, own);
        try b.legacyColor(a.get(.bgcolor), &.{"background-color"});
        try b.legacyColor(a.get(.bordercolor), &border_colors);
    } else if (eql(local, "col") or eql(local, "colgroup")) {
        // (15.3.8 has it of a col alone; Chrome, Firefox and Safari of a colgroup too: docs/deviations.md.)
        try b.dimensionProperty(a.get(.width), &.{"width"});
    } else if (eql(local, "thead") or eql(local, "tbody") or eql(local, "tfoot") or eql(local, "tr")) {
        try b.dimensionProperty(a.get(.height), &.{"height"});
        try b.legacyColor(a.get(.bgcolor), &.{"background-color"});
    } else if (eql(local, "td") or eql(local, "th")) {
        try b.nonzeroDimensionProperty(a.get(.width), &.{"width"});
        try b.nonzeroDimensionProperty(a.get(.height), &.{"height"});
        try b.pixelLength(a.get(.table_cellpadding), &paddings);
        // "table[border] > tr > td, ... { /* only if border is not equivalent
        // to zero */ border-width: 1px; border-style: inset; }", which the
        // rules for `rules` follow.
        if (a.get(.table_border)) |input| if (tableBorder(input) != 0 and !isOneOf(a.get(.table_rules), &rules_values)) {
            for (border_widths) |property| try b.px(property, 1);
            for (border_styles) |property| try b.set(property, "inset");
        };
        // HTML 15.3.8 gives the table's own borders the color of its
        // bordercolor and says nothing of the cells: a gap in the text. The
        // cells have it too, whether the attributes give them a border or CSS
        // does, and not the border-color that CSS gives the table: Firefox 162
        // on both, Chrome 160 on the first where the attributes give the
        // border, and WPT's table-border-color-not-inherited.html on both
        // ([ruling sites2-3]; docs/deviations.md).
        try b.legacyColor(a.get(.table_bordercolor), &border_colors);
        try b.legacyColor(a.get(.bgcolor), &.{"background-color"});
    } else if (eql(local, "hr")) {
        // 15.3.11: beside a color or a noshade attribute, whatever its value is, half of size is how wide each border is; else size one is a zero bottom border, and more a height two less.
        if (a.get(.size)) |input| if (reflection.parseNonNegativeInteger(input)) |size| {
            if (a.get(.color) != null or a.get(.noshade) != null) {
                for (border_widths) |property| try b.px(property, @as(f64, @floatFromInt(size)) / 2);
            } else if (size == 1) {
                try b.px("border-bottom-width", 0);
            } else if (size > 1) {
                try b.px("height", @floatFromInt(size - 2));
            }
        };
        try b.dimensionProperty(a.get(.width), &.{"width"});
        // 15.3.11: "setting the element's 'color' property", which its borders
        // take (Firefox; Chrome sets their color and the background's).
        try b.legacyColor(a.get(.color), &.{"color"});
    } else if (eql(local, "canvas")) {
        try b.aspectRatioIntegers(a.get(.width), a.get(.height));
    } else if (eql(local, "iframe")) {
        // 15.4.3: frameborder zero or an error (the rules for parsing
        // integers): no borders.
        if (a.get(.frameborder)) |input| {
            const zero = if (reflection.parseInteger(input)) |v| v == 0 else true;
            if (zero) for (border_widths) |property| try b.px(property, 0);
        }
        try b.dimensionProperty(a.get(.width), &.{"width"});
        try b.dimensionProperty(a.get(.height), &.{"height"});
    } else if (eql(local, "video")) {
        try b.dimensionProperty(a.get(.width), &.{"width"});
        try b.dimensionProperty(a.get(.height), &.{"height"});
        try b.aspectRatioDimensions(a.get(.width), a.get(.height));
    } else if (eql(local, "marquee")) {
        try b.dimensionProperty(a.get(.width), &.{"width"});
        try b.dimensionProperty(a.get(.height), &.{"height"});
        try b.dimensionProperty(a.get(.hspace), &margins_horizontal);
        try b.dimensionProperty(a.get(.vspace), &margins_vertical);
        try b.legacyColor(a.get(.bgcolor), &.{"background-color"});
    } else if (eql(local, "img") or eql(local, "embed") or eql(local, "object") or (eql(local, "input") and isImageButton(a.get(.type)))) {
        try b.dimensionProperty(a.get(.hspace), &margins_horizontal);
        try b.dimensionProperty(a.get(.vspace), &margins_vertical);
        // img, object and input type=image: a border attribute greater
        // than zero, solid borders of that width.
        if (!eql(local, "embed")) if (a.get(.border)) |input| if (reflection.parseNonNegativeInteger(input)) |width| if (width > 0) {
            for (border_widths) |property| try b.px(property, @floatFromInt(width));
            for (border_styles) |property| try b.set(property, "solid");
        };
        try b.dimensionProperty(a.get(.width), &.{"width"});
        try b.dimensionProperty(a.get(.height), &.{"height"});
        if (eql(local, "img") or eql(local, "input")) try b.aspectRatioDimensions(a.get(.width), a.get(.height));
    }
}

pub const Dimension = struct { value: f64, percentage: bool };

/// HTML 2.3.4.4 "rules for parsing dimension values"; null is failure.
pub fn parseDimension(input: []const u8) ?Dimension {
    // Step 2.
    var position: usize = 0;
    // Step 3.
    while (position < input.len and isAsciiWhitespace(input[position])) position += 1;
    // Step 4.
    if (position >= input.len or !std.ascii.isDigit(input[position])) return null;
    // Step 5.
    var value: f64 = 0;
    while (position < input.len and std.ascii.isDigit(input[position])) : (position += 1) {
        value = value * 10 + @as(f64, @floatFromInt(input[position] - '0'));
    }
    // Step 6.
    if (position >= input.len) return .{ .value = value, .percentage = false };
    // Step 7.
    if (input[position] == '.') {
        position += 1;
        if (position >= input.len or !std.ascii.isDigit(input[position])) return current(value, input, position);
        var divisor: f64 = 1;
        while (true) {
            divisor *= 10;
            value += @as(f64, @floatFromInt(input[position] - '0')) / divisor;
            position += 1;
            if (position >= input.len) return .{ .value = value, .percentage = false };
            if (!std.ascii.isDigit(input[position])) break;
        }
    }
    // Step 8.
    return current(value, input, position);
}

/// "The current dimension value".
fn current(value: f64, input: []const u8, position: usize) Dimension {
    if (position >= input.len) return .{ .value = value, .percentage = false };
    return .{ .value = value, .percentage = input[position] == '%' };
}

/// HTML 2.3.4.5 "rules for parsing nonzero dimension values".
pub fn parseNonzeroDimension(input: []const u8) ?Dimension {
    const value = parseDimension(input) orelse return null;
    if (value.value == 0) return null;
    return value;
}

fn isAsciiWhitespace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == 0x0c or c == '\r';
}

const testing = std.testing;

test "rules for parsing dimension values: lengths, fractions, percentages, failure" {
    try testing.expectEqual(Dimension{ .value = 100, .percentage = false }, parseDimension("100").?);
    try testing.expectEqual(Dimension{ .value = 100, .percentage = false }, parseDimension("  100px").?);
    try testing.expectEqual(Dimension{ .value = 50, .percentage = true }, parseDimension("50%").?);
    try testing.expectEqual(Dimension{ .value = 12.5, .percentage = true }, parseDimension("12.5%").?);
    try testing.expectEqual(Dimension{ .value = 7, .percentage = false }, parseDimension("7.").?);
    try testing.expectEqual(Dimension{ .value = 7, .percentage = true }, parseDimension("7.%").?);
    try testing.expectEqual(Dimension{ .value = 0, .percentage = false }, parseDimension("0").?);
    try testing.expectEqual(@as(?Dimension, null), parseDimension(""));
    try testing.expectEqual(@as(?Dimension, null), parseDimension("-5"));
    try testing.expectEqual(@as(?Dimension, null), parseDimension(".5"));
    try testing.expectEqual(@as(?Dimension, null), parseNonzeroDimension("0"));
    try testing.expectEqual(@as(?Dimension, null), parseNonzeroDimension("0.0%"));
}

test "attributes a hint reads are taken by name; others are not" {
    var a: Attributes = .{};
    a.take("width", "10");
    a.take("class", "x");
    a.take("table_cellpadding", "4");
    a.take("table_border", "4");
    try testing.expectEqualStrings("10", a.get(.width).?);
    try testing.expect(a.get(.table_cellpadding) == null and a.get(.table_border) == null);
    try testing.expect(eligible("td") and eligible("img") and !eligible("div"));
}

test "a hint is kept for the same attributes with the same values alone" {
    var a: Attributes = .{};
    a.take("width", "10");
    a.take("bgcolor", "");
    const inputs = try DimensionHint.copyInputs(testing.allocator, a);
    defer testing.allocator.free(inputs);
    var local = "td".*;
    const hint: DimensionHint = .{ .allocator = testing.allocator, .local = &local, .inputs = inputs, .block = undefined };
    try testing.expect(hint.matches("td", a));
    try testing.expect(!hint.matches("th", a));
    // One less, one more, one of another name, and a longer value of the same beginning.
    try testing.expect(!hint.matches("td", .{}));
    var b = a;
    b.set(.bgcolor, null);
    try testing.expect(!hint.matches("td", b));
    b = a;
    b.set(.height, "10");
    try testing.expect(!hint.matches("td", b));
    b.set(.width, null);
    try testing.expect(!hint.matches("td", b));
    b = a;
    b.set(.width, "100");
    try testing.expect(!hint.matches("td", b));
}

test "a table's border is zero for what the rules for parsing integers read as zero, and one for what they do not read" {
    for ([_][]const u8{ "0", "00", "0px", " 0", "-0", "0.5" }) |input| try testing.expectEqual(@as(i64, 0), tableBorder(input));
    for ([_][]const u8{ "", "x", "-1", "border" }) |input| try testing.expectEqual(@as(i64, 1), tableBorder(input));
    try testing.expectEqual(@as(i64, 7), tableBorder("07"));
}
