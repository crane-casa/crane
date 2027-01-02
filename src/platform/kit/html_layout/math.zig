//! The layout of formulas (MathML Core 3, specs/w3c/mathml-core.md): an element of MathML whose `display` has `math` in it puts its children beside one another by
//! their baselines, and a token is as high as the letters in it.
//!
//! What a formula has beside its boxes is in a table of its own (`Formulas`), which a page without one does not have. A box of it says where it stands by its margin box and its
//! baseline, as any other does (`Part`), so what is in a formula may be HTML, and a formula may stand in anything.
//!
//! No box is made for the anonymous `<mrow>` that an `msqrt`, an `mpadded` and an `mtd` have their children in (3.1.3): nothing can be said of one and no script sees it, so each
//! of the three has the children itself, and lays them out as the row would.
//!
//! The order of its steps - who says what an operator is before the operator is laid out, and which boxes are laid out again to be as large as the others - is that of the specification as Blink
//! takes it (core/layout/mathml at b04f4abb56c0, BSD-3-Clause, THIRD_PARTY_NOTICES.md).
//!
//! Text and HTML right in an `<mrow>`: 3.1.3 and 3.3.1.2 speak of "in-flow children" and not of elements alone, and say nothing of a text between them. By CSS Display 3 2.1 a text is
//! in an anonymous inline box, and what lays out its children as boxes each in its place has an anonymous block around a run of those (as CSS Flexbox 1 4 says it): so the text is seen,
//! and stands in the row by its baseline. White space alone has no box. (Firefox 161 shows it too, Chrome 159 and Safari 27.3 do not: docs/deviations.md.) `float` has no effect there, as on a flex item: a row has no lines that it could be beside.

const std = @import("std");
const platform = @import("platform");
const dropping = @import("dropping");
const box_tree = @import("box_tree.zig");
const block = @import("block.zig");
const style_mod = @import("style.zig");
const text_metrics = @import("text_metrics.zig");
const text_writer = @import("text_writer.zig");
const operators = @import("operators.zig");
const Fonts = @import("math_fonts.zig").Fonts;
const Sign = @import("math_fonts.zig").Sign;
const Growing = @import("math_fonts.zig").Growing;
const Lengths = @import("math_fonts.zig").Lengths;
const math_parts = @import("math_parts.zig");
const Part = math_parts.Part;
const Extent = math_parts.Extent;
const Shape = math_parts.Shape;

const Allocator = std.mem.Allocator;
const Box = box_tree.Box;
const Index = box_tree.Index;
const Tree = box_tree.Tree;
const LayoutStyle = platform.LayoutStyle;

const top = style_mod.top;
const right = style_mod.right;
const bottom = style_mod.bottom;
const left = style_mod.left;

const inf = std.math.inf(f64);

/// What is known of the box of an element of MathML beside that box.
pub const Record = struct {
    /// What the element says.
    facts: platform.LayoutMath,
    /// Its width is what its layout makes of its contents (`widthsBefore`), until that layout is over.
    is_open: bool = false,
    /// How far over the baseline and under it the letters go that are in it, without its padding: "the line-over theoretical limit of the math content drawn, excluding any extra
    /// space" (3.1.1), which a border is a part of.
    ink: [2]f64 = .{ 0, 0 },
    /// By how much the end of its letters leans over the end of its margin box (3.1.1, "italic correction").
    italic: f64 = 0,
    /// Of an `<mo>`.
    operator: Operator = .{},
    /// What it draws itself: its bar, and of a root the sign, which is in `operator` as any other is.
    bar: ?platform.Rect = null,
    sign_at: platform.Point = .{},
    /// What its own layout found it to be for what is around it (3.2.4.1, 3.2.5.1): what its core operator says, 0 for one that is no embellished operator, and whether it is space-like.
    core: u64 = 0,
    is_space: bool = false,

    /// What it says to what is around it, as one number.
    fn answers(self: *const Record) u64 {
        var hash: std.hash.Wyhash = .init(@intFromBool(self.is_space));
        hash.update(std.mem.asBytes(&[_]f64{ self.ink[0], self.ink[1], self.italic }));
        hash.update(std.mem.asBytes(&self.core));
        return hash.final();
    }

    /// What it has of its own goes.
    pub fn drop(self: *Record, allocator: Allocator) void {
        self.setSign(allocator, null);
    }

    fn setSign(self: *Record, allocator: Allocator, sign: ?Sign) void {
        if (self.operator.sign) |*own| own.deinit(allocator);
        self.operator.sign = sign;
    }
};

/// What an operator is where it stands, which is for the formula around it to say (`give`): by the outermost embellished operator that it is the core of.
pub const Operator = struct {
    is_known: bool = false,
    /// The only character that is in it, where that is so (3.2.4.3, step 1).
    character: ?u21 = null,
    /// "The properties of an embellished operator" (3.2.4.2), the spaces in px.
    lspace: f64 = 0,
    rspace: f64 = 0,
    stretchy: bool = false,
    symmetric: bool = false,
    largeop: bool = false,
    movablelimits: bool = false,
    /// What it is to cover: "the stretch size constraint".
    target: Target = .none,
    /// How it is drawn in the place of its text.
    sign: ?Sign = null,

    pub const Target = union(enum) {
        none,
        /// "An inline stretch size constraint".
        along: f64,
        /// "A block stretch size constraint": over the baseline and under it.
        across: [2]f64,
    };

    /// Whether it is stretched across the line, or along it (3.2.4.1, "the stretch axis").
    fn grows(self: *const Operator, along: bool) bool {
        return self.stretchy and along == (if (self.character) |own| operators.growsAlong(own) else false);
    }
};

/// What a tree with a formula has beside its boxes.
pub const Formulas = struct {
    records: std.AutoArrayHashMapUnmanaged(Index, Record) = .empty,
    /// The fonts that were asked in the pass that is running.
    fonts: ?*Fonts = null,

    pub fn deinit(self: *Formulas, allocator: Allocator) void {
        self.endPass(allocator);
        self.clear(allocator);
        self.records.deinit(allocator);
        allocator.destroy(self);
    }

    pub fn clear(self: *Formulas, allocator: Allocator) void {
        for (self.records.values()) |*record| record.drop(allocator);
        dropping.all(&self.records);
    }

    pub fn remove(self: *Formulas, allocator: Allocator, index: Index) void {
        const record = self.records.getPtr(index) orelse return;
        record.drop(allocator);
        _ = self.records.swapRemove(index);
    }

    /// The source has its fonts' files for as long as it is asked, and no longer.
    pub fn endPass(self: *Formulas, allocator: Allocator) void {
        const fonts = self.fonts orelse return;
        self.fonts = null;
        fonts.deinit(allocator);
    }

    fn fontsFor(self: *Formulas, ctx: *const block.Context) Allocator.Error!*Fonts {
        if (self.fonts) |fonts| {
            if (fonts.arena.queryCapacity() < Fonts.most) return fonts;
            self.endPass(ctx.allocator);
        }
        self.fonts = try .create(ctx);
        return self.fonts.?;
    }
};

