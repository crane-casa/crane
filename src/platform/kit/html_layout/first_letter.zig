//! ::first-letter (CSS Pseudo 4 2.2): the first letter of a block container's first line, with the punctuation around it, has a box of its own in the element that its text is in.
//!
//! The box is made when all that is in the block has its boxes: the text's box is parted there, in what is before the letter, the letter and the rest, and `Tree.text_cuts` has which part of the text each
//! of them shows. (So do Blink, whose FirstLetterPseudoElement parts the LayoutText into two fragments, and WebKit's RenderTreeBuilder::FirstLetter; Gecko's nsFirstLetterFrame is around a frame of the
//! same text. Read for the design; no code taken.) A tree with such boxes is made as a whole for every change of it, as the letter may be in another element after any.

const std = @import("std");
const box_tree = @import("box_tree.zig");
const letters = @import("letters.zig");
const platform = @import("platform");
const ruby = @import("ruby.zig");
const style_mod = @import("style.zig");
const text_metrics = @import("text_metrics.zig");
const turn_mod = @import("turn.zig");

const Allocator = std.mem.Allocator;
const Box = box_tree.Box;
const Builder = box_tree.Builder;
const Index = box_tree.Index;
const LayoutStyle = platform.LayoutStyle;
const Tree = box_tree.Tree;
const none = box_tree.none;

/// The part of its text that a box shows, and the next box of the same text.
pub const Cut = struct { from: u32, to: u32, next: Index = none };

/// How a letter stands on its line that is as high as several (`initial-letter`, CSS Inline 3 7): its box is an inline block that is as large as what is seen of it, and makes the line no higher, and the
/// lines behind that go around it as around a float (`Breaker.placeInitial`).
pub const Initial = struct {
    /// How far the side of its content box where the lines begin is before the baseline of its line, if that is at the top of the letter's first one.
    from_line: f64,
    /// So much lower than that is its line: those of the lines beside it that it stands above (7.6.1).
    raise: f64,
    /// The lines that go down with it, and whether that is more than one.
    sunk: f64,
    is_sunken: bool,
};