/// Whether `style` is that of a formula whose children stand in a row, or as its element has them: of any but a token.
pub fn isFormula(style: *const LayoutStyle) bool {
    return style.display.inner == .math;
}

/// How wide the contents of formula `index` are, as far as its own width is by them, before they are laid out. "The inline size of the math content" is an outcome of the layout (3.1.2),
/// so nobody is asked for one that is as wide as that: `shrinks`, and it says no width itself. It has all the room that there is, and is as wide as it turns out in the end (`arrange`).
pub noinline fn widthsBefore(ctx: *block.Context, index: Index, known: block.Known, shrinks: bool) Allocator.Error!block.Intrinsic {
    const style = ctx.tree.get(index).style;
    const record = ctx.tree.formulaOf(index) orelse return block.widthsAs(ctx, known);
    record.is_open = false;
    if (style.aspect_ratio > 0 or style.size_containment != .none or block.isNamed(style.width) or block.isNamed(style.min_width) or block.isNamed(style.max_width)) return block.widthsAs(ctx, known);
    record.is_open = shrinks and style.width.kind == .auto;
    // (The lines of a token are laid out in the width that they need.)
    return if (isFormula(style)) .{ .min = 0, .max = inf } else block.widthsAs(ctx, known);
}

/// What is in box `index`, a token or another element of a formula, whose own width, and height where that is definite, are in `level`.
///
/// (This is on the stack once for each element around: block.Midway says why it does so little itself.)
pub noinline fn layout(ctx: *block.Context, index: Index, level: *block.Midway, available: *const block.Available) Allocator.Error!void {
    const tree = ctx.tree;
    // (It was asked for this layout alone: one that says how wide the box is asks nobody.)
    defer if (tree.formulaOf(index)) |record| {
        record.is_open = false;
    };
    try prepare(ctx, index);
    if (!isFormula(tree.get(index).style)) {
        const has_blocks = try level.layoutFlow(ctx, index);
        return token(ctx, index, level, available, has_blocks);
    }
    // 3.3.1.1: first what does not stretch, then what is to be as large as that. ("If LNotToStretch is empty, perform layout with block stretch size constraint (0, 0)", and then with what that made
    // of them: three rounds.)
    var round: Round = .first;
    var it = tree.children(index);
    while (it.next()) |child| tree.showAll(child);
    while (true) {
        var child = tree.get(index).first_child;
        while (child != box_tree.none) : (child = tree.get(child).next_sibling) {
            if (tree.get(child).inFlow() and (round == .first) != waits(tree, index, child)) _ = try block.layoutBlockLevel(ctx, child, .{ .width = level.child_available.width, .height = level.child_available.height }, .shrink);
        }
        round = setTargets(ctx, index, round) orelse break;
    }
    return arrange(ctx, index, level, available);
}

/// Which children of a formula are laid out: those that do not stretch; the others to cover nothing, where there are only those; and the others.
const Round = enum { first, nothing, last };

/// Before its children are laid out, element `index` of a formula tells each operator among them what it is there. `index` may be such an operator itself, or one with something around it, in no
/// formula: nobody else says it then.
noinline fn prepare(ctx: *block.Context, index: Index) Allocator.Error!void {
    const tree = ctx.tree;
    const own = coreOf(tree, index);
    if (own) |core| if (!isInFormula(tree, index)) try give(ctx, core, index, .infix);
    if (!isFormula(tree.get(index).style)) return;
    const kind = kindOf(tree, index) orelse .row;
    // "... the first in-flow child of a grouping element, mpadded or msqrt with more than one in-flow child (ignoring all space-like children)": those are not counted, and one that stands first is the
    // first child all the same. (So it is in Chrome 159, Firefox 161 and Safari 27.3.)
    var count: usize = 0;
    var last = box_tree.none;
    const counts = isRow(kind);
    var it = tree.children(index);
    if (counts) while (it.next()) |child| if (tree.get(child).inFlow()) {
        count += @intFromBool(!isSpaceLike(tree, child));
        last = child;
    };
    var is_first = true;
    it = tree.children(index);
    while (it.next()) |child| {
        if (!tree.get(child).inFlow()) continue;
        defer is_first = false;
        const core = coreOf(tree, child) orelse continue;
        // (That one is told by what is around this one.)
        if (own == core) continue;
        // 3.2.4.2, steps 2 to 5 of "the algorithm for determining the form of an embellished operator".
        try give(ctx, core, child, if (counts and count > 1 and is_first) .prefix else if (counts and count > 1 and child == last) .postfix else if (isScripted(kind) and !is_first) .postfix else .infix);
    }
}

/// Operator `core`, which is that of `outer`, the outermost embellished one, stands in `form`: what comes of it, with the text that is in it (3.2.4.2). Both are laid out again where that is another
/// thing than it was.
fn give(ctx: *block.Context, core: Index, outer: Index, form: platform.LayoutMath.Form) Allocator.Error!void {
    const tree = ctx.tree;
    const record = tree.formulaOf(core).?;
    const facts = &record.facts;
    const style = tree.get(core).style;
    var room: [32]u8 = undefined;
    const text = textOf(ctx, core, &room);
    const own = operators.propertiesOf(text, if (facts.form == .unsaid) form else facts.form, facts.form != .unsaid);
    const em = text_metrics.Font.of(style).size;
    var now = record.operator;
    now.is_known = true;
    now.character = onlyCharacter(text);
    // "Percentage values for lspace, rspace are interpreted relative to the value read from the dictionary or to the fallback value above."
    now.lspace = style_mod.resolve(style, facts.lspace, own.lspace * em) orelse own.lspace * em;
    now.rspace = style_mod.resolve(style, facts.rspace, own.rspace * em) orelse own.rspace * em;
    now.stretchy = said(facts.stretchy, own.stretchy);
    now.symmetric = said(facts.symmetric, own.symmetric);
    now.largeop = said(facts.largeop, own.largeop);
    now.movablelimits = said(facts.movablelimits, own.movablelimits);
    // (What it is to cover is said by who stretches it, `setTargets`, and by nobody where there is none.)
    if (giverOf(tree, core, now.grows(true)) == null) now.target = .none;
    const before = &record.operator;
    const is_same = before.is_known and before.character == now.character and before.lspace == now.lspace and before.rspace == now.rspace and before.stretchy == now.stretchy and
        before.symmetric == now.symmetric and before.largeop == now.largeop and before.movablelimits == now.movablelimits and std.meta.eql(before.target, now.target);
    if (is_same) return;
    before.* = now;
    markUpTo(tree, core, outer);
}

fn said(attribute: platform.LayoutMath.Said, otherwise: bool) bool {
    return if (attribute == .unsaid) otherwise else attribute == .yes;
}

fn markUpTo(tree: *Tree, from: Index, to: Index) void {
    var at = from;
    while (true) : (at = tree.get(at).parent) {
        tree.get(at).flags.needs_layout = true;
        if (at == to) return;
    }
}

fn onlyCharacter(text: []const u8) ?u21 {
    if (text.len == 0) return null;
    var at: usize = 0;
    const character = text_metrics.decoded(text, &at);
    return if (at == text.len) character else null;
}

/// Whether box `index` stands in an element of a formula that puts it where its name says. (One that is out of the flow does not: it is a formula of its own.)
fn isInFormula(tree: *const Tree, index: Index) bool {
    const parent = tree.get(index).parent;
    return tree.get(index).inFlow() and parent != box_tree.none and isFormula(tree.get(parent).style);
}

/// Whether the children of such an element stand in a row by 3.3.1.2, which makes those as high as one another that stretch.
fn isRow(kind: platform.LayoutMath.Kind) bool {
    return switch (kind) {
        .row, .math, .padded, .square_root, .prescripts, .cell => true,
        else => false,
    };
}

fn isScripted(kind: platform.LayoutMath.Kind) bool {
    return switch (kind) {
        .sub, .super, .sub_super, .under, .over, .under_over, .multiscripts => true,
        else => false,
    };
}

fn firstInFlow(tree: *const Tree, index: Index) Index {
    var it = tree.children(index);
    while (it.next()) |child| if (tree.get(child).inFlow()) return child;
    return box_tree.none;
}

/// What box `index` is to an operator's neighbours (3.2.4.1, 3.2.5.1): space, or an embellished operator, whose core operator it is then. ("The same definitions apply for boxes in the visual
/// formatting model", so one without a box is neither.)
const Nature = union(enum) { space, core: Index, other };

fn natureOf(tree: *const Tree, index: Index) Nature {
    const record = tree.formulaOf(index) orelse return .other;
    switch (record.facts.kind) {
        .operator => return if (isFormula(tree.get(index).style)) .other else .{ .core = index },
        .space, .text => return .space,
        .sub, .super, .sub_super, .under, .over, .under_over, .multiscripts, .fraction => {
            const first = firstInFlow(tree, index);
            const own: Nature = if (first == box_tree.none) .other else natureOf(tree, first);
            return if (own == .core) own else .other;
        },
        // "The grouping elements", and an `mpadded`.
        .row, .math, .prescripts, .padded => {
            var out: Nature = .space;
            var it = tree.children(index);
            while (it.next()) |child| {
                if (!tree.get(child).inFlow()) continue;
                const own = natureOf(tree, child);
                if (own == .space) continue;
                if (own == .other or out == .core) return .other;
                out = own;
            }
            return out;
        },
        .token, .square_root, .root, .cell, .table => return .other,
    }
}

fn coreOf(tree: *const Tree, index: Index) ?Index {
    return switch (natureOf(tree, index)) {
        .core => |core| core,
        else => null,
    };
}

fn isSpaceLike(tree: *const Tree, index: Index) bool {
    return natureOf(tree, index) == .space;
}

/// Whether formula `up` is an embellished operator because `child`, which is in it, is one.
fn isOneBy(tree: *const Tree, up: Index, child: Index) bool {
    switch (kindOf(tree, up) orelse return false) {
        .sub, .super, .sub_super, .under, .over, .under_over, .multiscripts, .fraction => return firstInFlow(tree, up) == child,
        .row, .math, .prescripts, .padded => {
            var it = tree.children(up);
            while (it.next()) |other| if (other != child and tree.get(other).inFlow() and !isSpaceLike(tree, other)) return false;
            return true;
        },
        else => return false,
    }
}

/// Who says how large `core` is to be across the line, or `along` it: the highest row that it stands in with nothing but what it is the core of. Who has a constraint hands it on ("Lay out the one in-flow child
/// that is an embellished operator with the same stretch size constraint", 3.3.1.1; so do a fraction and what has scripts, with the first of their children), and every row that has none stretches
/// the operators in it. What has something over its base or under it does so along the line (3.4.2.2). Null where there is none around it.
fn giverOf(tree: *const Tree, core: Index, along: bool) ?Index {
    var found: ?Index = null;
    var at = core;
    while (isInFormula(tree, at)) {
        const up = tree.get(at).parent;
        if (stretches(tree, up, along)) found = up;
        if (!isOneBy(tree, up, at)) break;
        at = up;
    }
    return found;
}

/// Whether `child` of formula `index` is laid out behind the others, which it is to be as high as.
fn waits(tree: *const Tree, index: Index, child: Index) bool {
    const along = if (stretches(tree, index, false)) false else if (stretches(tree, index, true)) true else return false;
    const core = coreOf(tree, child) orelse return false;
    return tree.formulaOf(core).?.operator.grows(along) and giverOf(tree, core, along) == index;
}

/// Whether formula `index` has those of its children that stretch as large as the others.
fn stretches(tree: *const Tree, index: Index, along: bool) bool {
    if (!along) return isRow(kindOf(tree, index) orelse .row);
    return switch (shapeOf(tree, index)) {
        .under, .over, .under_over => true,
        else => false,
    };
}