/// The first letter of block container `index`, whose style says that it looks otherwise, has its box.
pub fn arrange(b: *Builder, index: Index) Allocator.Error!void {
    const tree = b.tree;
    const block = tree.get(index).*;
    if (block.node_kind != .element or block.replaced != .no or block.isItemContainer() or block.first_child == none) return;
    var at = block.first_child;
    var is_preceded = false;
    const text, const place = found: while (at != none) {
        const box = tree.get(at);
        if (box.node_kind == .marker and box.out_of_flow == .no) is_preceded = true;
        // (Of a ruby the base is read, over which its annotation is: Chrome 160 and Firefox 162.)
        if (tree.has_rubies and box.kind == .atomic_inline) if (ruby.baseOf(tree, at)) |base| if (tree.get(base).first_child != none) {
            at = tree.get(base).first_child;
            continue;
        };
        const into = enters(box) orelse return;
        if (box.kind == .text) switch (letterIn(box_tree.textOf(tree, b.reader, at), box.style, block.style.first_letter == .of_two)) {
            .nothing => {},
            .ends => return,
            .letter => |place| break :found .{ at, place },
        };
        // (What is behind a block is on no first line.)
        at = if (into and box.first_child != none) box.first_child else behind(tree, at, index) orelse return;
    } else return;
    const parent = tree.get(text).parent;
    const was = tree.get(text).*;
    // (Its style is that of the parts behind the letter, and may be nobody else's: a text in an element without a box has one of its own.)
    tree.styles.retain(was.style);
    defer tree.styles.release(b.allocator, was.style);
    // (What a pseudo-element writes is in that, and a Text may be in an element without a box.)
    var around: platform.LayoutNode = .none;
    if (was.node.id != 0) around = b.reader.parent(was.node) else {
        var holder = parent;
        while (tree.get(holder).node.id == 0) holder = tree.get(holder).parent;
        around = tree.get(holder).node;
    }
    var value: LayoutStyle = undefined;
    const node = b.reader.letterStyle(block.node, around, &value) orelse return;
    const space: turn_mod.Turn = @bitCast(was.style.space);
    if (!space.isNone()) turn_mod.turnStyle(&value, space);
    value.writing_mode = .horizontal_tb;
    value.space = was.style.space;
    const whole = box_tree.textOf(tree, b.reader, text).len;
    // "If initial-letter is applied to an inline-level box that is [...] preceded by other inline-level content, its used value is normal", and "cannot apply to any element whose float is not none or
    // position is not static, because these values cause its display to compute to block" (7.3).
    const is_initial = value.initial_size != 0 and !is_preceded and value.float == .none and value.position != .absolute and value.position != .fixed and (place[0] == 0 or was.style.white_space_collapse == .collapse);
    if (is_initial) value.display = .{ .outer = .inline_, .inner = .flow_root };
    var initial: ?[2]Index = null;
    const Part = struct { usize, usize, bool };
    const parts = [_]Part{ .{ 0, place[0], false }, .{ place[0], place[1], true }, .{ place[1], whole, false } };
    // (The first of them is the box that there was, so that its node has a box whatever is asked of it.)
    var before: Index = none;
    for (try b.takeChildren(parent)) |kid| {
        if (kid != text) {
            tree.link(parent, kid);
            continue;
        }
        for (parts) |part| {
            const from, const to, const is_letter = part;
            if (from == to) continue;
            const style = if (is_letter) try tree.styles.intern(b.allocator, &value) else was.style;
            var holder = parent;
            if (is_letter) {
                const kind, const out_of_flow = Builder.kindOf(style, .no, .other, true);
                holder = try b.append(parent, .{ .node = node, .node_kind = .first_letter, .kind = if (kind == .atomic_inline and !is_initial) .inline_box else kind, .style = style, .out_of_flow = out_of_flow });
                try tree.by_node.put(b.allocator, node.id, holder);
            }
            var own = text;
            if (before == none) {
                tree.styles.retain(style);
                tree.styles.release(b.allocator, was.style);
                tree.get(text).style = style;
                tree.link(holder, text);
            } else {
                tree.styles.retain(style);
                own = try b.append(holder, .{ .node = was.node, .node_kind = was.node_kind, .kind = .text, .style = style, .cache = .{ .width = was.cache.width } });
                tree.text_cuts.getPtr(before).?.next = own;
            }
            try tree.text_cuts.put(b.allocator, own, .{ .from = @intCast(from), .to = @intCast(to) });
            if (is_letter and is_initial) initial = .{ holder, own };
            before = own;
        }
    }
    try b.fixupLevel(parent);
    if (initial) |boxes| try fit(b, boxes[0], boxes[1]);
}