/// What the children of formula `index` that stretch are to cover, by those that were laid out in `round`; null where that was the last one. 3.3.1.1, steps 3 and 4: "the maximum ink ascent and maximum
/// ink descent of the margin boxes of in-flow children that have been laid out in the previous step". 3.4.2.2, step 4: "the maximum inline size of the margin boxes".
noinline fn setTargets(ctx: *block.Context, index: Index, round: Round) ?Round {
    const tree = ctx.tree;
    if (round == .last) return null;
    var ink: [2]f64 = .{ 0, 0 };
    var width: f64 = 0;
    var any = false;
    var any_waits = false;
    var it = tree.children(index);
    while (it.next()) |child| {
        if (!tree.get(child).inFlow()) continue;
        const is_waiting = waits(tree, index, child);
        any_waits = any_waits or is_waiting;
        if (is_waiting and round == .first) continue;
        const part = partOf(tree, child);
        // (Where nothing but such operators stands beside one another, they are as high as the highest of them, and not as what is over one of them and under it: by the text, which has the ink of
        // the whole box, a bar with a letter over it would be as high as both together. WPT mathml/presentation-markup/scripts/stretchy-mover-3.html; docs/deviations.md.)
        const own_ink = if (round == .nothing) baseInk(tree, child) else part.ink;
        for (&ink, own_ink) |*own, its| own.* = if (any) @max(own.*, its) else its;
        width = @max(width, part.width);
        any = true;
    }
    if (!any_waits) return null;
    it = tree.children(index);
    while (it.next()) |child| if (tree.get(child).inFlow() and waits(tree, index, child)) {
        const core = coreOf(tree, child).?;
        const operator = &tree.formulaOf(core).?.operator;
        const target: Operator.Target = if (operator.grows(true)) .{ .along = width } else .{ .across = ink };
        if (std.meta.eql(operator.target, target)) continue;
        operator.target = target;
        markUpTo(tree, core, child);
    };
    return if (any) .last else .nothing;
}

/// The ink of embellished operator `index` without what is over its operator, under it or behind that: of the operator, and of the spaces that stand in a row with it.
fn baseInk(tree: *const Tree, index: Index) [2]f64 {
    var out: [2]f64 = .{ -inf, -inf };
    var at = index;
    while (isFormula(tree.get(at).style)) {
        const is_row = shapeOf(tree, at) == .row;
        var base: ?Index = null;
        var it = tree.children(at);
        while (it.next()) |child| {
            if (!tree.get(child).inFlow()) continue;
            // (Of a row it is the one child that is such an operator, and of anything else the first.)
            if (base == null and (!is_row or coreOf(tree, child) != null)) base = child else if (is_row) for (&out, partOf(tree, child).ink) |*own, its| {
                own.* = @max(own.*, its);
            };
        }
        at = base orelse break;
    }
    for (&out, partOf(tree, at).ink) |*own, its| own.* = @max(own.*, its);
    return out;
}

/// How wide the contents of formula `index` are, at the least and at the most: what its children are so wide beside one another, or one over the other.
pub noinline fn intrinsic(ctx: *block.Context, index: Index) Allocator.Error!block.Intrinsic {
    const tree = ctx.tree;
    try prepare(ctx, index);
    const scratch = try ctx.scratch.enter();
    defer scratch.leave();
    const content = try Content.of(ctx, scratch.allocator(), index);
    const widths = try scratch.allocator().alloc(block.Intrinsic, content.boxes.len);
    for (content.boxes, widths) |child, *own| own.* = try outerOf(ctx, child);
    for (content.boxes, content.parts) |child, *part| part.* = .{ .italic = try italicOf(ctx, child), .operator = operatorOf(tree, child) };
    standAlone(tree, index, content);
    if (content.shape == .square_root or content.shape == .root) content.given.sign.width = if (try rootOf(ctx, index)) |sign| sign.widest() else 0;
    var out: [2]f64 = undefined;
    for (&out, 0..) |*width, n| {
        for (content.parts, widths) |*part, own| part.width = if (n == 0) own.min else own.max;
        width.* = math_parts.compose(content.shape, content.parts, &content.given, content.spots).width;
    }
    return .{ .min = out[0], .max = out[1] };
}

/// `block.intrinsicOuter` of a part of a formula, an operator as wide as it may come to be.
fn outerOf(ctx: *block.Context, index: Index) Allocator.Error!block.Intrinsic {
    const outer = try block.intrinsicOuter(ctx, index);
    const record = ctx.tree.formulaOf(index) orelse return outer;
    return if (record.facts.kind == .operator) outer.with(try wider(ctx, index)) else outer;
}

/// The children of a formula that are in its flow, in the scratch of who asks.
const Content = struct {
    shape: Shape,
    boxes: []Index,
    parts: []Part,
    spots: []math_parts.Spot,
    lengths: Lengths,
    given: math_parts.Given,

    fn of(ctx: *block.Context, scratch: Allocator, index: Index) Allocator.Error!*Content {
        const tree = ctx.tree;
        const style = tree.get(index).style;
        var boxes: std.ArrayList(Index) = .empty;
        var it = tree.children(index);
        while (it.next()) |child| if (tree.get(child).inFlow()) try boxes.append(scratch, child);
        const out = try scratch.create(Content);
        const facts: platform.LayoutMath = if (tree.formulaOf(index)) |record| record.facts else .{};
        out.* = .{
            .shape = shapeOf(tree, index),
            .boxes = boxes.items,
            .parts = try scratch.alloc(Part, boxes.items.len),
            .spots = try scratch.alloc(math_parts.Spot, boxes.items.len),
            .lengths = undefined,
            .given = .{
                .lengths = &out.lengths,
                .is_compact = style.math_compact,
                .is_cramped = style.math_cramped,
                .adds_space = facts.kind == .math or coreOf(tree, index) == null,
                .accent = facts.accent,
                .accent_under = facts.accent_under,
            },
        };
        // (A row asks no font.)
        out.lengths = if (out.shape == .row) .{ .em = 0, .x_height = 0 } else try (try (try tree.formulasHere(ctx.allocator)).fontsFor(ctx)).lengthsOf(style);
        if (out.shape == .fraction) {
            // 3.3.2: "A percentage is interpreted relative to that default value. A negative value is interpreted as 0."
            const usual = out.lengths.of(.fractionRuleThickness);
            out.given.line_thickness = @max(0, style_mod.resolve(style, facts.line_thickness, usual) orelse usual);
        }
        if (out.shape == .multiscripts) for (boxes.items, 0..) |child, i| if (kindOf(tree, child) == .prescripts) {
            out.given.prescripts = i;
        };
        return out;
    }
};

fn kindOf(tree: *const Tree, index: Index) ?platform.LayoutMath.Kind {
    return if (tree.formulaOf(index)) |record| record.facts.kind else null;
}

/// How formula `index` has its children: "If the <mfrac> element has less or more than two in-flow children, its layout algorithm is the same as the mrow element" (3.3.2), and so of all others.
fn shapeOf(tree: *const Tree, index: Index) Shape {
    const kind = kindOf(tree, index) orelse return .row;
    switch (kind) {
        .row, .math, .padded, .space, .text, .token, .operator, .prescripts, .cell, .table => return .row,
        .square_root => return .square_root,
        else => {},
    }
    var count: usize = 0;
    var first = box_tree.none;
    // Of an `mmultiscripts`: how many children are before the `mprescripts`.
    var before: ?usize = null;
    var it = tree.children(index);
    while (it.next()) |child| {
        if (!tree.get(child).inFlow()) continue;
        if (count == 0) first = child;
        if (kindOf(tree, child) == .prescripts) {
            if (kind == .multiscripts and (before != null or count == 0)) return .row;
            before = count;
        }
        count += 1;
    }
    if (kind == .multiscripts) {
        // 3.4.3: a base, an even number of scripts, and then perhaps an `mprescripts` and an even number of others.
        const own = before orelse count;
        return if (own % 2 == 1 and (before == null or (count - own) % 2 == 1)) .multiscripts else .row;
    }
    const has_three = kind == .sub_super or kind == .under_over;
    if (count != if (has_three) @as(usize, 3) else 2) return .row;
    // 3.4.2.1: "have a computed math-style property equal to compact and their base is an embellished operator with the movablelimits property".
    const moves = tree.get(index).style.math_compact and (if (coreOf(tree, first)) |core| tree.formulaOf(core).?.operator.movablelimits else false);
    return switch (kind) {
        .fraction => .fraction,
        .root => .root,
        .sub => .sub,
        .super => .super,
        .sub_super => .sub_super,
        .under => if (moves) .sub else .under,
        .over => if (moves) .super else .over,
        .under_over => if (moves) .sub_super else .under_over,
        else => .row,
    };
}

/// The root sign of `index` with what it grows with; null without a font that has one.
fn rootOf(ctx: *block.Context, index: Index) Allocator.Error!?Growing {
    const style = ctx.tree.get(index).style;
    const fonts = try (try ctx.tree.formulasHere(ctx.allocator)).fontsFor(ctx);
    return fonts.growing(style, (try fonts.covers(style, root_text)).one, root_sign, .block);
}

const root_sign = 0x221A;
const root_text = "\u{221A}";

/// By how much operator `index` may be wider than its text, whatever it will be stretched to: "the preferred inline size of a glyph stretched along the block axis" (3.2.4.3, steps 2 and 3).
fn wider(ctx: *block.Context, index: Index) Allocator.Error!f64 {
    const tree = ctx.tree;
    const style = tree.get(index).style;
    const operator = &tree.formulaOf(index).?.operator;
    const character = operator.character orelse return 0;
    if (!operator.grows(false) and !isLarge(operator, style) or style.width.kind != .auto) return 0;
    const text = box_tree.shownOf(tree, ctx.reader, onlyText(tree, index) orelse return 0).shown;
    const fonts = try (try tree.formulasHere(ctx.allocator)).fontsFor(ctx);
    const growing = try fonts.growing(style, (try fonts.covers(style, text)).one, character, .block) orelse return 0;
    return growing.widest() - (try block.intrinsicContent(ctx, index)).max;
}

fn isLarge(operator: *const Operator, style: *const LayoutStyle) bool {
    return operator.largeop and !style.math_compact;
}

/// `Record.italic` of box `index` by its letters alone, whether it was laid out or not.
fn italicOf(ctx: *block.Context, index: Index) Allocator.Error!f64 {
    const tree = ctx.tree;
    var at = index;
    while (true) {
        const record = tree.formulaOf(at) orelse return 0;
        const box = tree.get(at);
        if (!isFormula(box.style)) break;
        // "The italic correction of the math content is set to the italic correction of the last in-flow child" (3.3.1.2).
        if (record.facts.kind == .space or record.facts.kind == .padded or shapeOf(tree, at) != .row) return 0;
        var last = box_tree.none;
        var it = tree.children(at);
        while (it.next()) |child| if (tree.get(child).inFlow()) {
            last = child;
        };
        if (last == box_tree.none) return 0;
        at = last;
    }
    const text = onlyText(tree, at) orelse return 0;
    const fonts = try (try tree.formulasHere(ctx.allocator)).fontsFor(ctx);
    const covered = try fonts.covers(tree.get(text).style, box_tree.shownOf(tree, ctx.reader, text).shown);
    return leansOver(tree.get(at), &(covered.one orelse return 0));
}

/// "The text content" of operator `index` (3.2.4.2), without the white space around it, where nothing but texts is in it; else none. One that `room` is too small for is in no dictionary.
fn textOf(ctx: *const block.Context, index: Index, room: []u8) []const u8 {
    const tree = ctx.tree;
    var len: usize = 0;
    var it = tree.children(index);
    while (it.next()) |child| {
        const box = tree.get(child);
        if (!box.inFlow()) continue;
        if (box.kind != .text) return "";
        const own = box_tree.shownOf(tree, ctx.reader, child).shown;
        if (own.len > room.len - len) return "";
        @memcpy(room[len..][0..own.len], own);
        len += own.len;
    }
    return std.mem.trim(u8, room[0..len], " \t\n\r\x0c");
}

/// The text in token `index`, where that is all that is in it.
fn onlyText(tree: *const Tree, index: Index) ?Index {
    var found: ?Index = null;
    var it = tree.children(index);
    while (it.next()) |child| {
        const box = tree.get(child);
        if (!box.inFlow()) continue;
        if (box.kind != .text or found != null) return null;
        found = child;
    }
    return found;
}

/// How far `one`, the only letter in token `box`, goes over the end of its margin box. "If the text content is made of a single glyph and this glyph has an entry in the
/// MathItalicsCorrectionInfo table then the specified value is used as the italic correction" (3.2.1.1).
///
/// 3.1.2 has it "increased by" the padding, the border and the margin at the end of the box. What the text adds the correction to is the margin box, so the letter would be farther from
/// the next one the more room there is between the two already. It is less by them here, and never less than nothing (docs/deviations.md; Chrome 159 has none in a row).
fn leansOver(box: *const Box, one: *const text_writer.Writer.Covered.One) f64 {
    const math = one.math() orelse return 0;
    const own = (math.italicCorrection(one.id) orelse return 0) * one.size / one.file.units_per_em;
    const style = box.style;
    const side: usize = if (style.direction == .rtl) left else right;
    return @max(0, own - style_mod.paddings(style, 0)[side] - style.border[side] - (style_mod.margins(style, 0)[side] orelse 0));
}