/// Initial letter `index` with `text` in it has its size (CSS Inline 3 7.5), and with that all of its style: nothing of what it is depends on where it stands.
///
/// (So has it Chrome 160, whose box is what is seen of the letter on the other sides too: beside an "x" it begins at the top of that. In Safari 27.3 it is as wide as the letter's advance; Firefox 162 has
/// no such letters. The alignment points are the capitals' height and the alphabetic baseline, as in the two: nobody has `initial-letter-align`.)
noinline fn fit(b: *Builder, index: Index, text: Index) Allocator.Error!void {
    const tree = b.tree;
    var around = tree.get(index).parent;
    while (tree.get(around).kind == .inline_box) around = tree.get(around).parent;
    const font = tree.fontOf(around);
    const line = style_mod.lineHeight(tree.get(around).style, font);
    const was = tree.get(index).style;
    var value = was.*;
    const size: f64 = value.initial_size;
    const sink: f64 = if (value.initial_sink == 0) @floor(size) else @floatFromInt(value.initial_sink);
    // 7.5.3: "For an N-line drop initial in a Western script, the cap-height of the letter needs to be (N - 1) times the line-height, plus the cap-height of the surrounding text." The line height is
    // that "of the containing block".
    const high = (size - 1) * line + font.capHeight();
    const own_high = text_metrics.Font.of(&value).capHeight();
    if (own_high > 0) value.font_size = @min(value.font_size * high / own_high, platform.max_layout_length);
    const own: text_metrics.Font = .of(&value);
    // 7.5.5: "its content box is sized to fit both: the specified sink [...], the glyph outlines of all the glyphs it contains".
    const text_shown = box_tree.shownIn(tree, b.reader, text, &value);
    const shown = try b.reader.scratch.dupe(u8, text_shown.shownFor(0, text_shown.own.len));
    const measured = letters.ink(&value, shown);
    // (The layout knows the outlines of the built-in fonts alone. Of a line that goes down they are asked as they lie along it.)
    var along = value;
    along.letters = .along_lines;
    const ink = if (value.fonts != null or isOfOthers(shown)) b.reader.lettersInk(&along, shown) orelse measured.ink else measured.ink;
    const has_ink = ink.width > 0 and value.letters != .upright;
    const at_left = if (has_ink) ink.x else 0;
    const width = if (has_ink) ink.width else measured.width;
    var over = high;
    var under: f64 = 0;
    var from_line: f64 = undefined;
    if (value.letters == .along_lines) {
        // "However, if its block-start padding and border are both zero, then its block-start content edge instead coincides with its over alignment point exactly".
        const top = value.padding[style_mod.top];
        if (value.border[style_mod.top] != 0 or top.px != 0 or top.has_percent) over = @max(over, -ink.y);
        under = @max(0, ink.y + ink.height);
        from_line = if (tree.has_turned and tree.spaceOf(around).overIsLast()) under else font.capHeight() + over - high;
        value.line_height = .{ .kind = .length, .value = @max(0, 2 * over - own.ascent() + own.descent()) };
    } else {
        // (On lines that go by the middle of the letters, it is in the middle of its lines.)
        over = own.ascent() + own.descent();
        from_line = (over - (size - 1) * line) / 2;
        value.line_height = .{ .kind = .length, .value = over };
    }
    value.box_sizing = .content_box;
    value.width = .fixed(width);
    value.height = .fixed(over + under);
    // 7.6.2: "its margin box is kerned (negatively inset) by [...] the distance between its glyph bounding box and its start side bearing".
    value.text_indent = .fixed(if (value.direction == .rtl) at_left + width - measured.width else -at_left);
    value.indent_hangs = false;
    value.indents_each = false;
    value.text_align = .start;
    value.text_align_last = .auto;
    value.text_wrap_mode = .nowrap;
    value.vertical_align = .{};
    const style = try tree.styles.intern(b.allocator, &value);
    for ([_]Index{ index, text }) |one| {
        tree.styles.retain(style);
        tree.styles.release(b.allocator, tree.get(one).style);
        tree.get(one).style = style;
    }
    tree.styles.release(b.allocator, style);
    try tree.initials.put(b.allocator, index, .{ .from_line = from_line, .raise = @max(0, size - sink) * line, .sunk = sink * line, .is_sunken = sink > 1 });
}

/// Whether a letter in `text` may be past the tables of the built-in fonts.
fn isOfOthers(text: []const u8) bool {
    for (text) |byte| if (byte >= 0xD6) return true;
    return false;
}

/// Whether what is in `box` is on the first line of the block that it is in, and a box beside that is not asked; null where the line begins with it, or in it, and nobody else's letter is there.
/// "The first letter must occur on the first formatted line", and that "of a table-cell or inline-block cannot be the first letter of an ancestor".
fn enters(box: *const Box) ?bool {
    // (A letter that has a box by a block inside of this one is that block's, wherever it stands: the rest of its text does not begin with another.)
    if (box.node_kind == .first_letter) return null;
    if (box.out_of_flow != .no or box.node_kind == .marker) return false;
    if (box.kind == .text) return false;
    if (box.kind == .line_break or box.kind == .atomic_inline or box.replaced != .no) return null;
    if (box.isItemContainer() or box.part().isInTable() or box.style.display.box == .normal and box.style.display.inner == .table) return null;
    return true;
}