/// A formula that is nothing but an operator with something over it or under it has none of the dictionary's spaces around that: they are between an operator and what it stands
/// between, as in TeX, and the sentence that such a formula stands in has its own. What the attributes ask for stays. (By 3.3.1.2, steps 4.2 and 4.6, a `<math>` adds them whatever there is.
/// Firefox 162 adds none to any lone operator, Chrome 159 and Safari 27.3 add them to each. A bare one keeps them here, and one
/// with a script behind it, which the tests of `form` and of embellished operators go by: docs/deviations.md.)
fn standAlone(tree: *const Tree, index: Index, content: *const Content) void {
    if (content.boxes.len != 1 or kindOf(tree, index) != .math) return;
    const part = &content.parts[0];
    if (part.operator == null) return;
    const core = coreOf(tree, content.boxes[0]).?;
    var around = core;
    const has_limits = while (around != content.boxes[0]) {
        around = tree.get(around).parent;
        switch (shapeOf(tree, around)) {
            .under, .over, .under_over => break true,
            else => {},
        }
    } else false;
    if (!has_limits) return;
    const facts = &tree.formulaOf(core).?.facts;
    if (facts.lspace.kind == .auto) part.operator.?.lspace = 0;
    if (facts.rspace.kind == .auto) part.operator.?.rspace = 0;
}

fn operatorOf(tree: *const Tree, index: Index) ?Part.Operator {
    const own = &tree.formulaOf(coreOf(tree, index) orelse return null).?.operator;
    return .{ .lspace = own.lspace, .rspace = own.rspace, .largeop = own.largeop, .stretches_along = own.grows(true) };
}

/// Box `index` in a formula as it was laid out.
fn partOf(tree: *const Tree, index: Index) Part {
    const box = tree.get(index);
    // (A box without a baseline stands on it: CSS Inline 3 4.2.1 synthesizes the alphabetic one "from the ... border box's line-under edge" for what is inline, and 3.1.1 has none.)
    const base = box.baselineOrNull() orelse box.height;
    const own: [2]f64 = .{ base, box.height - base };
    const record = tree.formulaOf(index);
    const line: [2]f64 = .{ own[0] + box.margin[top], own[1] + box.margin[bottom] };
    // (A table says nothing of its letters: what stands beside it is as large as it is.)
    var ink = if (record) |known| (if (known.facts.kind == .table) own else known.ink) else own;
    // (A margin over it is room that is asked for there, as a border is, and so the room before a script, a bar or a sign: 3.1.2 says nothing of the ink of a margin box. So it is in Chrome 159,
    // Firefox 161 and Safari 27.3, and in WPT mathml/relations/css-styling/padding-border-margin/margin-003.html.)
    if (box.margin[top] != 0) ink[0] = line[0];
    if (box.margin[bottom] != 0) ink[1] = line[1];
    return .{
        .width = box.width + box.margin[left] + box.margin[right],
        .line = line,
        .ink = ink,
        .italic = if (record) |known| known.italic else 0,
        .operator = operatorOf(tree, index),
    };
}

/// The children of formula `index`, which are laid out, in their places, and what that makes of the box.
noinline fn arrange(ctx: *block.Context, index: Index, level: *block.Midway, available: *const block.Available) Allocator.Error!void {
    const tree = ctx.tree;
    const scratch = try ctx.scratch.enter();
    defer scratch.leave();
    const content = try Content.of(ctx, scratch.allocator(), index);
    for (content.boxes, content.parts) |child, *part| part.* = partOf(tree, child);
    standAlone(tree, index, content);
    const box = tree.get(index);
    const style = box.style;
    const record = tree.formulaOf(index);
    const facts: platform.LayoutMath = if (record) |known| known.facts else .{};
    if (content.shape == .square_root or content.shape == .root) {
        // 3.3.3.1: the sign is as large as what is drawn of the base.
        const base = math_parts.compose(.row, if (content.shape == .root) content.parts[0..1] else content.parts, &content.given, content.spots);
        const sign: ?Sign = if (try rootOf(ctx, index)) |growing| try growing.to(ctx.allocator, root_sign, math_parts.rootSize(base.ink, &content.given)) else null;
        record.?.setSign(ctx.allocator, sign);
        if (sign) |own| content.given.sign = .{ .width = own.width, .ink = own.ink };
    } else if (facts.kind != .operator) if (record) |known| known.setSign(ctx.allocator, null);
    const inner = math_parts.compose(content.shape, content.parts, &content.given, content.spots);
    var out = inner;
    var along: f64 = 0;
    var raised: f64 = 0;
    switch (facts.kind) {
        // 3.2.5: "The line-ascent of the math content is equal to the requested line-ascent", and its two sizes are its style's.
        .space => {
            const above = @max(0, lengthOf(style, &facts.height) orelse 0);
            out = .{ .line = .{ above, @max(0, (level.specified_height orelse above) - above) } };
            out.ink = out.line;
        },
        .padded => {
            // 3.3.6.1. (Of the depth the text says "the inner line-ascent" where nobody asks for one: the descent is meant, as the figure has it.)
            if (lengthOf(style, &facts.height)) |own| out.line[0] = @max(0, own);
            if (lengthOf(style, &facts.depth)) |own| out.line[1] = @max(0, own);
            along = @max(0, lengthOf(style, &facts.lspace) orelse 0);
            raised = lengthOf(style, &facts.voffset) orelse 0;
            out.ink = out.line;
            out.italic = 0;
        },
        else => {},
    }
    const border = box.border();
    const frame = box.padding[left] + box.padding[right] + border[left] + border[right];
    if (record) |known| if (known.is_open) {
        box.width = frame + block.within(style, @max(0, out.width), available.width, style_mod.sizingExtra(style, box.padding, border, true), null, inf);
    };
    const width = box.width - frame;
    along += aside(style, &facts, content.shape, width - inner.width);
    const room: Room = .{ .width = width, .from_right = style.direction == .rtl, .baseline = out.line[0] };
    for (content.boxes, content.parts, content.spots) |child, *part, spot| {
        const own = tree.get(child);
        own.x = room.at(along + spot.along, part.width) + own.margin[left];
        own.y = room.baseline - raised - spot.raised - part.line[0] + own.margin[top];
    }
    if (record) |known| {
        known.bar = if (inner.bar) |bar| .{
            // (3.3.2.1: "The inline size of the fraction bar is the inline size of the content box".)
            .x = if (content.shape == .fraction) 0 else room.at(along + bar.along, bar.width),
            .y = room.baseline - bar.raised - bar.thickness / 2,
            .width = if (content.shape == .fraction) @max(0, width) else bar.width,
            .height = bar.thickness,
        } else null;
        known.sign_at = .{ .x = room.at(along + inner.sign.along, content.given.sign.width), .y = room.baseline - inner.sign.raised };
    }
    // 3.1.2 step 2.4. What nobody lays out stands at the corner that the contents begin at.
    var it = tree.children(index);
    while (it.next()) |child| if (tree.get(child).out_of_flow.isPositioned()) {
        try block.recordStatic(ctx, child, .{ .origin_box = index, .x = if (room.from_right) width else 0, .y = 0, .x_edge = if (room.from_right) .last else .first });
    };
    came(ctx, index, level, available, &out);
}