/// The box behind `from` and all that is in it, of those in `within`; `none` behind the last one, and null behind a block.
fn behind(tree: *const Tree, from: Index, within: Index) ?Index {
    var at = from;
    while (at != within) : (at = tree.get(at).parent) {
        const box = tree.get(at);
        if (box.inFlow() and box.isBlockLevel() and box.kind != .anonymous_block and box.node_kind != .marker) return null;
        if (box.next_sibling != none) return box.next_sibling;
    }
    return none;
}

const Found = union(enum) { nothing, ends, letter: [2]usize };

/// Where the first letter of `text` is, with what is around it: "any punctuation [...] that precedes the first typographic letter unit, as well as any intervening typographic space", and "that follows it, other than
/// Ps and Pd". A text of punctuation alone has that for its first letter (Chrome 160, Firefox 162 and Safari 27.3). `of_two`: "in Dutch, if the letter combination "ij" appears at the beginning of an
/// element, both letters should be considered within the ::first-letter".
fn letterIn(text: []const u8, style: *const LayoutStyle, of_two: bool) Found {
    const keeps_breaks = switch (style.white_space_collapse) {
        .collapse, .preserve_spaces => false,
        else => true,
    };
    var from: usize = 0;
    while (from < text.len) switch (text[from]) {
        ' ', '\t', '\r', 0x0c => from += 1,
        '\n' => if (keeps_breaks) return .ends else {
            from += 1;
        },
        else => break,
    };
    if (from == text.len) return .nothing;
    var at = from;
    // (A text that begins with a space of another kind, as U+00A0 or U+2003, has no first letter: css-backgrounds/first-letter-space-not-selected.html, in all three browsers.)
    if (isSpace(text_metrics.decoded(text, &at))) return .ends;
    at = from;
    var marked = from;
    while (at < text.len) {
        var next = at;
        const cp = text_metrics.decoded(text, &next);
        if (isIn(&punctuation, cp)) {
            at += text_metrics.letterLength(text[at..]);
            marked = at;
        } else if (marked != from and isSpace(cp)) at = next else break;
    }
    if (at == text.len or std.ascii.isWhitespace(text[at])) return if (marked == from) .nothing else .{ .letter = .{ from, marked } };
    const pair = of_two and (std.mem.startsWith(u8, text[at..], "ij") or std.mem.startsWith(u8, text[at..], "IJ"));
    if (pair) at += 1;
    at += syllableLength(text[at..]);
    var end = at;
    while (at < text.len) {
        var next = at;
        const cp = text_metrics.decoded(text, &next);
        if (isIn(&punctuation, cp) and !isIn(&opening, cp)) {
            at += text_metrics.letterLength(text[at..]);
            end = at;
        } else if (isSpace(cp) and cp != ' ' and cp != 0xA0) at = next else break;
    }
    return .{ .letter = .{ from, end } };
}

/// The first letter of `text` as those who read it have it: of the scripts of India all consonants that are joined, and the signs of the vowel that stands behind them (UAX #29, GB9a and GB9c).
fn syllableLength(text: []const u8) usize {
    var end: usize = 0;
    while (true) {
        var last = end;
        end += text_metrics.letterLength(text[end..]);
        var joins = false;
        while (last < end) joins = isJoiner(text_metrics.decoded(text, &last));
        while (end < text.len) {
            var next = end;
            const cp = text_metrics.decoded(text, &next);
            if (!isVowelSign(cp)) break;
            joins = isJoiner(cp);
            end = next;
        }
        var next = end;
        if (!joins or end == text.len or !isIndic(text_metrics.decoded(text, &next))) return end;
    }
}

fn isJoiner(cp: u21) bool {
    return switch (cp) {
        0x94D, 0x9CD, 0xACD, 0xB4D, 0xC4D, 0xD4D => true,
        else => false,
    };
}

fn isIndic(cp: u21) bool {
    return cp >= 0x900 and cp < 0xD80;
}