/// The content box of a formula: where its lines begin, and where its baseline is from the top.
const Room = struct {
    width: f64,
    from_right: bool,
    baseline: f64,

    /// From the left side, for what is `width` wide and begins `along` from where the lines do.
    fn at(self: *const Room, along: f64, width: f64) f64 {
        return if (self.from_right) self.width - along - width else along;
    }
};

/// How far the contents of a formula stand from where its content box begins, of which they leave `free`. "If the computed display property is equal to block math then that math content box
/// is rendered horizontally centered within the content box" (2.1.1), and the row of an `mtd` is aligned as its text is (the style sheet's `text-align: center`). Of a fraction and of what has limits "the
/// middles of these edges are at the same position" (3.3.2.1, 3.4.2.3).
fn aside(style: *const LayoutStyle, facts: *const platform.LayoutMath, shape: Shape, free: f64) f64 {
    switch (shape) {
        .fraction, .under, .over, .under_over => return free / 2,
        else => if (free <= 0) return 0,
    }
    switch (facts.kind) {
        .math => return if (style.display.outer == .block) free / 2 else 0,
        .cell => {},
        else => return 0,
    }
    const is_rtl = style.direction == .rtl;
    return switch (style.text_align) {
        .center => free / 2,
        .end => free,
        .left => if (is_rtl) free else 0,
        .right => if (is_rtl) 0 else free,
        else => 0,
    };
}

/// 3.5.1: "The center of the table is aligned with the math axis." Where the baseline of `mtable` `index` is, which is laid out, from the top of its border box.
pub noinline fn baselineOfTable(ctx: *block.Context, index: Index, height: f64) Allocator.Error!f64 {
    const fonts = try (try ctx.tree.formulasHere(ctx.allocator)).fontsFor(ctx);
    return height / 2 + (try fonts.lengthsOf(ctx.tree.get(index).style)).of(.axisHeight);
}

/// A length of an attribute. (A percentage is none: 3.2.5, 3.3.6.1.)
fn lengthOf(style: *const LayoutStyle, length: *const platform.LayoutLength) ?f64 {
    if (length.kind != .length) return null;
    return style_mod.resolve(style, length.*, null);
}

/// Box `index` has `out` in its content box: what `level` ends with, and what the formula around it asks.
fn came(ctx: *block.Context, index: Index, level: *block.Midway, available: *const block.Available, out: *const Extent) void {
    const tree = ctx.tree;
    const box = tree.get(index);
    level.flow = .{ .end = @max(0, out.line[0] + out.line[1]), .trailing = .of(0), .collapses_through = false, .baseline = out.line[0] };
    level.content_height = level.flow.end;
    const record = tree.formulaOf(index) orelse return;
    record.ink = out.ink;
    record.italic = out.italic;
    record.is_space = isSpaceLike(tree, index);
    record.core = if (coreOf(tree, index)) |core| says(ctx, core) else 0;
    // 3.1.2: "if the line-over border is positive then the ink-over baseline is set to the line-over edge of the border box", and so under it.
    const border = box.border();
    if (border[top] > 0) record.ink[0] = out.line[0] + box.padding[top] + border[top];
    if (border[bottom] > 0) record.ink[1] = level.usedHeight(ctx, index, available, level.flow.end) - out.line[0] + box.padding[bottom] + border[bottom];
}

/// What operator `core` says of itself to what is around it, as one number: its text, its attributes, and how large its font is.
fn says(ctx: *const block.Context, core: Index) u64 {
    const tree = ctx.tree;
    const facts = tree.formulaOf(core).?.facts;
    var hash: std.hash.Wyhash = .init(1);
    var room: [32]u8 = undefined;
    hash.update(textOf(ctx, core, &room));
    hash.update(std.mem.asBytes(&[_]f64{ tree.get(core).style.font_size, facts.lspace.px, facts.lspace.percent, facts.rspace.px, facts.rspace.percent, facts.min_size.px, facts.min_size.percent, facts.max_size.px, facts.max_size.percent }));
    hash.update(&.{ @backingInt(facts.form), @backingInt(facts.stretchy), @backingInt(facts.symmetric), @backingInt(facts.largeop), @backingInt(facts.movablelimits), @backingInt(facts.lspace.kind), @backingInt(facts.rspace.kind), @backingInt(facts.min_size.kind), @backingInt(facts.max_size.kind), @intFromBool(tree.get(core).style.math_compact) });
    return hash.final() | 1;
}