/// Those that have room of their own (Mc).
fn isVowelSign(cp: u21) bool {
    if (!isIndic(cp)) return false;
    return switch (cp & 0x7F) {
        0x03, 0x3E...0x40, 0x46...0x4C, 0x4E, 0x4F => true,
        else => isJoiner(cp),
    };
}

/// The class Zs without the ideographic space.
fn isSpace(cp: u21) bool {
    return switch (cp) {
        ' ', 0xA0, 0x1680, 0x2000...0x200A, 0x202F, 0x205F => true,
        else => false,
    };
}

fn isIn(ranges: []const [2]u21, character: u21) bool {
    const Order = struct {
        fn of(asked: u21, range: [2]u21) std.math.Order {
            return if (asked < range[0]) .lt else if (asked > range[1]) .gt else .eq;
        }
    };
    return std.sort.binarySearch([2]u21, ranges, character, Order.of) != null;
}

/// The classes P* of Unicode 16.0.
const punctuation = [_][2]u21{
    .{ 0x21, 0x23 },       .{ 0x25, 0x2A },       .{ 0x2C, 0x2F },       .{ 0x3A, 0x3B },       .{ 0x3F, 0x40 },       .{ 0x5B, 0x5D },       .{ 0x5F, 0x5F },
    .{ 0x7B, 0x7B },       .{ 0x7D, 0x7D },       .{ 0xA1, 0xA1 },       .{ 0xA7, 0xA7 },       .{ 0xAB, 0xAB },       .{ 0xB6, 0xB7 },       .{ 0xBB, 0xBB },
    .{ 0xBF, 0xBF },       .{ 0x37E, 0x37E },     .{ 0x387, 0x387 },     .{ 0x55A, 0x55F },     .{ 0x589, 0x58A },     .{ 0x5BE, 0x5BE },     .{ 0x5C0, 0x5C0 },
    .{ 0x5C3, 0x5C3 },     .{ 0x5C6, 0x5C6 },     .{ 0x5F3, 0x5F4 },     .{ 0x609, 0x60A },     .{ 0x60C, 0x60D },     .{ 0x61B, 0x61B },     .{ 0x61D, 0x61F },
    .{ 0x66A, 0x66D },     .{ 0x6D4, 0x6D4 },     .{ 0x700, 0x70D },     .{ 0x7F7, 0x7F9 },     .{ 0x830, 0x83E },     .{ 0x85E, 0x85E },     .{ 0x964, 0x965 },
    .{ 0x970, 0x970 },     .{ 0x9FD, 0x9FD },     .{ 0xA76, 0xA76 },     .{ 0xAF0, 0xAF0 },     .{ 0xC77, 0xC77 },     .{ 0xC84, 0xC84 },     .{ 0xDF4, 0xDF4 },
    .{ 0xE4F, 0xE4F },     .{ 0xE5A, 0xE5B },     .{ 0xF04, 0xF12 },     .{ 0xF14, 0xF14 },     .{ 0xF3A, 0xF3D },     .{ 0xF85, 0xF85 },     .{ 0xFD0, 0xFD4 },
    .{ 0xFD9, 0xFDA },     .{ 0x104A, 0x104F },   .{ 0x10FB, 0x10FB },   .{ 0x1360, 0x1368 },   .{ 0x1400, 0x1400 },   .{ 0x166E, 0x166E },   .{ 0x169B, 0x169C },
    .{ 0x16EB, 0x16ED },   .{ 0x1735, 0x1736 },   .{ 0x17D4, 0x17D6 },   .{ 0x17D8, 0x17DA },   .{ 0x1800, 0x180A },   .{ 0x1944, 0x1945 },   .{ 0x1A1E, 0x1A1F },
    .{ 0x1AA0, 0x1AA6 },   .{ 0x1AA8, 0x1AAD },   .{ 0x1B4E, 0x1B4F },   .{ 0x1B5A, 0x1B60 },   .{ 0x1B7D, 0x1B7F },   .{ 0x1BFC, 0x1BFF },   .{ 0x1C3B, 0x1C3F },
    .{ 0x1C7E, 0x1C7F },   .{ 0x1CC0, 0x1CC7 },   .{ 0x1CD3, 0x1CD3 },   .{ 0x2010, 0x2027 },   .{ 0x2030, 0x2043 },   .{ 0x2045, 0x2051 },   .{ 0x2053, 0x205E },
    .{ 0x207D, 0x207E },   .{ 0x208D, 0x208E },   .{ 0x2308, 0x230B },   .{ 0x2329, 0x232A },   .{ 0x2768, 0x2775 },   .{ 0x27C5, 0x27C6 },   .{ 0x27E6, 0x27EF },
    .{ 0x2983, 0x2998 },   .{ 0x29D8, 0x29DB },   .{ 0x29FC, 0x29FD },   .{ 0x2CF9, 0x2CFC },   .{ 0x2CFE, 0x2CFF },   .{ 0x2D70, 0x2D70 },   .{ 0x2E00, 0x2E2E },
    .{ 0x2E30, 0x2E4F },   .{ 0x2E52, 0x2E5D },   .{ 0x3001, 0x3003 },   .{ 0x3008, 0x3011 },   .{ 0x3014, 0x301F },   .{ 0x3030, 0x3030 },   .{ 0x303D, 0x303D },
    .{ 0x30A0, 0x30A0 },   .{ 0x30FB, 0x30FB },   .{ 0xA4FE, 0xA4FF },   .{ 0xA60D, 0xA60F },   .{ 0xA673, 0xA673 },   .{ 0xA67E, 0xA67E },   .{ 0xA6F2, 0xA6F7 },
    .{ 0xA874, 0xA877 },   .{ 0xA8CE, 0xA8CF },   .{ 0xA8F8, 0xA8FA },   .{ 0xA8FC, 0xA8FC },   .{ 0xA92E, 0xA92F },   .{ 0xA95F, 0xA95F },   .{ 0xA9C1, 0xA9CD },
    .{ 0xA9DE, 0xA9DF },   .{ 0xAA5C, 0xAA5F },   .{ 0xAADE, 0xAADF },   .{ 0xAAF0, 0xAAF1 },   .{ 0xABEB, 0xABEB },   .{ 0xFD3E, 0xFD3F },   .{ 0xFE10, 0xFE19 },
    .{ 0xFE30, 0xFE52 },   .{ 0xFE54, 0xFE61 },   .{ 0xFE63, 0xFE63 },   .{ 0xFE68, 0xFE68 },   .{ 0xFE6A, 0xFE6B },   .{ 0xFF01, 0xFF03 },   .{ 0xFF05, 0xFF0A },
    .{ 0xFF0C, 0xFF0F },   .{ 0xFF1A, 0xFF1B },   .{ 0xFF1F, 0xFF20 },   .{ 0xFF3B, 0xFF3D },   .{ 0xFF3F, 0xFF3F },   .{ 0xFF5B, 0xFF5B },   .{ 0xFF5D, 0xFF5D },
    .{ 0xFF5F, 0xFF65 },   .{ 0x10100, 0x10102 }, .{ 0x1039F, 0x1039F }, .{ 0x103D0, 0x103D0 }, .{ 0x1056F, 0x1056F }, .{ 0x10857, 0x10857 }, .{ 0x1091F, 0x1091F },
    .{ 0x1093F, 0x1093F }, .{ 0x10A50, 0x10A58 }, .{ 0x10A7F, 0x10A7F }, .{ 0x10AF0, 0x10AF6 }, .{ 0x10B39, 0x10B3F }, .{ 0x10B99, 0x10B9C }, .{ 0x10D6E, 0x10D6E },
    .{ 0x10EAD, 0x10EAD }, .{ 0x10F55, 0x10F59 }, .{ 0x10F86, 0x10F89 }, .{ 0x11047, 0x1104D }, .{ 0x110BB, 0x110BC }, .{ 0x110BE, 0x110C1 }, .{ 0x11140, 0x11143 },
    .{ 0x11174, 0x11175 }, .{ 0x111C5, 0x111C8 }, .{ 0x111CD, 0x111CD }, .{ 0x111DB, 0x111DB }, .{ 0x111DD, 0x111DF }, .{ 0x11238, 0x1123D }, .{ 0x112A9, 0x112A9 },
    .{ 0x113D4, 0x113D5 }, .{ 0x113D7, 0x113D8 }, .{ 0x1144B, 0x1144F }, .{ 0x1145A, 0x1145B }, .{ 0x1145D, 0x1145D }, .{ 0x114C6, 0x114C6 }, .{ 0x115C1, 0x115D7 },
    .{ 0x11641, 0x11643 }, .{ 0x11660, 0x1166C }, .{ 0x116B9, 0x116B9 }, .{ 0x1173C, 0x1173E }, .{ 0x1183B, 0x1183B }, .{ 0x11944, 0x11946 }, .{ 0x119E2, 0x119E2 },
    .{ 0x11A3F, 0x11A46 }, .{ 0x11A9A, 0x11A9C }, .{ 0x11A9E, 0x11AA2 }, .{ 0x11B00, 0x11B09 }, .{ 0x11BE1, 0x11BE1 }, .{ 0x11C41, 0x11C45 }, .{ 0x11C70, 0x11C71 },
    .{ 0x11EF7, 0x11EF8 }, .{ 0x11F43, 0x11F4F }, .{ 0x11FFF, 0x11FFF }, .{ 0x12470, 0x12474 }, .{ 0x12FF1, 0x12FF2 }, .{ 0x16A6E, 0x16A6F }, .{ 0x16AF5, 0x16AF5 },
    .{ 0x16B37, 0x16B3B }, .{ 0x16B44, 0x16B44 }, .{ 0x16D6D, 0x16D6F }, .{ 0x16E97, 0x16E9A }, .{ 0x16FE2, 0x16FE2 }, .{ 0x1BC9F, 0x1BC9F }, .{ 0x1DA87, 0x1DA8B },
    .{ 0x1E5FF, 0x1E5FF }, .{ 0x1E95E, 0x1E95F },
};

/// Ps and Pd of them.
const opening = [_][2]u21{
    .{ 0x28, 0x28 },     .{ 0x2D, 0x2D },     .{ 0x5B, 0x5B },     .{ 0x7B, 0x7B },     .{ 0x58A, 0x58A },     .{ 0x5BE, 0x5BE },     .{ 0xF3A, 0xF3A },
    .{ 0xF3C, 0xF3C },   .{ 0x1400, 0x1400 }, .{ 0x169B, 0x169B }, .{ 0x1806, 0x1806 }, .{ 0x2010, 0x2015 },   .{ 0x201A, 0x201A },   .{ 0x201E, 0x201E },
    .{ 0x2045, 0x2045 }, .{ 0x207D, 0x207D }, .{ 0x208D, 0x208D }, .{ 0x2308, 0x2308 }, .{ 0x230A, 0x230A },   .{ 0x2329, 0x2329 },   .{ 0x2768, 0x2768 },
    .{ 0x276A, 0x276A }, .{ 0x276C, 0x276C }, .{ 0x276E, 0x276E }, .{ 0x2770, 0x2770 }, .{ 0x2772, 0x2772 },   .{ 0x2774, 0x2774 },   .{ 0x27C5, 0x27C5 },
    .{ 0x27E6, 0x27E6 }, .{ 0x27E8, 0x27E8 }, .{ 0x27EA, 0x27EA }, .{ 0x27EC, 0x27EC }, .{ 0x27EE, 0x27EE },   .{ 0x2983, 0x2983 },   .{ 0x2985, 0x2985 },
    .{ 0x2987, 0x2987 }, .{ 0x2989, 0x2989 }, .{ 0x298B, 0x298B }, .{ 0x298D, 0x298D }, .{ 0x298F, 0x298F },   .{ 0x2991, 0x2991 },   .{ 0x2993, 0x2993 },
    .{ 0x2995, 0x2995 }, .{ 0x2997, 0x2997 }, .{ 0x29D8, 0x29D8 }, .{ 0x29DA, 0x29DA }, .{ 0x29FC, 0x29FC },   .{ 0x2E17, 0x2E17 },   .{ 0x2E1A, 0x2E1A },
    .{ 0x2E22, 0x2E22 }, .{ 0x2E24, 0x2E24 }, .{ 0x2E26, 0x2E26 }, .{ 0x2E28, 0x2E28 }, .{ 0x2E3A, 0x2E3B },   .{ 0x2E40, 0x2E40 },   .{ 0x2E42, 0x2E42 },
    .{ 0x2E55, 0x2E55 }, .{ 0x2E57, 0x2E57 }, .{ 0x2E59, 0x2E59 }, .{ 0x2E5B, 0x2E5B }, .{ 0x2E5D, 0x2E5D },   .{ 0x3008, 0x3008 },   .{ 0x300A, 0x300A },
    .{ 0x300C, 0x300C }, .{ 0x300E, 0x300E }, .{ 0x3010, 0x3010 }, .{ 0x3014, 0x3014 }, .{ 0x3016, 0x3016 },   .{ 0x3018, 0x3018 },   .{ 0x301A, 0x301A },
    .{ 0x301C, 0x301D }, .{ 0x3030, 0x3030 }, .{ 0x30A0, 0x30A0 }, .{ 0xFD3F, 0xFD3F }, .{ 0xFE17, 0xFE17 },   .{ 0xFE31, 0xFE32 },   .{ 0xFE35, 0xFE35 },
    .{ 0xFE37, 0xFE37 }, .{ 0xFE39, 0xFE39 }, .{ 0xFE3B, 0xFE3B }, .{ 0xFE3D, 0xFE3D }, .{ 0xFE3F, 0xFE3F },   .{ 0xFE41, 0xFE41 },   .{ 0xFE43, 0xFE43 },
    .{ 0xFE47, 0xFE47 }, .{ 0xFE58, 0xFE59 }, .{ 0xFE5B, 0xFE5B }, .{ 0xFE5D, 0xFE5D }, .{ 0xFE63, 0xFE63 },   .{ 0xFF08, 0xFF08 },   .{ 0xFF0D, 0xFF0D },
    .{ 0xFF3B, 0xFF3B }, .{ 0xFF5B, 0xFF5B }, .{ 0xFF5F, 0xFF5F }, .{ 0xFF62, 0xFF62 }, .{ 0x10D6E, 0x10D6E }, .{ 0x10EAD, 0x10EAD },
};