/// The sign that operator `index`, whose text covers `covered`, is drawn as, where it is made larger (3.2.4.3, steps 2 and 3); null for one that is its text.
fn signFor(ctx: *block.Context, fonts: *Fonts, index: Index, covered: ?text_writer.Writer.Covered.One) Allocator.Error!?Sign {
    const tree = ctx.tree;
    const style = tree.get(index).style;
    const record = tree.formulaOf(index).?;
    const operator = &record.operator;
    // 1.
    const character = operator.character orelse return null;
    const allocator = ctx.allocator;
    // 2.
    switch (operator.target) {
        .along => |target| if (operator.grows(true)) {
            const growing = try fonts.growing(style, covered, character, .inline_) orelse return null;
            return try growing.to(allocator, character, target);
        },
        .across => |target| if (operator.grows(false)) {
            // 2.1.
            const growing = try fonts.growing(style, covered, character, .block) orelse return null;
            const axis = (try fonts.lengthsOf(style)).of(.axisHeight);
            // 2.4.
            const ink = target;
            const reach = @max(ink[0] - axis, ink[1] + axis);
            var to: [2]f64 = if (operator.symmetric) .{ reach + axis, reach - axis } else ink;
            // 2.5.
            const height = try growing.height();
            const least = @max(0, style_mod.resolve(style, record.facts.min_size, height) orelse height);
            const most = @max(least, style_mod.resolve(style, record.facts.max_size, height) orelse inf);
            const size = to[0] + to[1];
            if (size <= 0) {
                to[0] = least / 2 + axis;
                to[1] = least - to[0];
            } else if (size < least or size > most) {
                const held = if (size < least) least else most;
                to[0] = @max(0, (to[0] - axis) * held / size + axis);
                to[1] = held - to[0];
            }
            // 2.6.
            var sign = try growing.to(allocator, character, to[0] + to[1]);
            sign.centre((to[0] - to[1]) / 2);
            return sign;
        },
        .none => {},
    }
    // 3.
    if (!isLarge(operator, style)) return null;
    const growing = try fonts.growing(style, covered, character, .block) orelse return null;
    var sign = try growing.to(allocator, character, growing.length(.displayOperatorMinHeight));
    if (operator.symmetric) sign.centre((try fonts.lengthsOf(style)).of(.axisHeight));
    return sign;
}

/// The sign that is drawn in the place of text `index`, if there is one.
pub fn signOf(tree: *const Tree, index: Index) ?*const Sign {
    const record = tree.formulaOf(tree.get(index).parent) orelse return null;
    return if (record.operator.sign) |*sign| sign else null;
}

/// 3.2.1.1: token `index`, whose contents are laid out as those of any other block, is as high as what is drawn of them.
noinline fn token(ctx: *block.Context, index: Index, level: *block.Midway, available: *const block.Available, has_blocks: bool) Allocator.Error!void {
    const tree = ctx.tree;
    const box = tree.get(index);
    const before = box.baselineOrNull();
    if (tree.formulaOf(index)) |record| record.setSign(ctx.allocator, null);
    // (One with a block in it, or a line that is broken by one, is as high as those.)
    if (has_blocks or level.lines_end != null or before == null) {
        const line: [2]f64 = if (before) |own| .{ own - box.border()[top] - box.padding[top], level.content_height - (own - box.border()[top] - box.padding[top]) } else .{ level.content_height, 0 };
        try tree.setContentShift(ctx.allocator, index, 0);
        return came(ctx, index, level, available, &.{ .line = line, .ink = line });
    }
    const baseline = before.? - box.border()[top] - box.padding[top];
    const fonts = try (try tree.formulasHere(ctx.allocator)).fontsFor(ctx);
    var drawn: Drawn = .{ .fonts = fonts };
    try drawn.look(ctx, index);
    if (tree.formulaOf(index)) |record| if (record.facts.kind == .operator and drawn.texts == 1) if (onlyText(tree, index)) |only| if (try signFor(ctx, fonts, index, drawn.one)) |made| {
        var sign = made;
        // (The text stays where it is, for who selects it.)
        const rect = tree.fragments.items[tree.get(only).fragment_start];
        sign.from_text = .{ -rect.x, sign.ink[0] - rect.y - tree.metricsOf(only).ascent };
        record.setSign(ctx.allocator, sign);
        try tree.setContentShift(ctx.allocator, index, 0);
        if (record.is_open) {
            const border = box.border();
            box.width = box.padding[left] + box.padding[right] + border[left] + border[right] + block.within(box.style, sign.width, available.width, style_mod.sizingExtra(box.style, box.padding, border, true), null, inf);
        }
        return came(ctx, index, level, available, &.{ .line = sign.ink, .ink = sign.ink, .italic = sign.italic });
    };
    // (Of nothing but spaces: it is as wide as they are, and no higher than a line on which nothing stands.)
    const line: [2]f64 = if (drawn.lowest < drawn.highest) .{ 0, 0 } else .{ baseline - drawn.highest, drawn.lowest - baseline };
    // The text stands where its box begins, whatever a line of it would leave over the letters.
    try tree.setContentShift(ctx.allocator, index, line[0] - baseline);
    const italic = if (drawn.texts == 1 and !drawn.has_more) if (drawn.one) |*one| leansOver(box, one) else 0 else 0;
    came(ctx, index, level, available, &.{ .line = line, .ink = line, .italic = italic });
}

/// What is drawn on the lines of a token, from the top of its content box.
const Drawn = struct {
    fonts: *Fonts,
    highest: f64 = inf,
    lowest: f64 = -inf,
    texts: usize = 0,
    /// There is something else than text in it.
    has_more: bool = false,
    one: ?text_writer.Writer.Covered.One = null,

    fn look(self: *Drawn, ctx: *const block.Context, index: Index) Allocator.Error!void {
        const tree = ctx.tree;
        var it = tree.children(index);
        while (it.next()) |child| {
            const box = tree.get(child);
            if (!box.inFlow()) continue;
            switch (box.kind) {
                .text => {
                    if (box.fragment_count == 0) continue;
                    const covered = try self.fonts.covers(box.style, box_tree.shownOf(tree, ctx.reader, child).shown);
                    self.texts += 1;
                    self.one = covered.one;
                    const ascent = tree.metricsOf(child).ascent;
                    // (Which of its letters are on which of several lines nobody asks: each is as high as all of them together.)
                    if (covered.over) |over| for (tree.fragments.items[box.fragment_start..][0..box.fragment_count]) |*rect| {
                        self.highest = @min(self.highest, rect.y + ascent - over);
                        self.lowest = @max(self.lowest, rect.y + ascent + covered.under);
                    };
                },
                .inline_box => try self.look(ctx, child),
                .line_break => self.has_more = true,
                .atomic_inline, .block, .anonymous_block => {
                    self.has_more = true;
                    self.highest = @min(self.highest, box.y);
                    self.lowest = @max(self.lowest, box.y + box.height);
                },
            }
        }
    }
};

/// What `index` says to the formula that it is in, as one number: 0 for one that is no element of a formula. (A box that is laid out again is asked before and after, and a page without a formula
/// has no more to do for it than this: no record is on the stack for one.)
pub fn answersOf(tree: *const Tree, index: Index) u64 {
    return if (tree.formulas == null) 0 else answersIn(tree, index);
}

noinline fn answersIn(tree: *const Tree, index: Index) u64 {
    return (tree.formulaOf(index) orelse return 0).answers();
}