test "the first letter has the punctuation on both sides of it" {
    const Row = struct { []const u8, ?[]const u8 };
    for ([_]Row{
        .{ "Test", "T" },
        .{ "  Test", "T" },
        .{ ")T)est", ")T)" },
        .{ "\u{201C}\u{2018}A\u{2019}b", "\u{201C}\u{2018}A\u{2019}" },
        .{ "e\u{301}t", "e\u{301}" },
        .{ "-Test", "-T" },
        .{ "( T", "( T" },
        .{ "T(a", "T" },
        .{ "T\u{2003}.a", "T\u{2003}." },
        .{ "\u{AB}\u{A0}T\u{A0}\u{BB}a", "\u{AB}\u{A0}T" },
        .{ "\u{201C}", "\u{201C}" },
        .{ "ijs", "i" },
        .{ "\u{A0} ", null },
        .{ "\u{A0}A", null },
        .{ "\u{2003}A", null },
        .{ "\u{3010}字\u{3011}", "\u{3010}字\u{3011}" },
        .{ "", null },
    }) |row| {
        const found = letterIn(row[0], &.{}, false);
        if (row[1]) |letter| try std.testing.expectEqualStrings(letter, row[0][found.letter[0]..found.letter[1]]) else try std.testing.expect(found != .letter);
    }
    try std.testing.expectEqual([2]usize{ 0, 2 }, letterIn("ijs", &.{}, true).letter);
}
