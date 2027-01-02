//! Box generation: the flat tree, read through the LayoutSource, to boxes
//! (CSS Display 4 sections 2, 2.5 and 2.7; CSS 2 9.2.1.1 and 9.2.2.1) - and
//! the box tree kept across layouts, updated in place (GitHub #547).
//!
//! - `display: none` generates no box for the element or its descendants;
//!   `display: contents` none for the element, its children taking its
//!   place (Display 4 2.5).
//! - A block-level element generates a block box; an inline-level one an
//!   inline box (its children continue the inline formatting context), or
//!   an atomic inline when its inner display is not flow (inline-block and
//!   the like) or it is replaced (Display 4 2.1, 2.4).
//! - A block container whose children mix block-level and inline-level
//!   boxes wraps each run of inline-level boxes in an anonymous block box
//!   (CSS 2 9.2.1.1). A run of nothing but collapsible white space
//!   generates nothing: its line boxes would be zero-height (CSS 2 9.4.2,
//!   CSS Text 3 4.1.1).
//! - An inline box that contains a block-level box (block-in-inline,
//!   CSS 2 9.2.1.1's example) stays one: the block stands among the lines
//!   that the inline box is on, one of its own (inline.zig), as in Blink
//!   LayoutNG. The inline box is not split, nor are blocks made around the
//!   lines.
//! - ::before and ::after are the boxes Crane hands as children (CSS
//!   Pseudo 4); their text is their `content`, and a picture in that a box of
//!   nobody's between two texts (`Builder.write`). ::marker boxes of inside
//!   markers join the inline content; an outside marker takes no room beside
//!   the text and has no box, but makes the first line of its item as high as
//!   it is (`Tree.markers`).
//! - HTML's rendering section (HTML 15.4, 15.5): replaced elements
//!   (img, video, canvas, iframe, embed, object, input, textarea, select,
//!   svg, audio with controls, meter, progress) are atomic and their
//!   children generate nothing; <br> is a forced line break.
//! - Out of flow: absolutely positioned and floated boxes are blockified by
//!   CSS already (computed display); they are laid out apart from the flow
//!   (block.zig).
//! - The parts of a table stand in one another as they have to, with boxes of
//!   nobody around what does not (CSS Tables 3 2.2; `fixupTable`, `wrapParts`):
//!   a cell around what is none in a row, a group or a table, and a table around
//!   the parts of one that are in something else. APPROXIMATION of the text, which
//!   no geometry shows: cells right in a table or a group are in no row's box, and
//!   rows right in a table in no group's (table.zig has a row and a group for them).
//! - A flex container's children are its items, block-level each (their
//!   computed display says so already): an element, floated or not (CSS
//!   Flexbox 1 3), and each run of text, in an anonymous block, but one of
//!   white space alone (4).
//!
//! KEPT ACROSS LAYOUTS (GitHub #547, incremental relayout). A box's position
//! is relative to its FRAME - the content box of its nearest ancestor that
//! is not inline-level flow content (an inline box, a text run or a <br>):
//! its block container, or for a box in line boxes the block container of
//! the inline formatting context - and absolute positions are resolved on
//! read (`absolute`), so a box that moves moves its subtree with it and a
//! relayout touches only what changed. Blink's LayoutNG keeps fragments
//! offset from their parent the same way (PhysicalFragmentLink.offset);
//! WebKit's LayoutBox::location is relative to its containing block; Gecko's
//! nsIFrame::GetPosition to its parent frame. The boxes are slots in one
//! list whose freed slots are reused (`free`); a node's box is found by its
//! id (`by_node`, node_table.zig: no tombstones as nodes come and go); each
//! distinct computed style is kept once, counted (`styles`); text is read
//! from the source when laid out, never copied.

const std = @import("std");
const dropping = @import("dropping");
const anchors_mod = @import("anchors.zig");
const hot = @import("invariant").hot;
const platform = @import("platform");
const source_mod = @import("source.zig");
const replaced_mod = @import("replaced.zig");
const text_metrics = @import("text_metrics.zig");
const block_layout = @import("block.zig");
const inline_layout = @import("inline.zig");
const gaps_mod = @import("gaps.zig");
const ruby = @import("ruby.zig");
const first_letter = @import("first_letter.zig");
const first_line = @import("first_line.zig");
const grid_mod = @import("grid.zig");
const subgrid_mod = @import("subgrid.zig");
const columns_mod = @import("columns.zig");
const sheets_mod = @import("sheets.zig");
const Sheets = sheets_mod.Sheets;
const Few = @import("few.zig").Few;
const NodeTableWith = @import("node_table.zig").NodeTableWith;
const date_fields = replaced_mod.date_fields;
const style_mod = @import("style.zig");
const moved_mod = @import("moved.zig");
const foreign = @import("foreign.zig");
const math = @import("math.zig");
const text_writer = @import("text_writer.zig");
const turn_mod = @import("turn.zig");
pub const Turn = turn_mod.Turn;
const builtin = @import("builtin");

const LayoutNode = platform.LayoutNode;
const LayoutStyle = platform.LayoutStyle;
const Allocator = std.mem.Allocator;

pub const Index = u32;
pub const none: Index = std.math.maxInt(Index);

const top = style_mod.top;
const right = style_mod.right;
const bottom = style_mod.bottom;
const left = style_mod.left;

pub const Kind = enum(u8) {
    /// A block-level box: a block container, or a replaced block.
    block,
    /// An anonymous block box around a run of inline-level boxes.
    anonymous_block,
    /// A non-atomic inline box (a span); its children are in its line boxes.
    inline_box,
    /// An atomic inline-level box: inline-block and its kin, or replaced.
    atomic_inline,
    /// A run of text: a Text node, or a pseudo-element's generated text.
    text,
    /// <br>: a forced line break (HTML 15.3.6).
    line_break,
};

/// What HTML's rendering section makes of a replaced element (HTML 15.4,
/// 15.5) - replaced.zig sizes each.
pub const Replaced = enum(u8) {
    no,
    image,
    video,
    canvas,
    iframe,
    /// A `<frame>` in a frameset.
    frame,
    embed,
    object,
    svg,
    audio,
    text_input,
    /// A field for a date, a month, a week or a time.
    date_input,
    checkbox,
    radio,
    range,
    color,
    file,
    image_input,
    textarea,
    select,
    meter,
    progress,

    /// Whether it is a field or another control: laid out as a replaced element is, by a size
    /// of its own, but none (HTML 15.5). So what is `normal` of the alignment of its box is as
    /// of any other element, in every browser.
    pub fn isControl(self: Replaced) bool {
        return switch (self) {
            .text_input, .date_input, .checkbox, .radio, .range, .color, .file, .textarea, .select, .meter, .progress => true,
            .no, .image, .video, .canvas, .iframe, .frame, .embed, .object, .svg, .audio, .image_input => false,
        };
    }
};

/// `fixed_held`: `position: fixed` in a box that holds it (`Box.
/// holdsFixed`), its containing block; `fixed`: the viewport's.
pub const OutOfFlow = enum(u8) {
    no,
    float_left,
    float_right,
    /// The rendered legend of a fieldset (HTML 15.3.12), which stands on the border of the box that it is in and in none of its contents (`Tree.legendOf`).
    legend,
    // The positioned ones stand last: one comparison says it is one.
    absolute,
    fixed,
    fixed_held,
    /// In the top layer, `position: absolute`: its containing block is the
    /// initial one (CSS Position 4 3.1), whatever is around it.
    page,

    /// Absolutely positioned (CSS 2 9.6), a fixed box too.
    pub fn isPositioned(self: OutOfFlow) bool {
        return @backingInt(self) >= @backingInt(OutOfFlow.absolute);
    }

    pub fn isFloat(self: OutOfFlow) bool {
        return self == .float_left or self == .float_right;
    }

    /// Whether it has no part in how the contents of the box that it is in are laid out, not as a float has: it is positioned, or a legend.
    pub fn isApart(self: OutOfFlow) bool {
        return @backingInt(self) >= @backingInt(OutOfFlow.legend);
    }
};

/// Margins collapsing at a box's edge (CSS 2 8.3.1): the largest positive
/// and the most negative adjoining margins (block.zig).
pub const Strut = struct {
    positive: f64 = 0,
    negative: f64 = 0,

    pub fn of(margin: f64) Strut {
        return if (margin >= 0) .{ .positive = margin } else .{ .negative = margin };
    }

    pub fn join(self: Strut, other: Strut) Strut {
        // (No margin is NaN, for which `@max` and `@min` look: four instructions more for each of a thousand siblings, four times.)
        return .{ .positive = if (self.positive > other.positive) self.positive else other.positive, .negative = if (self.negative < other.negative) self.negative else other.negative };
    }

    /// The collapsed margin (8.3.1): the largest positive less the most
    /// negative's absolute value.
    pub fn sum(self: Strut) f64 {
        return self.positive + self.negative;
    }
};

/// What a block-level box's layout tells its parent besides its size.
pub const Result = struct {
    /// Margins collapsing at the box's top and bottom edges.
    top: Strut = .{},
    bottom: Strut = .{},
    /// Top and bottom adjoin: the box collapses through (8.3.1).
    collapses_through: bool = false,
};

pub const WidthMode = enum(u1) {
    /// In-flow block-level: auto fills the containing block (10.3.3).
    normal,
    /// Floats, atomic inlines and absolutely positioned boxes: auto is
    /// shrink-to-fit (10.3.5, 10.3.7, 10.3.9).
    shrink,
};

/// What a box was last laid out in, and what that gave its parent: a box
/// whose subtree did not change, laid out in the same again, keeps it (the
/// layout cache: Blink LayoutNG's cached LayoutResult, reused when the
/// constraint space is equal; WebKit's needsLayout bits; Gecko's
/// NS_FRAME_IS_DIRTY - each lays out again only what changed or what is
/// offered something else).
pub const Cache = struct {
    width: f64 = 0,
    /// NaN: none (an auto height's basis; Quirks Mode 3.5's walk stopped).
    height: f64 = std.math.nan(f64),
    quirk_height: f64 = std.math.nan(f64),
    /// Its Result's margins (`collapses_through` is a flag: a Box is 240
    /// bytes with it there, 248 here).
    top: Strut = .{},
    bottom: Strut = .{},
};

/// How far down the content of a box goes in the flow, from its content box's
/// top: all of it, the margins that end it too, and its last line, which none
/// of the blocks in its inline boxes is.
pub const ContentEnd = struct {
    all: f64,
    lines: f64,
    /// It is a line-clamp container that cuts off some: that is what it can be
    /// scrolled to, the last margin with it, whether it scrolls or not.
    cut: bool = false,
};

pub const Flags = packed struct(u16) {
    /// Laid out at least once: `cache` holds what it was laid out in.
    laid_out: bool = false,
    /// Its own input changed (its style, its children, its text): laid out
    /// again however it is offered the same as before.
    needs_layout: bool = false,
    /// `extent_right`/`extent_bottom` hold its subtree's extent.
    overflow_valid: bool = false,
    /// Its last layout placed floats in its parent's formatting context.
    placed_floats: bool = false,
    /// It establishes a block formatting context that holds floats.
    bfc_floats: bool = false,
    /// Its width came from its content's (shrink-to-fit, a min-, max- or
    /// fit-content width, a table's): a change inside it may change it.
    shrink: bool = false,
    /// Its box is decided by attributes, not only its style (a replaced
    /// element or a form control, `Builder.readsAttributes`).
    reads_attributes: bool = false,
    /// The slot is free (`Tree.free`).
    free: bool = false,
    /// Laid out with `WidthMode.shrink`.
    mode_shrink: bool = false,
    /// Its last layout's Result.collapses_through.
    collapses_through: bool = false,
    /// Its last layout met floats in the formatting context it shares
    /// with its parent: where they were placed it (block.cacheHit). Or it has a
    /// formatting context of its own, and stood beside floats: `Tree.rooms` has what
    /// room those left it.
    beside_floats: bool = false,
    /// Its level (its children) holds an in-flow block-level box: a block,
    /// or an anonymous block around an inline run. Exact: set where a level
    /// is fixed up (`Builder.fixupLevel`) and kept by every change made in
    /// place (incremental.zig's attach and detach) - a collapsible white
    /// space run inserted into such a level has no box (CSS 2 9.2.1.1).
    level_block: bool = false,
    /// Its level holds inline-level flow content: in-flow inline-level
    /// children, or anonymous blocks around them. May say yes when there is
    /// none any more (a removal leaves it set): what reads it then takes the
    /// slow path, never a wrong one.
    level_inline: bool = false,
    /// Relatively positioned, and moved: `Tree.offsets` holds by how much.
    offset: bool = false,
    /// An absolutely positioned box of its subtree has its containing block
    /// above it, so that box counts there (fragments.escaped). Known while
    /// `overflow_valid`.
    escapes: bool = false,
    /// An inline box that has a block's line among its own: `Tree.line_areas`
    /// has where those are.
    block_line: bool = false,
};

/// What of a text a fragment of its box has, in a formatting context whose lines are put in order (line_order.zig): from the first byte to behind the
/// last of what is shown for it (`text_metrics.Text`), and their level: from right to left where that is odd. None: one that begins and ends at 0.
pub const TextRun = struct {
    first: u32 = 0,
    last: u32 = 0,
    level: u8 = 0,
    /// How much more room is behind its spaces, and where else it has a place for that, than in its font (inline.zig `Line.spread`): a line that is justified has these too. `Ends.spreads`: behind its
    /// last letter as well, for something else is there on the line.
    spread: f32 = 0,
    ends: Ends = .{},
    /// The language of a text with such marks (`Ends`).
    han: platform.LayoutHan = .unsaid,

    pub const Ends = packed struct(u8) {
        /// (`spread`)
        spreads: bool = false,
        /// Its first letter, a mark that opens, has lost its empty half there, and its last one, which closes (trims.zig).
        halves_first: bool = false,
        halves_last: bool = false,
        _: u5 = 0,
    };
};

/// More of `Flags`, which has no room left.
pub const More = packed struct(u8) {
    /// Known with `extent_right` and `extent_bottom`: a child with no area, which
    /// they leave out, reaches past them and the box itself (fragments.flatReach).
    flat_reaches: bool = false,
    /// The baseline that its last layout was asked for (block.Available).
    asked: AskedBaseline = .first,
    /// Its contents do not begin at its content box's top: `Tree.content_shifts`
    /// says how far below it.
    contents_shifted: bool = false,
    /// What its last layout asked its children for: each that was not laid out
    /// since has that in `asked` (block.passUnchanged).
    asked_inside: AskedBaseline = .first,
    /// It is a size container whose contents were not read yet (`Tree.waiting`).
    waits: bool = false,
    /// A size container that was laid out since the source was told last how
    /// large one is (`Tree.sized`).
    sized: bool = false,
};

/// The sides at which the first and the last line of a box end with their letters (`text-box-trim`, CSS Inline 3 6.2).
pub const Trims = packed struct(u8) {
    start: bool = false,
    end: bool = false,
    _: u6 = 0,

    pub fn any(self: Trims) bool {
        return self.start or self.end;
    }
};

/// Which of the baselines of what is in a box is its own (CSS Align 3 9.1).
pub const AskedBaseline = enum(u2) {
    first,
    last,
    /// "The baseline of an 'inline-block' is the baseline of its last line box
    /// in the normal flow" (CSS 2 10.8.1): the last one, and none of a table's,
    /// as in Chrome, Firefox and Safari.
    last_line,
};

/// Which boxes are between a positioned box and its containing block, that one among them: what is laid out or moved there has it placed again (block.layoutPositioned), and
/// the boxes that a pass comes by are few, where the positioned ones of a page may be thousands. A bit for each box. One may stay that is on no way any more: then nothing is found
/// where it is followed.
pub const Ways = struct {
    absolute: std.DynamicBitSetUnmanaged = .{},
    /// Of those that are fixed, or in the top layer.
    fixed: std.DynamicBitSetUnmanaged = .{},

    fn deinit(self: *Ways, allocator: Allocator) void {
        self.absolute.deinit(allocator);
        self.fixed.deinit(allocator);
    }

    fn makeRoom(self: *Ways, allocator: Allocator, count: usize) Allocator.Error!void {
        if (count <= self.fixed.bit_length) return;
        const room = @max(256, 2 * self.fixed.bit_length, count);
        try self.absolute.resize(allocator, room, false);
        try self.fixed.resize(allocator, room, false);
    }

    fn forget(self: *Ways, index: Index) void {
        self.absolute.unset(index);
        self.fixed.unset(index);
    }

    pub fn passes(self: *const Ways, index: Index) bool {
        return self.absolute.isSet(index) or self.fixed.isSet(index);
    }
};

pub const Box = struct {
    /// The element, Text node or pseudo-element box this is; `.none` for an
    /// anonymous box and a pseudo-element's generated text. Its element for
    /// hit testing is `Tree.elementOf`'s.
    node: LayoutNode,
    node_kind: platform.LayoutNodeKind,
    kind: Kind,
    replaced: Replaced = .no,
    /// The element is the HTML root, body, table, td or th (offsetParent), or a
    /// button.
    html_role: HtmlRole = .other,
    out_of_flow: OutOfFlow = .no,
    flags: Flags = .{},
    /// Shared and counted (`StyleStore`): a text box holds its parent's.
    style: *const LayoutStyle,
    parent: Index = none,
    first_child: Index = none,
    last_child: Index = none,
    next_sibling: Index = none,

    // Layout results. Coordinates are the border box's, relative to the
    // content box of the box's frame (`frameOf`), where the flow put it;
    // `absolute` resolves them, with the offsets of relative positioning
    // (`Tree.offsets`).
    x: f64 = 0,
    y: f64 = 0,
    width: f64 = 0,
    height: f64 = 0,
    margin: [4]f64 = @splat(0),
    padding: [4]f64 = @splat(0),
    /// Inline boxes and text: one rect per line fragment, relative to the
    /// frame's content box, in `Tree.fragments[fragment_start..][0..fragment_count]`.
    /// A block-level or atomic box has none, and in `fragment_start` the place of
    /// its record, counted from 1, if it is an item that has one (`Tree.itemOf`).
    fragment_start: u32 = 0,
    fragment_count: u32 = 0,
    /// Where its subtree's boxes reach right and down, from its border
    /// box's origin (fragments.zig, scrollWidth and scrollHeight), while
    /// `flags.overflow_valid`.
    extent_right: f64 = 0,
    extent_bottom: f64 = 0,
    more: More = .{},
    /// The baseline that it is aligned by, from the border box's top: its first
    /// line's, or its last one's in an inline-block (`More.asked`), and a
    /// form control's text's; NaN when the box has no line box.
    baseline: f64 = std.math.nan(f64),
    /// A block-level or atomic box's layout cache. A pseudo-element's
    /// generated text box, which no block layout reaches, keeps in its
    /// `width` the hash of the text it was made from (`textHash`).
    cache: Cache = .{},

    /// What a pseudo-element's generated text box keeps of its text: its
    /// hash's bits (incremental.zig compares it when the pseudo-element's
    /// style is read again - `content` is no LayoutStyle value).
    pub fn textHash(text: []const u8) f64 {
        return @bitCast(std.hash.Wyhash.hash(0, text));
    }

    /// Whether such a box, or one of a row's label, was made of `text`, and its lines are. (The bits of the two hashes, not their values: a hash compared as a float
    /// could be NaN.)
    pub fn saysText(self: *const Box, text: []const u8) bool {
        return @as(u64, @bitCast(self.cache.width)) == @as(u64, @bitCast(textHash(text)));
    }

    /// Whether its element's children have no box: it is replaced, or a button,
    /// an option or a picture whose contents are its label, or the root of a drawing.
    pub fn isChildless(self: *const Box) bool {
        // (But for a select whose popup is shown: `Builder.selectChildren`.)
        return self.replaced != .no and !(self.replaced == .select and self.style.picker_open) or self.html_role == .input_button or self.html_role == .option or self.html_role == .alternative or self.html_role == .drawing or self.html_role == .space;
    }

    /// Whether nothing in its element has a box: it `isChildless`, or `isBarren`.
    pub fn holdsNoBox(self: *const Box) bool {
        return self.isChildless() or self.isBarren();
    }

    /// Whether it is a line break, or a place where a line may break: a `<br>` and a `<wbr>` are no boxes
    /// (HTML 15.3.4: `display-outside: newline` and `break-opportunity`), so there is none that could hold
    /// what a script puts into them, and it shows nowhere (Chrome 160, Firefox 162 and Safari 27.3 too).
    /// Boxes for it would be made and never laid out (GitHub #1642). Or whether it is a column of a table.
    /// "Children of a 'table-column' are treated as if they had 'display: none'" (CSS Tables 3 2.2.1), and
    /// those of a group of columns that are no columns, as the two boxes of a details element.
    pub fn isBarren(self: *const Box) bool {
        if (self.kind == .line_break or self.html_role == .word_break) return true;
        const own = self.part();
        return own == .column or (own == .column_group and self.style.details);
    }

    /// Whether what is in it may ask how large it is. (A text box has its
    /// parent's style.)
    pub fn isSizeContainer(self: *const Box) bool {
        return self.style.size_container and self.node_kind == .element;
    }

    pub fn isBlockLevel(self: *const Box) bool {
        return self.kind == .block or self.kind == .anonymous_block;
    }

    pub fn isInlineLevel(self: *const Box) bool {
        return switch (self.kind) {
            .inline_box, .atomic_inline, .text, .line_break => true,
            else => false,
        };
    }

    pub fn inFlow(self: *const Box) bool {
        return self.out_of_flow == .no;
    }

    /// Whether `max_depth` counts it: a node's box, or one that holds a part of an element's children (`detailsRuns`,
    /// `selectChildren`), so that a chain of those is no deeper than a chain of nodes. Not an anonymous block, which comes and goes
    /// with the box's siblings.
    pub fn isCounted(self: *const Box) bool {
        return self.node.id != 0 or (self.node_kind == .none and (self.kind == .block or self.kind == .atomic_inline));
    }

    /// Whether it is a box of nobody around some of an element's children, which are of the element's level all the same.
    pub fn isWrapper(self: *const Box) bool {
        return switch (self.node_kind) {
            .none => self.node.id == 0,
            .details_content, .picker => true,
            else => false,
        };
    }

    /// What it is of a table (CSS Tables 3 2.1).
    pub fn part(self: *const Box) Part {
        const display = &self.style.display;
        if (display.box == .normal and display.inner != .table) return .none;
        return partOf(self);
    }

    noinline fn partOf(self: *const Box) Part {
        // (A text has its parent's style; a replaced element and a button with a display of this kind are inline, or blocks: `Builder.kindOf`.)
        if (!self.isFrame() or self.kind == .anonymous_block or self.replaced != .no) return .none;
        switch (self.html_role) {
            .button, .input_button, .alternative, .ticked, .drawing, .frameset, .foreign_object, .list_box => return .none,
            // ("The 'display' value is expected to behave as if its computed value was blockified", HTML 15.3.12.)
            .legend => if (self.out_of_flow == .legend and self.style.display.box == .internal) return .none,
            .other, .root, .body, .table, .cell, .column, .word_break, .fieldset, .option, .drawn_option, .option_group, .group_label, .turned, .formula, .space => {},
        }
        return .ofDisplay(&self.style.display);
    }

    /// Whether it is the containing block of the absolutely positioned boxes in it (CSS 2 10.1): it is positioned, or will be, or
    /// `holdsFixed`.
    pub fn holdsPositioned(self: *const Box) bool {
        return self.style.position != .static or self.style.holds == .absolute or self.holdsFixed();
    }

    /// Whether it is where the way of an absolutely positioned box in it ends (`Tree.ways`): at its containing block, and at the block that one is in the lines of.
    pub fn endsWay(self: *const Box) bool {
        return self.kind != .inline_box and self.holdsPositioned();
    }

    /// Whether it is the containing block of the fixed positioned boxes in it: it has layout or paint containment (CSS Contain 2 3.3,
    /// 3.4), as one that skips its contents does (4), or is looked at through a filter, or transformed, which a non-replaced inline box
    /// is not (LayoutStyle.holds).
    pub fn holdsFixed(self: *const Box) bool {
        return self.style.holdsContents() or switch (self.style.holds) {
            .nothing, .absolute => false,
            .transformable => self.kind != .inline_box,
            .any => true,
        };
    }

    /// Whether it is the box of a "transformable element" (CSS Transforms 1 3): of an element or a pseudo-element that has one of its
    /// own. (A text box has its parent's style, and an anonymous one none.)
    pub fn isTransformable(self: *const Box) bool {
        return self.isFrame() and self.node.id != 0;
    }

    /// Whether it, or what is in it, is seen somewhere else than the layout has it (moved.zig).
    pub fn isTransformed(self: *const Box) bool {
        return self.style.transformed and self.isTransformable();
    }

    /// Whether it is an svg element's that begins a drawing: what is in it is drawn, and it has the boxes of the drawing's foreignObject elements
    /// (foreign.zig).
    pub fn isDrawing(self: *const Box) bool {
        return self.replaced == .svg or self.html_role == .drawing;
    }

    /// Whether it is in the top layer (CSS Position 4 3): nothing of the page is around it, holds it or moves it. A `<br>` and a `<wbr>` there have no box of their own, and stand on their line all the
    /// same; and a text has the style of its element.
    pub fn isTopLayer(self: *const Box) bool {
        return self.style.top_layer and self.isFrame();
    }

    /// Whether its children are flex items (CSS Flexbox 1 3), and not blocks or
    /// lines.
    pub fn isFlexContainer(self: *const Box) bool {
        return self.style.display.inner == .flex and self.holdsItems();
    }

    /// Whether it lays out its children as a grid.
    pub fn isGridContainer(self: *const Box) bool {
        return self.style.display.inner == .grid and self.holdsItems();
    }

    /// Whether its children are items: it is one of the two, or an element of a formula that has each in its place (math.zig).
    pub fn isItemContainer(self: *const Box) bool {
        return self.style.display.inner.holdsItems() and self.holdsItems();
    }

    /// Whether its contents are neither lines nor blocks that it lays out as any block does: it is one of those, or a token of a formula.
    pub fn laysOutItself(self: *const Box) bool {
        return self.style.display.inner.isNoFlow() and self.holdsItems();
    }

    fn holdsItems(self: *const Box) bool {
        return self.isFrame() and self.html_role != .input_button and self.html_role != .option and self.replaced == .no;
    }

    /// Whether its children are laid out in its own content box (a block
    /// container, an atomic inline, a replaced box): every box but inline
    /// flow content, which is laid out in its frame's.
    pub fn isFrame(self: *const Box) bool {
        return switch (self.kind) {
            .inline_box, .text, .line_break => false,
            else => true,
        };
    }

    /// The used border widths: its style's (Backgrounds 3 3.3, a none or
    /// hidden side 0, as the source gives them); none for text and <br>, nor for
    /// a table's rows and columns: "In [the separated borders] model, ... rows,
    /// columns, row groups, and column groups cannot have borders" (CSS 2 17.6.1),
    /// and in the other one theirs are the cells' (table_borders.zig).
    pub fn border(self: *const Box) [4]f64 {
        return self.borderAt().*;
    }

    fn borderAt(self: *const Box) *const [4]f64 {
        return switch (self.kind) {
            .text, .line_break => &nothing,
            else => if (self.style.display.box == .internal and self.part().isBare()) &nothing else &self.style.border,
        };
    }

    const nothing: [4]f64 = @splat(0);

    /// How far in from its border box its padding edge is: its borders, but none for a table, whose box is that of its wrapper, which has none ("the
    /// containing block corresponds to the area around which the table margins are applied, including the area where the table border is drawn and the
    /// margin area of any table-caption", CSS Tables 3 4.1; so are `clientTop` and `clientWidth`, WPT css/cssom-view/table-client-props.html).
    pub fn edges(self: *const Box) [4]f64 {
        return self.edgesAt().*;
    }

    /// The same where they stand, for who asks in a loop.
    pub fn edgesAt(self: *const Box) *const [4]f64 {
        return if (self.part() == .table) &nothing else self.borderAt();
    }

    pub fn baselineOrNull(self: *const Box) ?f64 {
        return if (std.math.isNan(self.baseline)) null else self.baseline;
    }

    /// What its last layout gave its parent (block.layoutBlockLevel).
    pub fn result(self: *const Box) Result {
        return .{ .top = self.cache.top, .bottom = self.cache.bottom, .collapses_through = self.flags.collapses_through };
    }
};

/// What a box is of a table, itself the table's among them (CSS Tables 3 2.1).
pub const Part = enum(u8) {
    none,
    table,
    caption,
    /// A `colgroup`, in which are columns, or none.
    column_group,
    column,
    /// A `thead`, a `tbody` or a `tfoot`.
    row_group,
    row,
    cell,

    /// By what `display` says, of an element that is no replaced one and no button.
    pub fn ofDisplay(display: *const platform.LayoutDisplay) Part {
        return switch (display.box) {
            .normal => if (display.inner == .table) .table else .none,
            .internal => switch (display.internal) {
                .table_caption => .caption,
                .table_column_group => .column_group,
                .table_column => .column,
                .table_row_group, .table_header_group, .table_footer_group => .row_group,
                .table_row => .row,
                .table_cell => .cell,
                else => .none,
            },
            else => .none,
        };
    }

    /// Whether it is in a table, and only there.
    pub fn isInTable(self: Part) bool {
        return self != .none and self != .table;
    }

    /// "a tabular container": what is in it is rows and cells.
    pub fn isTabular(self: Part) bool {
        return self == .table or self == .row_group or self == .row;
    }

    /// Whether it is no more than where its cells are.
    pub fn isBare(self: Part) bool {
        return switch (self) {
            .column_group, .column, .row_group, .row => true,
            .none, .table, .caption, .cell => false,
        };
    }

    /// Whether `child` stands in it as it is.
    pub fn holds(self: Part, child: Part) bool {
        return switch (self) {
            .table => child.isInTable(),
            .row_group => child == .row or child == .cell,
            .row => child == .cell,
            .column_group => child == .column,
            .none, .caption, .cell => !child.isInTable(),
            .column => false,
        };
    }

    /// How many boxes come between a box that is `self` and what is in it, `child`, for that to stand where it may.
    fn wrappersAround(self: Part, child: Part) u32 {
        if (self.holds(child)) return 0;
        return if (self.isTabular() and child.isInTable()) 2 else 1;
    }
};

/// What the attributes of a cell or a column say (HTML 4.9.11, 4.9.4).
pub const Span = struct {
    /// `colspan`, or the `span` of a column.
    columns: u16 = 1,
    /// `rowspan`: 0 for all that are left of the row group.
    rows: u16 = 1,
    /// `nowrap`, which says something in quirks mode alone.
    nowrap: bool = false,
};

pub const HtmlRole = enum(u8) {
    other,
    root,
    body,
    table,
    /// A `<td>` or a `<th>`.
    cell,
    /// A `<col>` or a `<colgroup>`.
    column,
    /// A `<button>`.
    button,
    /// An `<input>` that is a button (`type` submit, reset or button), whose
    /// label is its text (LayoutSource.text).
    input_button,
    /// The svg element that is the root of its document: sized by its style, as
    /// any root is, and what is in it is drawn, not laid out (SVG 2 7.2).
    drawing,
    /// A `<wbr>`: a line may end at it (HTML 4.5.28).
    word_break,
    /// A `<frameset>`: what is in it are frames, and sets of them (frames.zig).
    frameset,
    /// A foreignObject, in the box of the svg element whose drawing shows it
    /// (foreign.zig).
    foreign_object,
    /// An img or an image button that shows its text in the place of a picture
    /// that is not there (HTML 15.4.2): `Builder.alternativeIn`.
    alternative,
    /// A box to tick that the page draws with what it generates in it (`LayoutStyle.holds_generated`).
    ticked,
    /// A `<select>` that shows its options in rows, one below the other, and scrolls
    /// them (HTML 15.5.16, "as a list box"): `Tree.naturals` has how many it shows.
    list_box,
    /// An `<option>` in a list box: what it shows is its label (LayoutSource.text).
    option,
    /// One in a list box that the page draws (`appearance: base-select`): what it shows
    /// is what is in it.
    drawn_option,
    /// An `<optgroup>` in a list box: its label is a row of its own, above what is in it.
    option_group,
    /// That row, a box of nobody.
    group_label,
    /// A `<fieldset>`, whose first `<legend>` stands on its border (HTML 15.3.12).
    fieldset,
    legend,
    /// A box of nobody with all that an element holds whose lines do not run as those around it (turn.zig).
    turned,
    /// An element of a formula (`Tree.formulas`; math.zig).
    formula,
    /// An `<mspace>`, which is one too: what is in it has no box ("empty element", MathML Core 3.2.5).
    space,

    /// Whether the element uses HTML 15.5.3's button layout (block.zig).
    pub fn isButton(self: HtmlRole) bool {
        return self == .button or self == .input_button;
    }

    /// Whether a list box alone has it.
    pub fn isInList(self: HtmlRole) bool {
        return self == .option or self == .drawn_option or self == .option_group;
    }
};

/// An absolutely positioned or fixed box's static position (CSS 2 10.3.7):
/// where its top-left margin edge would have been in the flow, relative to
/// `origin_box`'s content box - recorded when `origin_box`'s flow was laid
/// out, kept while it was not laid out again.
pub const Static = struct {
    origin_box: Index,
    x: f64,
    y: f64,
    /// Which of its margin edges `x` is: the right one where `origin_box` is
    /// right-to-left, so that its blocks and its lines begin at that side ("if the
    /// 'direction' property of the element establishing the static-position
    /// containing block is 'ltr' set 'left' to the static position ... otherwise,
    /// set 'right'"). In a flex container it is where its alignment puts it, and
    /// `y` too (CSS Flexbox 1 4.1).
    x_edge: Edge = .first,
    y_edge: Edge = .first,
    /// The rectangle that goes `width` to the right and `height` down from there is
    /// the one in which the box stands by its self-alignment (CSS Position 3 3.5.3:
    /// the "static-position rectangle"), whatever the edges above are. On a line
    /// with nothing else on it a box has none (Chrome and Firefox).
    aligns: bool = false,
    width: f64 = 0,
    height: f64 = 0,
    /// `safe`, across and down (CSS Align 3 4.4): in a room so large it stands at that edge if it is larger.
    safe: [2]?Start = .{ null, null },
    /// The width that its contents were offered where it was placed last
    /// (block.Placing.room), which its own style and its containing block do
    /// not say: it has no inset across, and stands where it was met.
    room: f64 = std.math.nan(f64),
    /// Which of its sizes its insets made there (block.Placing.width, height), which
    /// they do not say either: whether `justify-self` or `align-self` is of its width
    /// is by where the lines of its containing block go.
    filled: Filled = .{},

    pub const Filled = packed struct { across: bool = false, down: bool = false };
    pub const Start = struct { room: f64, edge: Edge };

    /// The left or the top margin edge, the middle, the right or the bottom one.
    pub const Edge = enum(u8) { first, middle, last };
};

/// What the container of an item asked it, and was answered (flex.zig; a table its
/// cells and its captions, table.zig), kept beside its box. NaN is no answer. Once something in the item is another one the
/// answers are old (`Tree.mark`): the item is asked again, and where it answers the
/// same its container is not laid out again (`flex.answersAsBefore`).
pub const Item = struct {
    /// How wide its contents are at the least and at the most (CSS Sizing 3 5.1:
    /// `block.intrinsicContent`).
    least: f64 = nan,
    most: f64 = nan,
    /// Whether they are of how high it is to be, as a picture's in it that has a
    /// percentage of that, and the height that it was to have when that was asked.
    widths_by_height: bool = false,
    widths_of: Heights = .{},
    /// They are other ones than when its container was laid out last.
    widths_moved: bool = false,
    /// Whether nothing in it is another one since that was asked, and since it was
    /// measured.
    widths_hold: bool = false,
    measure_holds: bool = false,
    /// Its last measure: in what and at which width it was made, and what it came
    /// to.
    measured: Measure = .{},
    /// Its container measured it at another width too: when it was asked how wide it is
    /// itself, or with an item on its line that is collapsed, or for a height that it was
    /// to have itself. `measured_in`: in which of `Tree.passes` that was last.
    measured_before: bool = false,
    /// Of a cell: something in it was in its flow when its row had its baseline (table.zig `hasContents`).
    held_contents: bool = false,
    measured_in: u32 = 0,
    /// How wide it was when it was laid out for that alone (flex.zig `askAcross`), and
    /// in what. As old as the measure is.
    across: Across = .{},
    /// What its container gives it in the layout that it has now, or next
    /// (block.layoutBlockLevel), and what it was given in its last one; how high its
    /// contents were in that.
    offered: Given = .{},
    given: Given = .{},
    contents: Contained = .{},
    /// Something in it has, or had, a percentage of its height: its contents are
    /// laid out again when that is another one (block.readsHeight).
    reads_height: bool = false,
    /// It is a subgrid, and something in its first row stands by its first line there: the items
    /// of the row that it is in share that line where they stand by theirs (grid.zig `lends`).
    lends_line: bool = false,

    const nan = std.math.nan(f64);

    /// The height that an item is to have before it is laid out, NaN for none (block.zig
    /// `definiteHeight`), and what a percentage of a height in it is of: the same, but in
    /// quirks mode that may be a height further up where the item has none (`heightIn`).
    pub const Heights = struct {
        own: f64 = nan,
        passed: f64 = nan,

        pub fn eql(self: *const Heights, other: *const Heights) bool {
            return same(self.own, other.own) and same(self.passed, other.passed);
        }
    };

    /// How high an item is that its container gives no height, `width` wide or as
    /// wide as it makes itself (NaN). (Of a turned box `available_height` alone is said: the room that its lines had, where nothing around it is so high
    /// for sure: turned.zig.)
    pub const Measure = struct {
        available_width: f64 = nan,
        available_height: f64 = nan,
        given_width: f64 = nan,
        by_contents: bool = false,
        /// A cell's: `block.Context.restricted` was it.
        restricted: bool = false,
        /// Which baseline it was asked for, and whether what is in it was put in its place,
        /// which only one that is aligned by that needs (`Context.measuring`).
        asked: AskedBaseline = .first,
        placed: bool = false,
        /// Its border box, its contents' height, as if no property said it, and its baseline
        /// (`Box.baseline`; a cell's, table.zig `rowBaseline`).
        width: f64 = nan,
        height: f64 = nan,
        contents: f64 = nan,
        baseline: f64 = nan,
        /// How high a table's captions were then, above it and below (`Tree.captionsOf` has them as they were laid out last).
        captions: f64 = 0,
        /// It was as wide as its contents (`Box.Flags.shrink`): laid out as high as its container makes it, one with a ratio has its width of that (turned.zig `linesOf`).
        shrinks: bool = false,
        /// `Tree.subgridNumber`.
        tracks: u64 = 0,

        /// Whether it answers what `question` asks, which has no answer in it.
        pub fn isOf(self: *const Measure, question: *const Measure) bool {
            return self.tracks == question.tracks and self.available_width == question.available_width and same(self.available_height, question.available_height) and
                same(self.given_width, question.given_width) and self.by_contents == question.by_contents and self.restricted == question.restricted and
                (!question.placed or (self.placed and self.asked == question.asked));
        }
    };

    /// How wide an item is that its container has made `height` high.
    pub const Across = struct {
        available_width: f64 = nan,
        available_height: f64 = nan,
        height: f64 = nan,
        definite: bool = false,
        /// It was laid out for good, as where that line is asks; the question: whether that is asked (`Flex.isByItsLine`).
        placed: bool = false,
        /// Which of its lines it was asked for.
        asked: AskedBaseline = .first,
        width: f64 = nan,
        /// Where that line is then, where its lines go down (`Tree.baselineOf`).
        baseline: f64 = nan,
        /// `Tree.subgridNumber`.
        tracks: u64 = 0,

        /// Whether it answers what `question` asks, which has no width in it.
        pub fn isOf(self: *const Across, question: *const Across) bool {
            return self.height == question.height and self.definite == question.definite and self.asked == question.asked and (self.placed or !question.placed) and self.available_width == question.available_width and same(self.available_height, question.available_height) and self.tracks == question.tracks;
        }
    };

    /// What a container has decided of an item's border box; NaN where the item makes
    /// it itself.
    pub const Given = struct {
        width: f64 = nan,
        height: f64 = nan,
        /// `height` is a definite one: a percentage in the item is of it (CSS Flexbox
        /// 1 9.8), and is as `auto` otherwise.
        definite: bool = false,
        /// `height` is the one that it would have without its limits, which its contents, laid out in that, hold it to (block.zig `heightWithLegend`).
        held: bool = false,
        /// It is asked how high its contents are, and has no height of its own for that,
        /// whatever its style says (CSS Sizing 3 5.1).
        by_contents: bool = false,
        /// `Tree.subgridNumber`.
        tracks: u64 = 0,

        pub fn isNone(self: *const Given) bool {
            return std.math.isNan(self.width) and std.math.isNan(self.height);
        }

        pub fn eql(self: *const Given, other: *const Given) bool {
            return self.tracks == other.tracks and same(self.width, other.width) and same(self.height, other.height) and
                (if (std.math.isNan(self.height)) self.by_contents == other.by_contents else self.definite == other.definite and self.held == other.held);
        }
    };

    /// Whether two sizes are one, or both are none.
    pub fn same(a: f64, b: f64) bool {
        return a == b or (std.math.isNan(a) and std.math.isNan(b));
    }

    /// The heights that its contents came to: with the floats in it, and the end of
    /// what is in the flow and of its lines (`ContentEnd`).
    pub const Contained = struct { height: f64 = nan, end: ContentEnd = .{ .all = 0, .lines = 0 } };
};

/// What an item answered while nothing in it was another one, but for its last answer, which
/// is in its `Item`. A container may ask the same thing more than once: how wide the item is
/// before it knows how high it is to be and then again, and how high it is at each of the
/// widths that the container itself is asked for. So may the one around that, and with the
/// last answer alone twenty of them in one another would be laid out some million times.
pub const Answers = struct {
    widths: std.ArrayList(Widths) = .empty,
    measures: std.ArrayList(Item.Measure) = .empty,
    across: std.ArrayList(Item.Across) = .empty,

    pub const Widths = struct { of: Item.Heights, least: f64, most: f64 };

    /// How many are kept of each: as Blink keeps of a box (min_max_sizes_cache.h,
    /// measure_cache.h).
    const most = 8;

    /// `one` into `list`, of the three, for the oldest where that is full.
    pub fn keep(allocator: Allocator, list: anytype, one: @TypeOf(list.items[0])) Allocator.Error!void {
        const count = list.items.len;
        // (Most items that are asked again are asked twice.)
        if (count == most) _ = list.orderedRemove(0) else if (count == list.capacity) try list.ensureTotalCapacityPrecise(allocator, @max(1, 2 * count));
        list.appendAssumeCapacity(one);
    }

    fn deinit(self: *Answers, allocator: Allocator) void {
        self.widths.deinit(allocator);
        self.measures.deinit(allocator);
        self.across.deinit(allocator);
    }
};

/// How far the letters and the pictures of the marker that stands beside a list item go above and below the baseline of the item's first line, whose
/// height has them: "the size or contents of the marker box may affect [...] the height of its first line box, and in some cases may cause the
/// creation of a new line box" (CSS Lists 3 3.5). A list with a small sign beside each item is as high as it was without. (Firefox 162 and Safari 27.3
/// take both. Chrome 160 leaves out what is below the baseline, so its line cuts through a large marker.)
pub const Marker = struct {
    above: f64,
    below: f64,

    /// Of a ::marker of `style`, which stands outside of its item and in `space`; null for one that shows nothing. (A marker that no rule is for has the item's own
    /// letters, and is not among what the source lists.)
    pub fn of(style: *const LayoutStyle, space: Turn) ?Marker {
        const pictures = style_mod.picturesOf(style);
        if (style.list_style_none and pictures.len == 0) return null;
        const font: text_metrics.Font = .of(style);
        var out = ofLetters(style);
        for (pictures) |*picture| {
            const height = replaced_mod.ownHeight(&turn_mod.pictureIn(picture.size, space), space);
            // (On a line that goes by its middle a picture stands on its own.)
            const under = if (font.central) height / 2 else 0;
            out = .{ .above = @max(out.above, height - under), .below = @max(out.below, under) };
        }
        return out;
    }

    /// Of a line of the letters of `style`.
    fn ofLetters(style: *const LayoutStyle) Marker {
        const font: text_metrics.Font = .of(style);
        const line = style_mod.lineHeight(style, font);
        const above = font.ascent() + style_mod.leadingAbove(line - (font.ascent() + font.descent()));
        return .{ .above = above, .below = line - above };
    }
};

/// How far the text of a control goes, from its content box's origin
/// (control_text.zig).
pub const ControlText = struct { index: Index, left: f64, right: f64, height: f64 };

/// A box's room between floats.
pub const RoomBeside = struct {
    /// How wide it is for the margin box; NaN where no float is beside the box.
    width: f64 = nan,
    /// How wide the first one was that it was laid out in, and how high it came out there, where it reached down to a float that left it less than that:
    /// NaN for any other box. As long as nothing in it is another it need not be laid out in that room again to see that.
    first_width: f64 = nan,
    first_height: f64 = nan,

    const nan = std.math.nan(f64);
};

/// How high a box came out in a room between floats, which leave it less so far down.
pub const TooHigh = struct {
    height: f64,
    /// `Tree.pass` when it did, or `heard`.
    pass: u64,

    /// Another layout says so that this one is held to (root.zig `hearTooHigh`).
    pub const heard = std.math.maxInt(u64);

    /// What it was laid out in.
    pub const Room = struct {
        width: f64,
        /// How high the box that it is in is, where that is known: what it says of its own height in percent is of that.
        height: ?f64,
        quirk_height: ?f64,
        /// It took no room, while the cell that it is in was measured (block.zig `isPressed`).
        pressed: bool,
    };

    pub const Key = struct {
        /// Its element: the box may be made again in the same pass.
        node: u64,
        /// `Room`, the lengths as bits.
        width: u64,
        height: u64,
        quirk_height: u64,
        pressed: bool,

        fn of(node: u64, room: Room) Key {
            const nan = std.math.nan(f64);
            return .{ .node = node, .width = @bitCast(room.width), .height = @bitCast(room.height orelse nan), .quirk_height = @bitCast(room.quirk_height orelse nan), .pressed = room.pressed };
        }
    };
};

/// A document's boxes. Its lists are the Browser's general allocator's, not
/// an arena's: an arena keeps every buffer a growing list outgrows, and the
/// tree is updated in place for as long as the document lives ([ruling
/// geo2-21] (b); GitHub #547).
pub const Tree = struct {
    boxes: std.ArrayList(Box) = .empty,
    /// Freed slots of `boxes`, reused before the list grows.
    free: std.ArrayList(Index) = .empty,
    fragments: std.ArrayList(platform.Rect) = .empty,
    /// Fragment slots no box uses any more: the list is compacted when they
    /// pass half of it and `compact_at` (`compactFragments`).
    fragment_garbage: usize = 0,
    /// The `TextRun` of each of `fragments`, from the first line on that was put in
    /// order (`has_runs`): empty in a tree with none, which most are.
    runs: std.ArrayList(TextRun) = .empty,
    has_runs: bool = false,
    /// How far below the top of its content box each line of such a formatting
    /// context begins, by its block container: what is on one line is not in the
    /// order of the page there (page_text.zig).
    line_tops: std.AutoArrayHashMapUnmanaged(Index, []f64) = .empty,
    /// Where the lines of each grid container are that was laid out (grid.zig `Kept`).
    grid_lines: std.AutoArrayHashMapUnmanaged(Index, grid_mod.Kept) = .empty,
    /// What the grid around has told each subgrid, and the other way round (subgrid.zig).
    subgrids: std.AutoArrayHashMapUnmanaged(Index, subgrid_mod.Kept) = .empty,
    /// The tables that said how wide their contents are at the most to one around them, where the percentages of their columns are a part of that, or would be: whether they are, which is of
    /// what is around the table (`table.isInContainer`).
    percent_tables: std.AutoArrayHashMapUnmanaged(Index, bool) = .empty,
    /// The lines of each flex container that has rules between its items (gaps.zig).
    flex_lines: std.AutoArrayHashMapUnmanaged(Index, gaps_mod.Lines) = .empty,
    /// The rows of columns of each multi-column container, whose contents were laid out in one
    /// column (columns.zig): a tree that has one keeps where the lines of each block container
    /// are too (`line_boxes`), and one with a break that is asked for, or with a box that stands
    /// across, has them looked for.
    columns: std.AutoArrayHashMapUnmanaged(Index, columns_mod.Kept) = .empty,
    has_columns: bool = false,
    /// Some box is a run-in (`Builder.runIn`): it may stand in a box that its element is not in, so such a tree is made as a whole for every change.
    has_run_ins: bool = false,
    /// Some box is a ruby: the boxes in it are in columns of nobody (ruby.zig), and so is such a tree.
    has_rubies: bool = false,
    /// Spaces alone, combined across their line, are right in a block, and whether they have a box is by what is before them there (`Builder.beginsWithNothing`): a level of such a tree is made again
    /// for each child that comes or goes.
    has_combined_spaces: bool = false,
    /// Some block's first letter looks otherwise (first_letter.zig): such a tree too. And which part of its text each box shows where one text is in several.
    has_letters: bool = false,
    text_cuts: std.AutoArrayHashMapUnmanaged(Index, first_letter.Cut) = .empty,
    /// Those of them that are as high as several lines (`initial-letter`).
    initials: std.AutoArrayHashMapUnmanaged(Index, first_letter.Initial) = .empty,
    /// The first lines that look otherwise, by the box that each is in, and the boxes that stand on them (first_line.zig). `has_first_lines`: some box has a style for one.
    has_first_lines: bool = false,
    /// How often a box was made or went whose contents are arranged once all of it has its boxes (`arranges`), or came to have such a style.
    arranged: u32 = 0,
    first_lines: std.AutoArrayHashMapUnmanaged(Index, first_line.Kept) = .empty,
    under: std.AutoArrayHashMapUnmanaged(Index, first_line.Under) = .empty,
    breaks_columns: bool = false,
    /// Some box is such a container since the last layout, or is none any more: how many are around another one is asked again (`columns.Kept.around`).
    containers_moved: bool = false,
    line_boxes: std.AutoArrayHashMapUnmanaged(Index, []columns_mod.LineBox) = .empty,
    /// Between two layouts: the boxes that more than one column has something of, and where the
    /// lines begin of a block whose lines are in several columns (`columns.Moves`, which has the
    /// memory).
    pieces: std.AutoArrayHashMapUnmanaged(Index, columns_mod.Pieces) = .empty,
    line_places: std.AutoArrayHashMapUnmanaged(Index, []const platform.Point) = .empty,
    /// The headers and the footers of tables that are said again in other columns, and how far from itself each time (columns.zig `Moving.repeats`).
    repeats: std.AutoArrayHashMapUnmanaged(Index, []const platform.Point) = .empty,
    /// The containers whose contents are in their columns, as they were moved there: one before those in it.
    shared: std.ArrayList(Index) = .empty,
    /// `columns.Pieces.reach` is of the boxes as they are.
    reaches_known: bool = false,
    /// The boxes whose style has `column-span: all`, each with the container whose columns it stands across, as it was laid out last: none for one that stands
    /// in a column as any other does (`columns.spannedBy`).
    across: std.AutoArrayHashMapUnmanaged(Index, Index) = .empty,
    /// How far a box can be scrolled is asked without those of its columns that are in it (`columns.measure`).
    leaves_across: bool = false,
    /// How many layouts there were of it, or of a part of it.
    passes: u32 = 0,
    /// How often something in the columns of a container was looked at for where these end (`columns.Filling.work`).
    column_work: u64 = 0,
    /// What the items said that were asked more than once (`Answers`).
    answers: std.AutoArrayHashMapUnmanaged(Index, Answers) = .empty,
    /// The garbage below which the list is never compacted: a copy is not
    /// worth it for less. The incremental fuzz lowers it, so its short runs
    /// compact as a long-lived page does.
    compact_at: usize = 1024,
    /// How far relative positioning (CSS Position 3 3.3) moves each box it
    /// moves, from where the flow put it: a box's stored position stays the
    /// flow's, which its siblings are laid out by, and a read adds the
    /// offsets. And, between two layouts, how far sticky ones are from there
    /// (sticky.zig). Beside the boxes, as `naturals`: few boxes are moved. A box
    /// that has one has `Flags.offset`.
    offsets: std.AutoArrayHashMapUnmanaged(Index, platform.Point) = .empty,
    /// Where the content ends of each box whose content is higher than its
    /// content box, from that box's top: below its last line, or below the
    /// margins under its last child. A box with an auto height is that high; of
    /// one with a height of its own no box says it, and a scroll container is
    /// scrolled to there (fragments.extent; CSS Overflow 3 3.3). Beside the
    /// boxes, as `offsets`: few boxes are lower than what is in them. Each
    /// layout of the box sets it or drops it (`setContentEnd`).
    content_ends: std.AutoArrayHashMapUnmanaged(Index, ContentEnd) = .empty,
    /// How far below the top of its content box the contents of each box begin
    /// that has them in its middle (`More.contents_shifted`): a button's, higher
    /// than they are (block.zig). What is in such a box is placed from there
    /// (`contentOrigin`).
    content_shifts: std.AutoArrayHashMapUnmanaged(Index, f64) = .empty,
    /// How much of the room over the contents of each fieldset is its legend's, below the border: "the space allocated for the element's border on the
    /// block-start side is expected to be the element's 'border-block-start-width' or the rendered legend's margin box size [...], whichever is greater" (HTML
    /// 15.3.12). It is in the box's top padding, which every layout of contents begins behind; what is about the padding or the border itself takes it off.
    legend_rooms: std.AutoArrayHashMapUnmanaged(Index, f64) = .empty,
    /// The room between floats of each box that was laid out in one (block.zig
    /// `besideFloats`; `Flags.beside_floats`): it is laid out again when that is another one.
    rooms: std.AutoArrayHashMapUnmanaged(Index, RoomBeside) = .empty,
    /// What is known of each element of a formula, by its box (math.zig); null in a tree that never had one.
    formulas: ?*math.Formulas = null,
    /// The built-in fonts of who has this tree, for what a formula asks of them: its own where nobody said them.
    font_files: ?*text_writer.Files = null,
    /// The rooms beside floats that a box was too high for (block.zig `offeredLess`), in a document with size containers: what is in one is of its size, and may be low
    /// again in the room that it has then, so that there would be room for it in the first one once more. No box is offered such a room again as long as the pass goes on, nor
    /// after it until something in the box is another one (`tooHighFor`; GitHub #2074).
    /// (Of a style that is another one and comes to the same in the room that the box has now, `1cqw` for `10cqw` where that is 0 wide, the layout hears nothing: the box stays
    /// where it is then, though it would have room in the first one. So it is in Chrome 160.)
    too_high: std.AutoArrayHashMapUnmanaged(TooHigh.Key, TooHigh) = .empty,
    /// The pass that is running: `DocumentLayout.epoch`.
    pass: u64 = 0,
    /// The boxes whose first line, or whose last one, a box around them has end with its letters (`Flags.beside_floats` of each): laid out again where that asks
    /// for something else, or for nothing.
    trimmed: std.AutoArrayHashMapUnmanaged(Index, Trims) = .empty,
    /// The rectangle of an inline box without the lines that the blocks in it
    /// have to themselves, for one that has such a line (`Flags.block_line`):
    /// there it has no box of its own (CSS 2 9.2.1.1), though its rectangle and
    /// its fragments are as wide as the line.
    line_areas: std.AutoArrayHashMapUnmanaged(Index, platform.Rect) = .empty,
    /// Which of the fragments of the same box are those lines: nothing of it is seen there, though a script is told of them.
    block_rows: std.AutoArrayHashMapUnmanaged(Index, []const bool) = .empty,
    /// What a line-clamp container cuts off ("visually suppressed", CSS Overflow 4
    /// 5.3.1): how many of its fragments a text or an inline box still shows, and 0
    /// of any other box, of which nothing is there, nor of what is in it. Each has
    /// its place, but no part in how high the container is, and no point is on it.
    suppressed: std.AutoArrayHashMapUnmanaged(Index, u32) = .empty,
    /// How far left and how far up each box's contents reach, by box, from its
    /// border box's origin (fragments.nearReach), while `Flags.overflow_valid`:
    /// what a box is scrolled to whose scroll origin is at its right or its bottom
    /// edge (`fragments.scrollsFrom`). Each is kept from the first such box on, and
    /// empty in a tree with none, which most are.
    lefts: std.ArrayList(f64) = .empty,
    tops: std.ArrayList(f64) = .empty,
    keeps_lefts: bool = false,
    keeps_tops: bool = false,
    /// How the space of the root element's box lies on the page: as the lines of the page run, its "principal writing mode" (CSS Writing Modes 4 8), and
    /// how large the window is that it begins in, which is said where they are not horizontal.
    page: Turn = .{},
    window: platform.Size = .{},
    /// What that is by, and which side the lines of the root element begin on: how those of the root element run, and of its first body, whose node this is.
    lines_of: struct { root: Flow = .{}, body: Flow = .{}, node: u64 = 0 } = .{},
    /// Some box was made whose space is not the page's, `page`'s or a turned box's: until then nobody asks how a space lies.
    has_turned: bool = false,
    /// A fixed box was made in this tree: only then is a level that is
    /// generated again asked what holds the fixed ones in it (`Offered`).
    has_fixed: bool = false,
    /// A `fixed_held` one was: few pages have one, and the extents look for
    /// one between it and what holds it only then.
    has_fixed_held: bool = false,
    /// A box in the top layer was made in this tree.
    has_top_layer: bool = false,
    /// One with a clip path was: only then does a hit look for one (clip_paths.zig).
    has_clip_paths: bool = false,
    /// A transformed box was: only then does a read ask where a box is seen.
    any_moved: bool = false,
    /// Some box was once mixed with what is under it.
    any_blends: bool = false,
    /// What says where (moved.zig): the document's, for as long as it is laid out.
    moves: ?*moved_mod.Moves = null,
    /// Those there are, in the order that `paint_order` has them.
    top_order: std.ArrayList(LayoutNode) = .empty,
    /// The elements whose animations make stacking contexts of their boxes (LayoutSource.animatedLayers), and those boxes, as `paint_order` has them.
    animated: std.ArrayList(LayoutNode) = .empty,
    animated_boxes: std.AutoArrayHashMapUnmanaged(Index, void) = .empty,
    /// What LayoutSource.captured answered then, and the boxes of those elements; the first of them has no place among these, and is `shows_captured`.
    captured: std.ArrayList(LayoutNode) = .empty,
    captured_boxes: std.AutoArrayHashMapUnmanaged(Index, []const Index) = .empty,
    shows_captured: Index = none,
    /// `paint_order` once more, where any is captured: first what is not (`uncaptured`), and then what each of them has in it, which `captured_boxes` has.
    parted_order: []Index = &.{},
    uncaptured: []const Index = &.{},
    /// How many boxes are size containers (LayoutStyle.size_container).
    containers: u32 = 0,
    /// Whether the contents of one are read after the source was told how large
    /// it is. (The layout that a Debug build compares with reads all at once.)
    /// `clear` keeps it.
    defers: bool = false,
    /// The nodes that the source had no style of when the level that they are in was made,
    /// in the pass that is open: one in a size container has none until the source knows how
    /// large that is. No level is made with the style that such a node has then, whatever the
    /// source says of it, which compares with its last answer (incremental.zig
    /// `unboxedMoved`).
    unsaid: std.AutoArrayHashMapUnmanaged(u64, void) = .empty,
    /// The size containers whose contents are to be read (`More.waits`), and
    /// those that were laid out, or went, since the source was told last.
    waiting: std.ArrayList(LayoutNode) = .empty,
    sized: std.ArrayList(LayoutNode) = .empty,
    /// The containers that the open pass has told the source of: what is in one of them waits for nothing when the document is made as a whole again (`DocumentLayout.said`). `clear` keeps it.
    said: ?*const std.AutoHashMapUnmanaged(u64, void) = null,
    /// The root element's box; `none` when the document has no box at all.
    root: Index = none,
    /// Of a layout for paper (sheets.zig): then the root's box is in two of nobody's.
    sheets: ?*Sheets = null,
    /// The body whose overflow is the viewport's, if one's was when the document was laid
    /// out last (fragments.bodyOfViewport).
    viewport_body: Index = none,
    /// The document's body element (source.zig `bodyAmong`): of another one that has a box the viewport has nothing.
    body: u64 = 0,
    /// Each node's box.
    by_node: NodeTableWith(Index, .{ .is_kept = true }) = .empty,
    /// Each display: contents element generated, by id: the node whose box's
    /// level holds its children's boxes (`levelNode`). A removal read lazily
    /// finds them through it - by the read, the element may be freed and its
    /// children moved (incremental.zig `removed`; GitHub #584). The node, not
    /// the box: that box may be freed since and its slot another box's (an
    /// anonymous block's, emptied when read as the level: fuzz seed
    /// 0x22ce696a284c6eb7). An entry goes with the element's removal, with a
    /// whole layout, and once the element has a box of its own or none: what
    /// moves into it then is in its level, and in no other one's
    /// (incremental.zig `levelNow`).
    contents: std.AutoArrayHashMapUnmanaged(u64, Contents) = .empty,
    /// Each replaced box's natural size; an <input>'s or <textarea>'s
    /// size/cols/rows attribute in `width`/`height` when it has no natural
    /// size of its own (replaced.zig) - beside the boxes, which a replaced
    /// one is among few of ([ruling geo2-21]: 8 bytes a box).
    naturals: std.AutoArrayHashMapUnmanaged(Index, platform.NaturalSize) = .empty,
    /// Of each control that is as large as its text what this came to (fitted.zig).
    fitted: std.AutoArrayHashMapUnmanaged(Index, @import("fitted.zig").Fitted) = .empty,
    /// How many boxes are selects, whose width is of what is in them: a change
    /// there has no box that says so (incremental.zig `relabels`).
    selects: u32 = 0,
    /// How many of these are list boxes, whose options have boxes.
    list_boxes: u32 = 0,
    /// How often the labels of one were measured. A test reads it.
    measured_labels: u64 = 0,
    /// Every absolutely positioned and fixed box, by box, with its static
    /// position: placed after the flow (block.layoutPositioned).
    positioned: std.AutoArrayHashMapUnmanaged(Index, Static) = .empty,
    /// The boxes on the way from one of those up to its containing block.
    ways: Ways = .{},
    /// Whether a box in the flow was as high as there is room for it (block.zig `asksAround`).
    stretches_down: bool = false,
    /// Every box of a sticky element (sticky.zig).
    sticky: std.AutoArrayHashMapUnmanaged(Index, void) = .empty,
    /// The boxes that others are placed by, and those (anchors.zig).
    anchors: anchors_mod.Known = .{},
    /// What the marker beside each list item adds to its first line, by the item's box: few have rules of their own.
    markers: std.AutoArrayHashMapUnmanaged(Index, Marker) = .empty,
    /// What the attributes say of each cell and column that is over more than one, or `nowrap` (`spanOf`).
    spans: std.AutoArrayHashMapUnmanaged(Index, Span) = .empty,
    /// The tables whose borders collapse, and whether which border is where is to be found again (table_borders.zig).
    collapsing: std.AutoArrayHashMapUnmanaged(Index, bool) = .empty,
    /// The style of its node of each box that has another one for its layout: that of such a table, and of a cell in it, has the borders that they
    /// come to. A reference each. (`nodeStyle`)
    node_styles: std.AutoArrayHashMapUnmanaged(Index, *const LayoutStyle) = .empty,
    /// One of those boxes may be in another table now, whose borders do not collapse.
    parts_moved: bool = false,
    /// How high the captions of each table that has any are, above it and below: its box is as high as they and it (CSS 2 17.4).
    captions: std.AutoArrayHashMapUnmanaged(Index, [2]f64) = .empty,
    /// Whether a column was made in this tree that is hidden (`visibility: collapse`): only then are the widths of a table's columns asked for before
    /// its own (table.zig `shownWidth`).
    hides_columns: bool = false,
    /// Every box that `isDrawing`, and whether all that is in it is made again when it is read next (incremental.zig `readDrawings`). And whether one ever
    /// had a box in it.
    drawings: std.AutoArrayHashMapUnmanaged(Index, bool) = .empty,
    has_foreign: bool = false,
    styles: StyleStore = .{},
    /// What is known of the flex items (`itemOf`), and the places in it that are
    /// free. A tree without any has none.
    items: std.ArrayList(Item) = .empty,
    free_items: std.ArrayList(u32) = .empty,
    /// The text of the control that was asked for its last (control_text.zig
    /// `measure`): no layout of the document knows of any.
    control: ?ControlText = null,
    /// What its text boxes say, in the tree that a control's text is laid out in.
    given_text: ?text_metrics.Text = null,
    /// Painting order (hit_test.zig), made on the first hit test after the
    /// tree's structure or a box's stacking changed; null until then.
    paint_order: ?[]Index = null,
    /// The same with where they are (hit_map.zig), for the boxes that it names.
    hit_map: ?*@import("hit_map.zig").Map = null,
    /// Whether contents that `content-visibility: hidden` skips have boxes too (CSS Contain 2 4). Script asked for the geometry of
    /// some, and is given what they would have: they are laid out with the document from then on, take no room in it, and nothing
    /// but such a read sees them. Of the document, not of one pass: `clear` keeps it.
    lays_out_skipped: bool = false,
    /// How many times a box was laid out (not answered from its cache), over
    /// the tree's life: what a test reads to see a change laid out only what
    /// it reached.
    layouts: u64 = 0,
    /// How many times a positioned box was asked whether it has to be placed (block.layoutPositioned): what a test counts.
    asked: u64 = 0,
    /// How many times an item got its `Item.reads_height`: an incremental layout asks
    /// whether one did.
    heights_read: u32 = 0,
    /// How many source nodes box generation read (`Builder.childOf`: a
    /// child's kind, its style, its box), over the tree's life: what a test
    /// reads to see an insertion generate the inserted node alone, not its
    /// parent's whole level (GitHub #584).
    visits: u64 = 0,

    /// Frees the lists (`allocator` made them).
    pub fn deinit(self: *Tree, allocator: Allocator) void {
        self.naturals.deinit(allocator);
        self.fitted.deinit(allocator);
        self.offsets.deinit(allocator);
        self.content_ends.deinit(allocator);
        self.content_shifts.deinit(allocator);
        self.legend_rooms.deinit(allocator);
        if (self.formulas) |formulas| formulas.deinit(allocator);
        self.rooms.deinit(allocator);
        self.too_high.deinit(allocator);
        self.trimmed.deinit(allocator);
        self.line_areas.deinit(allocator);
        for (self.block_rows.values()) |rows| allocator.free(rows);
        self.block_rows.deinit(allocator);
        self.suppressed.deinit(allocator);
        self.lefts.deinit(allocator);
        self.tops.deinit(allocator);
        self.boxes.deinit(allocator);
        self.free.deinit(allocator);
        self.fragments.deinit(allocator);
        self.runs.deinit(allocator);
        for (self.line_tops.values()) |tops| allocator.free(tops);
        self.line_tops.deinit(allocator);
        for (self.grid_lines.values()) |*lines| lines.deinit(allocator);
        self.grid_lines.deinit(allocator);
        for (self.flex_lines.values()) |*lines| lines.deinit(allocator);
        self.flex_lines.deinit(allocator);
        for (self.subgrids.values()) |*kept| kept.deinit(allocator);
        self.subgrids.deinit(allocator);
        self.percent_tables.deinit(allocator);
        self.clearColumns(allocator);
        self.columns.deinit(allocator);
        self.line_boxes.deinit(allocator);
        self.pieces.deinit(allocator);
        self.line_places.deinit(allocator);
        self.repeats.deinit(allocator);
        self.shared.deinit(allocator);
        self.across.deinit(allocator);
        self.text_cuts.deinit(allocator);
        self.initials.deinit(allocator);
        self.dropFirstLines(allocator);
        self.first_lines.deinit(allocator);
        self.under.deinit(allocator);
        for (self.answers.values()) |*kept| kept.deinit(allocator);
        self.answers.deinit(allocator);
        self.by_node.deinit(allocator);
        self.contents.deinit(allocator);
        self.positioned.deinit(allocator);
        self.ways.deinit(allocator);
        self.sticky.deinit(allocator);
        self.anchors.deinit(allocator);
        self.markers.deinit(allocator);
        self.drawings.deinit(allocator);
        self.spans.deinit(allocator);
        self.collapsing.deinit(allocator);
        self.node_styles.deinit(allocator);
        self.captions.deinit(allocator);
        self.styles.deinit(allocator);
        self.items.deinit(allocator);
        self.free_items.deinit(allocator);
        self.top_order.deinit(allocator);
        self.animated.deinit(allocator);
        self.animated_boxes.deinit(allocator);
        self.captured.deinit(allocator);
        self.captured_boxes.deinit(allocator);
        allocator.free(self.parted_order);
        self.waiting.deinit(allocator);
        self.unsaid.deinit(allocator);
        self.sized.deinit(allocator);
        if (self.paint_order) |order| allocator.free(order);
        self.forgetPlaces(allocator);
        self.* = .{};
    }

    /// Empties the tree for a whole-document layout, keeping the lists'
    /// memory.
    pub fn clear(self: *Tree, allocator: Allocator) void {
        self.forgetPlaces(allocator);
        for (self.boxes.items) |*box| {
            if (box.flags.free) continue;
            self.styles.release(allocator, box.style);
        }
        for (self.node_styles.values()) |style| self.styles.release(allocator, style);
        self.node_styles.clearRetainingCapacity();
        self.spans.clearRetainingCapacity();
        self.collapsing.clearRetainingCapacity();
        self.parts_moved = false;
        self.captions.clearRetainingCapacity();
        self.hides_columns = false;
        self.naturals.clearRetainingCapacity();
        dropping.all(&self.fitted);
        self.selects = 0;
        self.list_boxes = 0;
        self.offsets.clearRetainingCapacity();
        self.content_ends.clearRetainingCapacity();
        self.content_shifts.clearRetainingCapacity();
        self.legend_rooms.clearRetainingCapacity();
        if (self.formulas) |formulas| formulas.clear(allocator);
        self.rooms.clearRetainingCapacity();
        self.trimmed.clearRetainingCapacity();
        self.line_areas.clearRetainingCapacity();
        for (self.block_rows.values()) |rows| allocator.free(rows);
        self.block_rows.clearRetainingCapacity();
        self.suppressed.clearRetainingCapacity();
        self.lefts.clearRetainingCapacity();
        self.tops.clearRetainingCapacity();
        self.keeps_lefts = false;
        self.keeps_tops = false;
        self.has_fixed = false;
        self.has_fixed_held = false;
        self.has_top_layer = false;
        self.has_clip_paths = false;
        self.any_moved = false;
        self.any_blends = false;
        self.containers = 0;
        self.waiting.clearRetainingCapacity();
        self.unsaid.clearRetainingCapacity();
        self.sized.clearRetainingCapacity();
        self.boxes.clearRetainingCapacity();
        self.free.clearRetainingCapacity();
        self.fragments.clearRetainingCapacity();
        self.runs.clearRetainingCapacity();
        self.has_runs = false;
        for (self.line_tops.values()) |tops| allocator.free(tops);
        self.line_tops.clearRetainingCapacity();
        for (self.grid_lines.values()) |*lines| lines.deinit(allocator);
        self.grid_lines.clearRetainingCapacity();
        for (self.flex_lines.values()) |*lines| lines.deinit(allocator);
        self.flex_lines.clearRetainingCapacity();
        for (self.subgrids.values()) |*kept| kept.deinit(allocator);
        self.subgrids.clearRetainingCapacity();
        dropping.all(&self.percent_tables);
        self.text_cuts.clearRetainingCapacity();
        dropping.all(&self.initials);
        self.dropFirstLines(allocator);
        self.has_first_lines = false;
        self.has_run_ins = false;
        self.has_rubies = false;
        self.has_combined_spaces = false;
        self.has_letters = false;
        self.clearColumns(allocator);
        // (`has_columns` stays: the layout that is made now may have them in a size container, which
        // is looked into later, and would be thrown away for them once more: incremental.zig.)
        self.breaks_columns = false;
        for (self.answers.values()) |*kept| kept.deinit(allocator);
        self.answers.clearRetainingCapacity();
        self.fragment_garbage = 0;
        self.by_node.clearRetainingCapacity();
        self.contents.clearRetainingCapacity();
        self.positioned.clearRetainingCapacity();
        self.sticky.clearRetainingCapacity();
        self.anchors.clear(allocator);
        self.markers.clearRetainingCapacity();
        self.stretches_down = false;
        self.drawings.clearRetainingCapacity();
        self.has_foreign = false;
        self.items.clearRetainingCapacity();
        self.free_items.clearRetainingCapacity();
        self.invalidatePaintOrder(allocator);
        self.control = null;
        self.root = none;
        // (A page whose root element has no box is laid out with nothing, and may go round once more.)
        self.viewport_body = none;
    }

    pub fn get(self: *const Tree, index: Index) *Box {
        return &self.boxes.items[index];
    }

    /// The font of what is written in box `index`. (A list with fonts of the page's own is asked each time.)
    pub fn fontOf(self: *const Tree, index: Index) callconv(hot) text_metrics.Font {
        const shared: *const StyleStore.Shared = .around(self.get(index).style);
        return if (shared.style.fonts == null) shared.font else .of(&shared.style);
    }

    /// `inline.metricsOf` box `index`, in that font.
    pub fn metricsOf(self: *const Tree, index: Index) callconv(hot) inline_layout.Metrics {
        const shared: *const StyleStore.Shared = .around(self.get(index).style);
        return if (shared.style.fonts == null) shared.metrics else inline_layout.metricsOf(&shared.style, .of(&shared.style));
    }

    /// Debug builds, and the tests: what is kept by a box's place has a place in it where no box is - none that was laid out last, or one that is gone, whose
    /// place the next box takes. The name of the field, null where there is none. (GitHub #2054: the body whose overflow the viewport had was asked for among
    /// no boxes.)
    pub fn strayPlace(self: *const Tree) ?[]const u8 {
        for ([_]Index{ self.root, self.viewport_body, if (self.control) |control| control.index else none }) |index| if (index != none and !self.isBox(index)) return "one box";
        for (self.shared.items) |index| if (!self.isBox(index)) return "shared";
        const by_place = .{
            "line_tops",      "grid_lines",   "columns",    "line_boxes",  "pieces",     "line_places", "across",   "answers", "offsets", "content_ends",
            "content_shifts", "legend_rooms", "rooms",      "trimmed",     "line_areas", "suppressed",  "naturals", "fitted",  "sticky",  "positioned",
            "markers",        "spans",        "collapsing", "node_styles", "captions",   "drawings",    "initials",
        };
        inline for (by_place) |name| for (@field(self, name).keys()) |index| if (!self.isBox(index)) return name;
        if (self.formulas) |formulas| for (formulas.records.keys()) |index| if (!self.isBox(index)) return "formulas";
        var nodes = self.by_node.iterator();
        while (nodes.next()) |entry| if (!self.isBox(entry.value)) return "by_node";
        return null;
    }

    fn isBox(self: *const Tree, index: Index) bool {
        return index < self.boxes.items.len and !self.boxes.items[index].flags.free;
    }

    /// What is known of item `index`; null for one that no container asked yet, and
    /// for any other box. (In a tree that is not to be changed too: it is a
    /// memory, no part of the layout.)
    pub inline fn itemOf(self: *const Tree, index: Index) ?*Item {
        const box = self.get(index);
        if (box.fragment_start == 0 or !box.isFrame()) return null;
        return &self.items.items[box.fragment_start - 1];
    }

    /// The same, made if there is none.
    pub fn keepItem(self: *Tree, allocator: Allocator, index: Index) Allocator.Error!*Item {
        if (self.itemOf(index)) |item| return item;
        const place: u32 = self.free_items.pop() orelse place: {
            // Room for each to be free (`freeBox`).
            try self.free_items.ensureTotalCapacity(allocator, self.items.items.len + 1);
            _ = try self.items.addOne(allocator);
            break :place @intCast(self.items.items.len - 1);
        };
        // (What was laid out in it before said nothing to nobody.)
        self.items.items[place] = .{ .reads_height = self.get(index).flags.laid_out or self.holdsLaidOut(index) };
        self.get(index).fragment_start = place + 1;
        return &self.items.items[place];
    }

    /// Whether something in box `index` that a percentage of its height may be of was laid
    /// out already: what an anonymous block or an inline box holds is among that.
    fn holdsLaidOut(self: *const Tree, index: Index) bool {
        var at = self.get(index).first_child;
        while (at != none) {
            const box = self.get(at);
            if (box.flags.laid_out) return true;
            if ((box.kind == .anonymous_block or box.kind == .inline_box) and box.first_child != none) {
                at = box.first_child;
                continue;
            }
            while (at != index and self.get(at).next_sibling == none) at = self.get(at).parent;
            if (at == index) return false;
            at = self.get(at).next_sibling;
        }
        return false;
    }

    /// Something in box `index` is another one, or it is itself: it is laid out
    /// again whatever it is offered, and what it answered as an item is old.
    pub fn mark(self: *Tree, index: Index) void {
        self.get(index).flags.needs_layout = true;
        if (self.itemOf(index)) |item| {
            item.widths_hold = false;
            item.measure_holds = false;
            item.across = .{};
        }
    }

    /// What the items around box `index` answered, itself among them, is old.
    pub fn outdateAround(self: *Tree, index: Index) void {
        if (self.items.items.len == 0) return;
        var at = index;
        while (at != none) : (at = self.get(at).parent) if (self.itemOf(at)) |item| {
            item.widths_hold = false;
            item.measure_holds = false;
            item.across = .{};
        };
    }

    /// Box `index` is in another one now: it is laid out again, and where that comes
    /// before the layout of this one (incremental.zig `climb`), asked for the first
    /// baseline, as every box is that nobody asked yet. What the one before asked for
    /// is nothing that this one knows of (`More.asked_inside`; GitHub #1276), nor what
    /// it was answered as its item.
    pub fn putElsewhere(self: *Tree, allocator: Allocator, index: Index) void {
        self.mark(index);
        const box = self.get(index);
        box.more.asked = .first;
        // (Out of its grid it has tracks of its own: CSS Grid 2 9. What is in it, where its lines run another way than those around it, was laid out in those that it was handed.)
        if (self.subgrids.count() != 0) {
            const inside = subgrid_mod.Inside.of(self, index).box;
            if (self.subgrids.contains(inside)) {
                self.dropSubgrid(allocator, inside);
                self.mark(inside);
            }
        }
        if (self.itemOf(index) == null) return;
        self.free_items.appendAssumeCapacity(box.fragment_start - 1);
        box.fragment_start = 0;
        self.dropAnswers(allocator, index);
    }

    fn dropAnswers(self: *Tree, allocator: Allocator, index: Index) void {
        if (self.answers.count() == 0) return;
        const kept = self.answers.getPtr(index) orelse return;
        kept.deinit(allocator);
        _ = self.answers.swapRemove(index);
    }

    /// The answers that are kept of item `index`, for one more.
    pub fn answersOf(self: *Tree, allocator: Allocator, index: Index) Allocator.Error!*Answers {
        const kept = try self.answers.getOrPut(allocator, index);
        if (!kept.found_existing) kept.value_ptr.* = .{};
        return kept.value_ptr;
    }

    /// The same, null where there is none.
    pub inline fn keptAnswers(self: *Tree, index: Index) ?*Answers {
        return if (self.answers.count() == 0) null else self.answers.getPtr(index);
    }

    /// Item `index` has the widths as its last answer that it gave for `heights`, if they are
    /// kept.
    pub fn recallWidths(self: *Tree, index: Index, heights: *const Item.Heights) bool {
        const kept = self.keptAnswers(index) orelse return false;
        const item = self.itemOf(index).?;
        for (kept.widths.items) |*one| if (one.of.eql(heights)) {
            const found = one.*;
            one.* = .{ .of = item.widths_of, .least = item.least, .most = item.most };
            item.widths_of = found.of;
            item.least = found.least;
            item.most = found.most;
            return true;
        };
        return false;
    }

    /// The same of its measures, for what `question` asks.
    pub fn recallMeasure(self: *Tree, index: Index, question: *const Item.Measure) bool {
        const kept = self.keptAnswers(index) orelse return false;
        for (kept.measures.items) |*one| if (one.isOf(question)) {
            std.mem.swap(Item.Measure, one, &self.itemOf(index).?.measured);
            return true;
        };
        return false;
    }

    /// And of how wide it was as high as its container made it.
    pub fn recallAcross(self: *Tree, index: Index, question: *const Item.Across) bool {
        const kept = self.keptAnswers(index) orelse return false;
        const item = self.itemOf(index).?;
        if (std.math.isNan(item.across.height)) return false;
        for (kept.across.items) |*one| if (one.isOf(question)) {
            std.mem.swap(Item.Across, one, &item.across);
            return true;
        };
        return false;
    }

    /// Whether nothing in an element of that style has a box, for the element skips its contents.
    pub fn skips(self: *const Tree, style: *const LayoutStyle) bool {
        return style.content_visibility_hidden and !self.lays_out_skipped;
    }

    /// Whether nobody sees what is in ::details-content of `index`, a details element that has a style for that. (APPROXIMATION: of an element with a box.)
    pub fn skipsHolder(self: *const Tree, index: Index) bool {
        var it = self.children(self.insideOf(index));
        while (it.next()) |at| if (self.get(at).node_kind == .details_content) return self.get(at).style.content_visibility_hidden;
        return false;
    }

    /// Whether `index` is in contents that a box around it skips.
    pub fn isSkipped(self: *const Tree, index: Index) bool {
        if (!self.lays_out_skipped) return false;
        var at = self.get(index).parent;
        while (at != none) : (at = self.get(at).parent) if (self.get(at).style.content_visibility_hidden) return true;
        return false;
    }

    pub fn of(self: *const Tree, node: LayoutNode) ?Index {
        return self.by_node.get(node.id);
    }

    /// How many boxes `index` is in, of those that `max_depth` counts.
    pub fn nesting(self: *const Tree, index: Index) u32 {
        var boxes: u32 = 0;
        var at = self.get(index).parent;
        while (at != none) : (at = self.get(at).parent) boxes += @intFromBool(self.get(at).isCounted());
        return boxes;
    }

    /// The node whose box holds `index`'s level: `index`'s own, or past an
    /// anonymous box (a customizable select's picker) its nearest
    /// ancestor's; 0 for none.
    pub fn levelNode(self: *const Tree, index: Index) u64 {
        var at = index;
        while (at != none) : (at = self.get(at).parent) {
            const node = self.get(at).node;
            if (node.id != 0 and !self.get(at).isWrapper()) return node.id;
        }
        return 0;
    }

    pub fn fragmentsOf(self: *const Tree, box: *const Box) []platform.Rect {
        // A box with none keeps no place in the list (compactFragments).
        if (box.fragment_count == 0) return &.{};
        return self.fragments.items[box.fragment_start..][0..box.fragment_count];
    }

    /// How large box `index` is: one that is in several columns as high as its pieces together
    /// (columns.zig).
    pub fn sizeOf(self: *const Tree, index: Index) callconv(hot) platform.Size {
        if (self.pieces.count() != 0) if (self.pieces.getPtr(index)) |pieces| return .{ .width = pieces.width, .height = pieces.height };
        const box = self.get(index);
        return .{ .width = box.width, .height = box.height };
    }

    /// Where the pieces of box `index` are that is in several columns, from its corner; null for
    /// any other box.
    pub fn piecesOf(self: *const Tree, index: Index) callconv(hot) ?[]const platform.Rect {
        if (self.pieces.count() == 0) return null;
        const pieces = self.pieces.getPtr(index) orelse return null;
        return if (pieces.rects.len != 0) pieces.rects else null;
    }

    pub fn children(self: *const Tree, parent: Index) ChildIterator {
        return .{ .tree = self, .at = self.get(parent).first_child };
    }

    /// The boxes that are not free.
    pub fn liveCount(self: *const Tree) usize {
        return self.boxes.items.len - self.free.items.len;
    }

    /// A slot for `box`: a freed one, or a new one at the list's end.
    pub fn add(self: *Tree, allocator: Allocator, box: Box) Allocator.Error!Index {
        if (self.free.pop()) |index| {
            self.boxes.items[index] = box;
            self.ways.forget(index);
            return index;
        }
        const index: Index = @intCast(self.boxes.items.len);
        // Room on the free list for every slot there is: freeing a box then
        // never allocates.
        try self.free.ensureTotalCapacity(allocator, self.boxes.items.len + 1);
        if (self.keeps_lefts) try self.lefts.resize(allocator, self.boxes.items.len + 1);
        if (self.keeps_tops) try self.tops.resize(allocator, self.boxes.items.len + 1);
        try self.ways.makeRoom(allocator, self.boxes.items.len + 1);
        try self.boxes.append(allocator, box);
        self.ways.forget(index);
        return index;
    }

    /// The tree has a box from now on that is scrolled from its right edge (`left`),
    /// or from its bottom one (`up`): how far to that side its boxes reach is kept
    /// too (`lefts`, `tops`), and no extent read so far knows it.
    pub noinline fn keepNear(self: *Tree, allocator: Allocator, to_left: bool, up: bool) Allocator.Error!void {
        const more_lefts = to_left and !self.keeps_lefts;
        const more_tops = up and !self.keeps_tops;
        if (!more_lefts and !more_tops) return;
        if (more_lefts) try self.lefts.resize(allocator, self.boxes.items.len);
        if (more_tops) try self.tops.resize(allocator, self.boxes.items.len);
        if (more_lefts) self.keeps_lefts = true;
        if (more_tops) self.keeps_tops = true;
        self.outdateOverflow();
    }

    /// No box's extent is as it was.
    pub fn outdateOverflow(self: *Tree) void {
        self.reaches_known = false;
        for (self.boxes.items) |*box| box.flags.overflow_valid = false;
    }

    /// Boxes are elsewhere than `hit_map` has them.
    pub fn forgetPlaces(self: *Tree, allocator: Allocator) void {
        if (self.hit_map) |map| {
            map.deinit(allocator);
            allocator.destroy(map);
        }
        self.hit_map = null;
    }

    pub fn invalidatePaintOrder(self: *Tree, allocator: Allocator) void {
        self.forgetPlaces(allocator);
        if (self.paint_order) |order| allocator.free(order);
        self.paint_order = null;
        dropping.all(&self.top_order);
        dropping.all(&self.animated);
        dropping.all(&self.animated_boxes);
        dropping.all(&self.captured);
        dropping.all(&self.captured_boxes);
        self.shows_captured = none;
        allocator.free(self.parted_order);
        self.parted_order = &.{};
        self.uncaptured = &.{};
    }

    /// `parted_order` of `paint_order`, which is made.
    pub fn partOrder(self: *Tree, allocator: Allocator) Allocator.Error!void {
        const all = self.captured_boxes.count();
        if (all == 0) return;
        const order = self.paint_order.?;
        // Of each box whose it is, 0 for the page's own; and how many each has.
        const owners = try allocator.alloc(u32, order.len);
        defer allocator.free(owners);
        const ends = try allocator.alloc(usize, all + 1);
        defer allocator.free(ends);
        @memset(ends, 0);
        for (order, owners) |index, *owner| {
            owner.* = if (self.capturedAround(index)) |at| @intCast(at + 1) else 0;
            ends[owner.*] += 1;
        }
        const out = try allocator.alloc(Index, order.len);
        allocator.free(self.parted_order);
        self.parted_order = out;
        var from: usize = 0;
        for (ends, 0..) |*end, i| {
            const some = out[from..][0..end.*];
            if (i == 0) self.uncaptured = some else self.captured_boxes.values()[i - 1] = some;
            from += end.*;
            end.* = from - end.*;
        }
        for (order, owners) |index, owner| {
            out[ends[owner]] = index;
            ends[owner] += 1;
        }
    }

    /// Which of `captured_boxes` box `index` is shown in, by its place there.
    fn capturedAround(self: *const Tree, index: Index) ?usize {
        var at = index;
        while (at != none and at != self.shows_captured) : (at = self.get(at).parent) if (self.captured_boxes.getIndex(at)) |i| return i;
        return null;
    }

    /// Whether what is in box `index` is one picture, for its style, for what is animated on its element or for where that is shown.
    pub fn isLayered(self: *const Tree, index: Index) bool {
        const box = self.get(index);
        if (box.kind == .text) return false;
        return box.style.stacks or (self.animated_boxes.count() != 0 and self.animated_boxes.contains(index)) or (self.captured_boxes.count() != 0 and self.captured_boxes.contains(index));
    }

    /// Whether box `index` is shown in a picture, and not here: it is of an element that is captured, or in one (LayoutSource.captured).
    pub fn isCaptured(self: *const Tree, index: Index) bool {
        return self.captured_boxes.count() != 0 and self.capturedAround(index) != null;
    }

    /// Append `child` (unlinked) as `parent`'s last child.
    pub fn link(self: *Tree, parent: Index, child: Index) void {
        const p = self.get(parent);
        const c = self.get(child);
        c.parent = parent;
        c.next_sibling = none;
        if (p.last_child == none) {
            p.first_child = child;
        } else {
            self.get(p.last_child).next_sibling = child;
        }
        p.last_child = child;
        if (c.out_of_flow.isPositioned() or self.ways.passes(child)) self.tellWay(parent, child);
    }

    /// Box `child`, which is positioned or on the way of one that is, is in `parent` now: the boxes further up are on that way too, to the one that holds it.
    pub noinline fn tellWay(self: *Tree, parent: Index, child: Index) void {
        const own = self.get(child);
        var absolute = own.out_of_flow == .absolute or (self.ways.absolute.isSet(child) and !own.endsWay());
        // (Few are fixed: what holds one is asked of it, and it is looked for in all that it is in.)
        const fixed = (own.out_of_flow.isPositioned() and own.out_of_flow != .absolute) or self.ways.fixed.isSet(child);
        var at = parent;
        while (at != none and (absolute or fixed)) : (at = self.get(at).parent) {
            // (What is on one already has told those around it.)
            if ((!absolute or self.ways.absolute.isSet(at)) and (!fixed or self.ways.fixed.isSet(at))) return;
            if (absolute) self.ways.absolute.set(at);
            if (fixed) self.ways.fixed.set(at);
            if (self.get(at).endsWay()) absolute = false;
        }
    }

    /// Link `child` (unlinked) under `parent` right after `anchor`, one of
    /// `parent`'s children - or first when `anchor` is `none`.
    pub fn linkAfter(self: *Tree, parent: Index, anchor: Index, child: Index) void {
        const p = self.get(parent);
        const c = self.get(child);
        c.parent = parent;
        defer if (c.out_of_flow.isPositioned() or self.ways.passes(child)) self.tellWay(parent, child);
        if (anchor == none) {
            c.next_sibling = p.first_child;
            p.first_child = child;
            if (p.last_child == none) p.last_child = child;
            return;
        }
        const a = self.get(anchor);
        c.next_sibling = a.next_sibling;
        a.next_sibling = child;
        if (p.last_child == anchor) p.last_child = child;
    }

    /// Take `child` out of its parent's children (a walk of them: the list
    /// is singly linked - a box is 224 bytes, and a back link would make it
    /// 232). Answers the child before it, `none` when it was first.
    pub fn unlink(self: *Tree, child: Index) Index {
        const parent = self.get(child).parent;
        const p = self.get(parent);
        var before: Index = none;
        var at = p.first_child;
        while (at != child) {
            before = at;
            at = self.get(at).next_sibling;
        }
        const next = self.get(child).next_sibling;
        if (before == none) p.first_child = next else self.get(before).next_sibling = next;
        if (p.last_child == child) p.last_child = before;
        self.get(child).next_sibling = none;
        self.get(child).parent = none;
        return before;
    }

    /// Free `index` and its subtree: their styles released, their natural
    /// sizes freed, their nodes' entries and positioned records removed,
    /// their fragments garbage. The caller unlinks `index` from its parent.
    pub fn freeSubtree(self: *Tree, allocator: Allocator, index: Index) void {
        var child = self.get(index).first_child;
        while (child != none) {
            const next = self.get(child).next_sibling;
            self.freeSubtree(allocator, child);
            child = next;
        }
        self.freeBox(allocator, index);
    }

    /// What replaced box `index` is sized from: of a select how wide its labels are
    /// too, which are measured when it is laid out for the first time, and again once
    /// one of them or their font was another (`relabel`).
    pub fn naturalOf(self: *Tree, reader: source_mod.Reader, index: Index) Allocator.Error!?platform.NaturalSize {
        const own = self.naturals.getPtr(index) orelse return null;
        const box = self.get(index);
        if (box.replaced == .select and !own.has_width) {
            own.width, own.height = replaced_mod.widthOfLabels(box, if (box.style.text_transform == .none) reader.text(box.node) else reader.shownText(box.node, .none).shown);
            own.has_width = true;
            self.measured_labels += 1;
        }
        return own.*;
    }

    /// The labels of `index`, where it is a select, are to be measured again. (Any other box keeps its natural width: that is its picture's, and
    /// nobody would ask for it again, GitHub #1640.)
    pub fn relabel(self: *Tree, index: Index) void {
        if (self.fitted.count() != 0) _ = self.fitted.swapRemove(index);
        if (self.get(index).replaced != .select) return;
        if (self.naturals.getPtr(index)) |own| own.has_width = false;
    }

    fn freeBox(self: *Tree, allocator: Allocator, index: Index) void {
        const box = self.get(index);
        if (box.flags.free) return;
        const is_list = box.html_role == .list_box;
        if (box.replaced != .no or is_list) _ = self.naturals.swapRemove(index);
        if (self.fitted.count() != 0) _ = self.fitted.swapRemove(index);
        if (box.replaced == .select or is_list) self.selects -= 1;
        if (is_list) self.list_boxes -= 1;
        if (box.flags.offset) _ = self.offsets.swapRemove(index);
        if (box.flags.block_line) self.dropLineArea(allocator, index);
        if (box.more.contents_shifted) _ = self.content_shifts.swapRemove(index);
        switch (box.html_role) {
            .fieldset => _ = self.legend_rooms.swapRemove(index),
            .turned => {
                _ = self.legend_rooms.swapRemove(index);
                self.dropFormula(allocator, index);
            },
            .formula, .space => self.dropFormula(allocator, index),
            else => {},
        }
        if (box.kind == .text and self.text_cuts.count() != 0) _ = self.text_cuts.swapRemove(index);
        if (box.node_kind == .first_letter) _ = self.initials.swapRemove(index);
        if (self.hasArranged() and arranges(box.style)) self.arranged +%= 1;
        if (box.flags.beside_floats) {
            _ = self.rooms.swapRemove(index);
            _ = self.trimmed.swapRemove(index);
        }
        // `keepItem` made room.
        if (self.itemOf(index) != null) {
            self.free_items.appendAssumeCapacity(box.fragment_start - 1);
            self.dropAnswers(allocator, index);
        }
        self.dropContentEnd(index);
        self.showAll(index);
        self.dropLineTops(allocator, index);
        self.dropGridLines(allocator, index);
        self.dropSubgrid(allocator, index);
        if (self.percent_tables.count() != 0) _ = self.percent_tables.swapRemove(index);
        if (self.has_columns) {
            if (self.columns.contains(index)) self.containers_moved = true;
            self.dropColumns(allocator, index);
        }
        if (self.across.count() != 0) _ = self.across.swapRemove(index);
        if (box.isSizeContainer()) {
            self.noteSized(index);
            self.containers -= 1;
        }
        self.styles.release(allocator, box.style);
        self.freePart(allocator, index);
        if (box.node.id != 0) if (self.by_node.get(box.node.id)) |at| {
            if (at == index) _ = self.by_node.remove(box.node.id);
        };
        if (box.out_of_flow.isPositioned()) _ = self.positioned.swapRemove(index);
        if (self.sticky.count() != 0) _ = self.sticky.swapRemove(index);
        if (self.anchors.named.count() + self.anchors.anchored.count() != 0) self.anchors.drop(index);
        if (self.markers.count() != 0) _ = self.markers.swapRemove(index);
        if (box.isDrawing()) _ = self.drawings.swapRemove(index);
        // A positioned box met in this box's flow keeps its record until its
        // own box goes or its next static position replaces it.
        self.fragment_garbage += box.fragment_count;
        if (self.root == index) self.root = none;
        // (It is measured before each read of its scroll sizes, and so is nobody's answer. But no place of a box that is gone is kept: `strayPlace`.)
        if (self.control) |control| if (control.index == index) {
            self.control = null;
        };
        box.* = .{ .node = .none, .node_kind = .none, .kind = .text, .style = undefined, .flags = .{ .free = true } };
        // `add` made room for every slot.
        self.free.appendAssumeCapacity(index);
    }

    /// What is known of `index`, an element of a formula; null for any other box. (For as long as no box is made.)
    pub fn formulaOf(self: *const Tree, index: Index) ?*math.Record {
        return (self.formulas orelse return null).records.getPtr(index);
    }

    /// Box `index` is that of an element of a formula which says `facts`.
    pub noinline fn keepFormula(self: *Tree, allocator: Allocator, index: Index, facts: *const platform.LayoutMath) Allocator.Error!void {
        try (try self.formulasHere(allocator)).records.put(allocator, index, .{ .facts = facts.* });
    }

    /// `formulas`, from now on.
    pub fn formulasHere(self: *Tree, allocator: Allocator) Allocator.Error!*math.Formulas {
        if (self.formulas) |formulas| return formulas;
        const made = try allocator.create(math.Formulas);
        made.* = .{};
        self.formulas = made;
        return made;
    }

    fn dropFormula(self: *Tree, allocator: Allocator, index: Index) void {
        if (self.formulas) |formulas| formulas.remove(allocator, index);
    }

    /// What is kept beside a table and its parts goes with their boxes.
    fn freePart(self: *Tree, allocator: Allocator, index: Index) void {
        if (self.spans.count() != 0) _ = self.spans.swapRemove(index);
        if (self.captions.count() != 0) _ = self.captions.swapRemove(index);
        if (self.collapsing.count() != 0) _ = self.collapsing.swapRemove(index);
        if (self.node_styles.count() != 0) if (self.node_styles.fetchSwapRemove(index)) |own| self.styles.release(allocator, own.value);
    }

    /// Whether a scroll moves some box to another place than what is around it (sticky.zig).
    pub fn isStuck(self: *const Tree) callconv(hot) bool {
        return self.sticky.count() + self.anchors.anchored.count() != 0;
    }

    /// The style of box `index`'s node, whatever its borders have come to.
    pub fn nodeStyle(self: *const Tree, index: Index) *const LayoutStyle {
        if (self.node_styles.count() != 0) if (self.node_styles.get(index)) |own| return own;
        return self.get(index).style;
    }

    /// Box `index` is laid out with `style`, a reference that it takes, and its node's stays what it is.
    pub fn useStyle(self: *Tree, allocator: Allocator, index: Index, style: *const LayoutStyle) Allocator.Error!void {
        errdefer self.styles.release(allocator, style);
        const box = self.get(index);
        const own = try self.node_styles.getOrPut(allocator, index);
        // (The first time the box's reference is the node's from then on.)
        if (!own.found_existing) own.value_ptr.* = box.style else self.styles.release(allocator, box.style);
        box.style = style;
        if (style != own.value_ptr.*) return;
        self.styles.release(allocator, own.value_ptr.*);
        self.node_styles.swapRemoveAt(own.index);
    }

    /// Box `index` is laid out with its node's style again.
    pub fn useNodeStyle(self: *Tree, allocator: Allocator, index: Index) void {
        if (self.node_styles.count() == 0) return;
        const own = self.node_styles.fetchSwapRemove(index) orelse return;
        self.styles.release(allocator, self.get(index).style);
        self.get(index).style = own.value;
    }

    /// How high the captions of table `index` are, above it and below.
    pub fn captionsOf(self: *const Tree, index: Index) [2]f64 {
        return if (self.captions.count() == 0) @splat(0) else self.captions.get(index) orelse @splat(0);
    }

    /// Over how many columns and rows cell or column `index` is.
    pub fn spanOf(self: *const Tree, index: Index) Span {
        return if (self.spans.count() == 0) .{} else self.spans.get(index) orelse .{};
    }

    /// The table that box `index` is a part of, or that it is; null for any other box.
    pub fn tableOf(self: *const Tree, index: Index) ?Index {
        var at = index;
        while (true) {
            switch (self.get(at).part()) {
                .none => return null,
                .table => return at,
                else => {},
            }
            at = self.get(at).parent;
        }
    }

    /// Whether box `index` is in box `outer` and goes with it: nothing around it there is positioned in a box beyond that.
    pub fn isHeldIn(self: *const Tree, index: Index, outer: Index) bool {
        var at = index;
        var holder = none;
        while (at != none) : (at = self.get(at).parent) {
            if (at == holder) holder = none;
            if (at == outer) return holder == none;
            if (holder == none and self.get(at).out_of_flow.isPositioned()) {
                holder = self.containingBlock(at);
                if (holder == none) return false;
            }
        }
        return false;
    }

    /// The borders of the table of box `index`, which is another part of it now, or whose table has other parts, collapse again.
    pub fn collapseAgain(self: *Tree, index: Index) void {
        if (self.collapsing.count() == 0) return;
        const stale = self.collapsing.getPtr(self.tableOf(index) orelse return) orelse return;
        stale.* = true;
    }

    /// The boxes in `level`'s, those that a box of nobody is around among them (`Box.isWrapper`).
    pub fn boxesOf(self: *const Tree, level: Index) LevelIterator {
        return .{ .tree = self, .level = level, .at = self.get(level).first_child };
    }

    /// Size container `index` was laid out, or goes: the source is told how
    /// large it is. (`keepContainer` made room.)
    pub fn noteSized(self: *Tree, index: Index) void {
        const box = self.get(index);
        if (box.more.sized) return;
        box.more.sized = true;
        self.sized.appendAssumeCapacity(box.node);
    }

    /// `index` is a new box of a size container, `empty` when nothing that is in
    /// the element has a box. Each one there is takes a place in `sized` once
    /// between two times that the source is told.
    fn keepContainer(self: *Tree, allocator: Allocator, index: Index, empty: bool) Allocator.Error!void {
        try self.sized.ensureTotalCapacity(allocator, self.sized.items.len + self.containers + 1);
        self.containers += 1;
        if (!self.defers or empty) return;
        if (self.said) |said| if (said.contains(self.get(index).node.id)) return;
        try self.waiting.append(allocator, self.get(index).node);
        self.get(index).more.waits = true;
    }

    /// Point `box`'s fragments at `count` slots: its own while they are
    /// enough, else new ones at the list's end (the old ones garbage).
    pub fn reserveFragments(self: *Tree, allocator: Allocator, index: Index, count: u32) Allocator.Error![]platform.Rect {
        const box = self.get(index);
        if (count == 0) {
            self.fragment_garbage += box.fragment_count;
            box.fragment_start = 0;
            box.fragment_count = 0;
            return &.{};
        }
        if (count <= box.fragment_count) {
            self.fragment_garbage += box.fragment_count - count;
            box.fragment_count = count;
            if (self.has_runs) @memset(self.runs.items[box.fragment_start..][0..count], .{});
            return self.fragments.items[box.fragment_start..][0..count];
        }
        const start: u32 = @intCast(self.fragments.items.len);
        if (self.has_runs) try self.runs.appendNTimes(allocator, .{}, count);
        errdefer if (self.has_runs) self.runs.shrinkRetainingCapacity(start);
        try self.fragments.resize(allocator, self.fragments.items.len + count);
        const b = self.get(index);
        self.fragment_garbage += b.fragment_count;
        b.fragment_start = start;
        b.fragment_count = count;
        return self.fragments.items[start..][0..count];
    }

    /// The `TextRun`s of the fragments of text box `index`, which were reserved.
    pub fn setRuns(self: *Tree, allocator: Allocator, index: Index, runs: []const TextRun) Allocator.Error!void {
        if (!self.has_runs) {
            try self.runs.resize(allocator, self.fragments.items.len);
            @memset(self.runs.items, .{});
            self.has_runs = true;
        }
        const box = self.get(index);
        @memcpy(self.runs.items[box.fragment_start..][0..box.fragment_count], runs);
    }

    /// Null for a text on lines that are in the order of the page.
    pub fn runsOf(self: *const Tree, index: Index) ?[]const TextRun {
        const box = self.get(index);
        if (!self.has_runs or box.fragment_count == 0) return null;
        const own = self.runs.items[box.fragment_start..][0..box.fragment_count];
        return if (own[0].last == 0) null else own;
    }

    /// `line_tops` of block container `index`: `count` of them, for the caller to write.
    pub fn setLineTops(self: *Tree, allocator: Allocator, index: Index, count: usize) Allocator.Error![]f64 {
        const entry = try self.line_tops.getOrPut(allocator, index);
        if (!entry.found_existing) entry.value_ptr.* = &.{};
        if (entry.value_ptr.len != count) {
            errdefer self.dropLineTops(allocator, index);
            const tops = try allocator.alloc(f64, count);
            allocator.free(entry.value_ptr.*);
            entry.value_ptr.* = tops;
        }
        return entry.value_ptr.*;
    }

    pub inline fn dropLineTops(self: *Tree, allocator: Allocator, index: Index) void {
        if (self.line_tops.count() != 0) if (self.line_tops.fetchSwapRemove(index)) |entry| allocator.free(entry.value);
    }

    /// `grid_lines` of `index`, which the tree has from here on.
    pub fn keepGridLines(self: *Tree, allocator: Allocator, index: Index, lines: grid_mod.Kept) Allocator.Error!void {
        const entry = try self.grid_lines.getOrPut(allocator, index);
        if (entry.found_existing) entry.value_ptr.deinit(allocator);
        entry.value_ptr.* = lines;
    }

    pub fn dropGridLines(self: *Tree, allocator: Allocator, index: Index) void {
        if (self.grid_lines.count() != 0) if (self.grid_lines.fetchSwapRemove(index)) |entry| entry.value.deinit(allocator);
        if (self.flex_lines.count() != 0) if (self.flex_lines.fetchSwapRemove(index)) |entry| entry.value.deinit(allocator);
    }

    /// `subgrids` of `index`, new where it was none before.
    pub fn subgridOf(self: *Tree, allocator: Allocator, index: Index) Allocator.Error!*subgrid_mod.Kept {
        const entry = try self.subgrids.getOrPut(allocator, index);
        if (!entry.found_existing) entry.value_ptr.* = .{};
        return entry.value_ptr;
    }

    pub fn dropSubgrid(self: *Tree, allocator: Allocator, index: Index) void {
        if (self.subgrids.count() != 0) if (self.subgrids.fetchSwapRemove(index)) |entry| {
            var kept = entry.value;
            kept.deinit(allocator);
        };
    }

    /// What `index` was told as a subgrid, as a number; 0 for one that is none.
    pub fn subgridNumber(self: *const Tree, index: Index) callconv(hot) u64 {
        if (self.subgrids.count() == 0) return 0;
        return if (self.subgrids.getPtr(subgrid_mod.Inside.of(self, index).box)) |kept| kept.number() else 0;
    }

    /// `flex_lines` of `index`, which the tree has from here on.
    pub fn keepFlexLines(self: *Tree, allocator: Allocator, index: Index, lines: gaps_mod.Lines) Allocator.Error!void {
        const entry = try self.flex_lines.getOrPut(allocator, index);
        if (entry.found_existing) entry.value_ptr.deinit(allocator);
        entry.value_ptr.* = lines;
    }

    fn dropFirstLines(self: *Tree, allocator: Allocator) void {
        for (self.first_lines.values()) |*kept| kept.deinit(self, allocator);
        self.first_lines.clearRetainingCapacity();
        self.under.clearRetainingCapacity();
    }

    /// Whether what is in a box with `style` is parted or put elsewhere once all of it has its boxes: for its ::first-letter, for its ::first-line, or in a ruby.
    fn arranges(style: *const LayoutStyle) bool {
        return style.first_letter != .as_it_is or style.has_first_line or ruby.isOf(&style.display);
    }

    pub fn hasArranged(self: *const Tree) bool {
        return self.has_letters or self.has_first_lines or self.has_rubies;
    }

    /// Whether box `index` is one of these, or is in one: what changes in it may have another box arranged otherwise.
    pub noinline fn isInArranged(self: *const Tree, index: Index) bool {
        var at = index;
        while (at != none) : (at = self.get(at).parent) if (arranges(self.get(at).style)) return true;
        // (A ruby of nobody around bases that stand here by themselves: ruby.zig `wrap`.)
        return index != none and self.has_rubies and self.holdsLooseParts(index);
    }

    /// (A block of nobody may be around that ruby.)
    fn holdsLooseParts(self: *const Tree, index: Index) bool {
        var it = self.children(index);
        while (it.next()) |child| {
            const box = self.get(child);
            if (box.node.id == 0 and box.kind != .text and (arranges(box.style) or self.holdsLooseParts(child))) return true;
        }
        return false;
    }

    /// `style` is box `index`'s from now on.
    pub fn hearColumns(self: *Tree, allocator: Allocator, index: Index, style: *const LayoutStyle) Allocator.Error!void {
        if (columns_mod.asksFor(style)) {
            self.has_columns = true;
            self.containers_moved = true;
        }
        if (style.display.box == .normal and style.display.outer == .run_in) self.has_run_ins = true;
        if (arranges(style)) {
            self.arranged +%= 1;
            if (ruby.isOf(&style.display)) self.has_rubies = true;
            if (style.first_letter != .as_it_is) self.has_letters = true;
            if (style.has_first_line) self.has_first_lines = true;
        }
        if (style.anchors != null or self.anchors.named.count() + self.anchors.anchored.count() != 0) try anchors_mod.hear(self, allocator, index, style);
        if (style.column_span or style.break_before != .auto or style.break_after != .auto) self.breaks_columns = true;
        if (style.column_span) {
            const kept = try self.across.getOrPut(allocator, index);
            if (!kept.found_existing) kept.value_ptr.* = none;
        }
    }

    /// What there is of columns, and nothing of it is shared out.
    fn clearColumns(self: *Tree, allocator: Allocator) void {
        for (self.columns.values()) |*kept| kept.deinit(allocator);
        self.columns.clearRetainingCapacity();
        for (self.line_boxes.values()) |own| allocator.free(own);
        self.line_boxes.clearRetainingCapacity();
        self.pieces.clearRetainingCapacity();
        self.line_places.clearRetainingCapacity();
        self.repeats.clearRetainingCapacity();
        self.shared.clearRetainingCapacity();
        self.across.clearRetainingCapacity();
    }

    /// `line_boxes` of block container `index`, which the tree has from here on.
    pub fn keepLineBoxes(self: *Tree, allocator: Allocator, index: Index, lines: []columns_mod.LineBox) Allocator.Error!void {
        const entry = try self.line_boxes.getOrPut(allocator, index);
        if (entry.found_existing) allocator.free(entry.value_ptr.*);
        entry.value_ptr.* = lines;
    }

    /// Box `index` is no multi-column container any more, nor has it lines, until its layout
    /// says so; or it goes.
    pub noinline fn dropColumns(self: *Tree, allocator: Allocator, index: Index) void {
        if (self.columns.fetchSwapRemove(index)) |entry| {
            var kept = entry.value;
            kept.deinit(allocator);
        }
        if (self.line_boxes.fetchSwapRemove(index)) |entry| allocator.free(entry.value);
    }

    /// Drop the fragment slots no box uses once they are more than half
    /// the list: each box's fragments copied, in box order, to a list of
    /// the live ones' size.
    pub fn compactFragments(self: *Tree, allocator: Allocator) Allocator.Error!void {
        if (self.fragment_garbage == 0 or self.fragment_garbage < self.compact_at or self.fragment_garbage * 2 < self.fragments.items.len) return;
        var fresh: std.ArrayList(platform.Rect) = .empty;
        errdefer fresh.deinit(allocator);
        try fresh.ensureTotalCapacity(allocator, self.fragments.items.len - self.fragment_garbage);
        var fresh_runs: std.ArrayList(TextRun) = .empty;
        errdefer fresh_runs.deinit(allocator);
        if (self.has_runs) try fresh_runs.ensureTotalCapacity(allocator, fresh.capacity);
        for (self.boxes.items) |*box| {
            // One with none points nowhere: where it pointed is gone. (A frame has
            // the place of its record there.)
            if (box.flags.free or box.fragment_count == 0) {
                if (!box.isFrame()) box.fragment_start = 0;
                continue;
            }
            const start: u32 = @intCast(fresh.items.len);
            fresh.appendSliceAssumeCapacity(self.fragments.items[box.fragment_start..][0..box.fragment_count]);
            if (self.has_runs) fresh_runs.appendSliceAssumeCapacity(self.runs.items[box.fragment_start..][0..box.fragment_count]);
            box.fragment_start = start;
        }
        self.fragments.deinit(allocator);
        self.fragments = fresh;
        self.runs.deinit(allocator);
        self.runs = fresh_runs;
        self.fragment_garbage = 0;
    }

    /// The element a box stands for in hit testing: itself for an element,
    /// the originating element for a pseudo-element's box, the parent
    /// element for text and an anonymous box - the nearest element box at or
    /// above it (8 bytes a box less than keeping it). `.none` for none.
    pub fn elementOf(self: *const Tree, index: Index) LayoutNode {
        var at = index;
        while (at != none) {
            const box = self.get(at);
            if (box.node_kind == .element) return box.node;
            at = box.parent;
        }
        return .none;
    }

    /// The text box of `index`, a Text node's box or a pseudo-element's, whose text
    /// is in it: the first one of those that pictures stand between.
    pub fn textOn(self: *const Tree, index: Index) ?Index {
        return switch (self.get(index).node_kind) {
            .text => index,
            .before, .after, .marker, .checkmark, .picker_icon, .legend => self.textIn(index),
            else => null,
        };
    }

    /// The box of a ::first-letter that text box `index` is in.
    pub fn letterAround(self: *const Tree, index: Index) ?Index {
        if (self.text_cuts.count() == 0) return null;
        const around = self.get(index).parent;
        return if (around != none and self.get(around).node_kind == .first_letter) around else null;
    }

    /// Where in its text begins what text box `index` shows, where that is a part of it.
    pub fn startOf(self: *const Tree, index: Index) usize {
        return if (self.text_cuts.getPtr(index)) |cut| cut.from else 0;
    }

    /// The box that shows the letter at `offset` of the text whose first box is `index`: the last one, if the text ends there.
    pub fn cutAt(self: *const Tree, index: Index, offset: usize) Index {
        var at = index;
        while (self.text_cuts.getPtr(at)) |cut| : (at = cut.next) if (offset < cut.to or cut.next == none) return at;
        return at;
    }

    /// The first text box in `index`, which has nothing but what is written in it (`Builder.write`): what comes after it there, if anything,
    /// `following` has.
    pub fn textIn(self: *const Tree, index: Index) ?Index {
        var at = self.get(index).first_child;
        while (at != none) : (at = self.following(at, index)) if (self.get(at).kind == .text) return at;
        return null;
    }

    /// Whether box `index` is in the popup of a select.
    pub fn isInPicker(self: *const Tree, index: Index) bool {
        var at = index;
        while (at != none) : (at = self.get(at).parent) if (self.get(at).node_kind == .picker) return true;
        return false;
    }

    /// The list box that `index` is, or is in; `none` in a page without one.
    pub fn listBoxOf(self: *const Tree, index: Index) Index {
        if (self.list_boxes == 0) return none;
        var at = index;
        while (at != none) : (at = self.get(at).parent) if (self.get(at).html_role == .list_box) return at;
        return none;
    }

    /// The row that says what option group `index` is called, its first box; `none` for
    /// one that has a `<legend>` for that.
    pub fn groupLabel(self: *const Tree, index: Index) Index {
        // (In the boxes that are around the parts of a table, if the group is one.)
        var at = self.get(index).first_child;
        while (at != none and self.get(at).isWrapper()) : (at = self.get(at).first_child) if (self.get(at).html_role == .group_label) return at;
        return none;
    }

    /// The box that follows `index` in the order of the page, of those in box `within`; `none` behind the last one.
    pub fn following(self: *const Tree, index: Index, within: Index) Index {
        var box = self.get(index);
        if (box.first_child != none) return box.first_child;
        // (What is behind `within` itself is not in it.)
        if (index == within) return none;
        while (box.next_sibling == none) {
            if (box.parent == within or box.parent == none) return none;
            box = self.get(box.parent);
        }
        return box.next_sibling;
    }

    /// What the marker beside a list item adds to the first line of block container `index`: that of the item itself, or of the first block of
    /// nobody's in it, which has the lines of one with blocks in it too. (An item that begins with a block has the marker on the first line of
    /// that in Chrome 160 and Safari 27.3. Here it stands beside it and moves nothing, as in Firefox 162: what is in the block is laid out as it is
    /// anywhere else.)
    pub fn markerOn(self: *const Tree, index: Index) ?Marker {
        if (self.markers.count() == 0) return null;
        const box = self.get(index);
        if (box.kind != .anonymous_block) return self.markers.get(index);
        return if (box.parent != none and self.isFirstInFlow(index)) self.markers.get(box.parent) else null;
    }

    /// What a ::marker of `style` beside a list item, in whose box `inside` the item's contents are, adds to its first line; null for one that has the item's own letters, as one without a rule
    /// has: that is as high as the line is without it. (The source may name such a one or not: it does where any rule of the page gives a marker letters, dom.style.engine `mayMoveLine`.)
    pub fn markerBeside(self: *const Tree, inside: Index, style: *const LayoutStyle) ?Marker {
        const space = self.spaceOf(inside);
        const marker = Marker.of(style, space) orelse return null;
        const item = self.nodeStyle(if (self.get(inside).html_role == .turned) self.get(inside).parent else inside);
        if (style.picture_count != 0 or !item.display.list_item or item.list_style_none) return marker;
        const own = Marker.ofLetters(item);
        return if (marker.above == own.above and marker.below == own.below) null else marker;
    }

    /// The marker beside the list item of box `index` is `marker` from here on, or none. Whether it was another one.
    pub fn setMarker(self: *Tree, allocator: Allocator, index: Index, marker: ?Marker) Allocator.Error!bool {
        const now = marker orelse return self.markers.count() != 0 and self.markers.swapRemove(index);
        const kept = try self.markers.getOrPut(allocator, index);
        if (kept.found_existing and std.meta.eql(kept.value_ptr.*, now)) return false;
        kept.value_ptr.* = now;
        return true;
    }

    /// The box whose content box `index`'s position is relative to: its
    /// nearest ancestor that is not inline flow content; `none` for the root.
    pub fn frameOf(self: *const Tree, index: Index) Index {
        var at = self.get(index).parent;
        while (at != none) : (at = self.get(at).parent) {
            if (self.get(at).isFrame()) return at;
        }
        return none;
    }

    /// Whether nothing that is in the flow of `index`'s parent is before it there.
    pub fn isFirstInFlow(self: *const Tree, index: Index) bool {
        const parent = self.get(index).parent;
        if (parent == none) return true;
        var it = self.children(parent);
        while (it.next()) |child| {
            if (child == index) return true;
            if (self.get(child).inFlow()) return false;
        }
        return true;
    }

    /// The box whose overflow and whose clipping `index` is subject to first
    /// (CSS 2 10.1's containing block, CSS Overflow 3 2's "containing block
    /// chain"): its parent, for a box in the flow and a float; for an
    /// absolutely positioned one the nearest positioned ancestor, for a fixed
    /// one the nearest that holds it (`Box.holdsFixed`); `none` for the
    /// viewport's, and past the root.
    pub fn containingBlock(self: *const Tree, index: Index) Index {
        const box = self.get(index);
        switch (box.out_of_flow) {
            .no, .float_left, .float_right, .legend => return box.parent,
            .fixed => return none,
            // (On paper what the initial containing block holds is on the sheet that it comes to.)
            .page => return if (self.sheets) |sheets| sheets.page else none,
            .absolute => {
                var at = box.parent;
                while (at != none and !self.get(at).holdsPositioned()) at = self.get(at).parent;
                return if (at != none) at else if (self.sheets) |sheets| sheets.page else none;
            },
            .fixed_held => return self.holderOfFixed(box.parent),
        }
    }

    /// The next box around `index`'s that moves it when it is scrolled, and that shows of it what it shows of its contents: its containing block. But a rendered
    /// legend is on the border of its fieldset, not in the contents that are scrolled or clipped (HTML 15.3.12: 'overflow' is the anonymous content box's).
    pub fn scrolledIn(self: *const Tree, index: Index) Index {
        const holder = self.containingBlock(index);
        return if (self.get(index).out_of_flow == .legend) self.containingBlock(holder) else holder;
    }

    /// The box that holds a fixed box whose parent is `parent` (`Box.
    /// holdsFixed`), `none` for the viewport's. What is around a box of the top
    /// layer holds nothing in it: that is laid out as if it were a sibling of the
    /// root (CSS Position 4 3.1).
    pub fn holderOfFixed(self: *const Tree, parent: Index) Index {
        var at = parent;
        while (at != none and !self.get(at).holdsFixed()) {
            const box = self.get(at);
            if (box.style.top_layer and box.kind != .text) return none;
            at = box.parent;
        }
        return at;
    }

    /// Whether a positioned box is in `index`'s: what one is placed in is
    /// another box when `index`'s begins or ceases to hold those in it. (One made
    /// in this pass is in no list yet: a fixed one is looked for, and any other
    /// is placed by what holds it then.)
    pub fn hasPositionedIn(self: *const Tree, index: Index) bool {
        for (self.positioned.keys()) |box| {
            var at = self.get(box).parent;
            while (at != none) : (at = self.get(at).parent) if (at == index) return true;
        }
        return self.has_fixed and self.hasFixed(index);
    }

    /// Whether `index`'s box is a fixed one, or has one in it.
    fn hasFixed(self: *const Tree, index: Index) bool {
        const box = self.get(index);
        if (box.out_of_flow == .fixed or box.out_of_flow == .fixed_held) return true;
        var it = self.children(index);
        while (it.next()) |child| if (self.hasFixed(child)) return true;
        return false;
    }

    /// The corner of `index`'s border box on the page.
    pub fn cornerOf(self: *const Tree, index: Index) Origin {
        const box = self.get(index);
        return self.flowOrigin(index).at(box.x, box.y);
    }

    /// `index`'s border box on the page.
    pub fn onPage(self: *const Tree, index: Index) platform.Rect {
        const box = self.get(index);
        return self.cornerOf(index).rect(.{ .width = box.width, .height = box.height });
    }

    /// What `index`'s own position and fragments are from: its frame's content
    /// box, moved as relative positioning moves the box (`moveInFrame`).
    pub fn flowOrigin(self: *const Tree, index: Index) Origin {
        var moved: platform.Point = .{};
        return self.contentOrigin(self.moveInFrame(index, &moved)).at(moved.x, moved.y);
    }

    /// Adds to `point` how far relative positioning moves `index` in its
    /// frame - its own offset, and those of the inline boxes between it and
    /// the frame, whose contents are laid out in the frame too - and answers
    /// that frame (`frameOf`).
    pub inline fn moveInFrame(self: *const Tree, index: Index, point: *platform.Point) Index {
        var at = index;
        while (true) {
            const box = self.get(at);
            if (box.flags.offset) {
                const own = self.offsets.get(at).?;
                point.x += own.x;
                point.y += own.y;
            }
            at = box.parent;
            if (at == none or self.get(at).isFrame()) return at;
        }
    }

    /// `index`'s own offset, by relative positioning or by sticking
    /// (sticky.zig); none for a box that is not moved.
    pub fn offsetOf(self: *const Tree, index: Index) platform.Point {
        if (!self.get(index).flags.offset) return .{};
        return self.offsets.get(index).?;
    }

    /// The one by relative positioning: what the scrollable overflow counts.
    pub fn relativeOffsetOf(self: *const Tree, index: Index) platform.Point {
        const box = self.get(index);
        if (!box.flags.offset or box.style.position != .relative) return .{};
        return self.offsets.get(index).?;
    }

    /// Relatively positioned `index` is moved by `offset` from where the
    /// flow put it: its ancestors' extents are stale when it was not.
    pub fn setOffset(self: *Tree, allocator: Allocator, index: Index, offset: platform.Point) Allocator.Error!void {
        const old = self.relativeOffsetOf(index);
        if (old.x == offset.x and old.y == offset.y) return;
        if (offset.x == 0 and offset.y == 0) {
            _ = self.offsets.swapRemove(index);
        } else {
            try self.offsets.put(allocator, index, offset);
        }
        const box = self.get(index);
        box.flags.offset = offset.x != 0 or offset.y != 0;
        if (box.parent != none) self.invalidateOverflow(box.parent);
    }

    /// `content_ends` of `index`, which is laid out: `end` when its content is
    /// higher than its content box, else null. A box that never was laid out
    /// has none to drop.
    pub inline fn setContentEnd(self: *Tree, allocator: Allocator, index: Index, end: ?ContentEnd) Allocator.Error!void {
        if (end) |below| return self.content_ends.put(allocator, index, below);
        if (self.content_ends.count() != 0 and self.get(index).flags.laid_out) self.dropContentEnd(index);
    }

    fn dropContentEnd(self: *Tree, index: Index) void {
        if (self.content_ends.count() != 0) _ = self.content_ends.swapRemove(index);
    }

    /// `content_ends` of `index`; null when its content box holds its content.
    pub fn contentEnd(self: *const Tree, index: Index) ?ContentEnd {
        if (self.content_ends.count() == 0) return null;
        return self.content_ends.get(index);
    }

    /// `rooms` of `index`; null for a box that stands beside no float.
    pub fn setRoom(self: *Tree, allocator: Allocator, index: Index, room: ?RoomBeside) Allocator.Error!void {
        if (room) |one| try self.rooms.put(allocator, index, one) else _ = self.rooms.swapRemove(index);
    }

    /// Box `index` came out `height` high in `room` between floats, too high for it.
    pub fn setTooHigh(self: *Tree, allocator: Allocator, index: Index, room: TooHigh.Room, height: f64) Allocator.Error!void {
        const box = self.get(index);
        if (self.containers == 0 or box.node.id == 0) return;
        try self.too_high.put(allocator, .of(box.node.id, room), .{ .height = height, .pass = self.pass });
    }

    /// How high it was there, where that is still true (`too_high`).
    pub fn tooHighFor(self: *Tree, index: Index, room: TooHigh.Room) ?f64 {
        if (self.too_high.count() == 0) return null;
        const box = self.get(index);
        const key: TooHigh.Key = .of(box.node.id, room);
        const kept = self.too_high.get(key) orelse return null;
        if (kept.pass == self.pass or kept.pass == TooHigh.heard or (box.flags.laid_out and !box.flags.needs_layout)) return kept.height;
        _ = self.too_high.swapRemove(key);
        return null;
    }

    /// A pass begins, of the `whole` document or of what was reported.
    pub fn forgetTooHigh(self: *Tree, whole: bool) void {
        var i = self.too_high.count();
        while (i > 0) {
            i -= 1;
            if (self.too_high.values()[i].pass == TooHigh.heard) continue;
            if (whole or self.of(.{ .id = self.too_high.keys()[i].node }) == null) self.too_high.swapRemoveAt(i);
        }
    }

    /// `trimmed` of `index`: nothing for any other box.
    pub fn trimsOf(self: *const Tree, index: Index) Trims {
        return if (self.trimmed.count() == 0) .{} else self.trimmed.get(index) orelse .{};
    }

    pub fn setTrimmed(self: *Tree, allocator: Allocator, index: Index, trims: Trims) Allocator.Error!void {
        if (trims.any()) try self.trimmed.put(allocator, index, trims) else _ = self.trimmed.swapRemove(index);
    }

    /// The rendered legend of fieldset `index` goes before all that is before it: "that element is expected to be the first child box" (HTML 15.3.12).
    fn raiseLegend(self: *Tree, index: Index) void {
        var it = self.children(index);
        const legend = while (it.next()) |child| {
            if (self.get(child).out_of_flow == .legend) break child;
        } else return;
        if (self.get(index).first_child == legend) return;
        _ = self.unlink(legend);
        self.linkAfter(index, none, legend);
    }

    /// Whether the rendered legend of a fieldset is in box `index`: it is one, or the turned box in one that has the border.
    pub fn isFieldset(self: *const Tree, index: Index) callconv(hot) bool {
        const role = self.get(index).html_role;
        return (role == .fieldset or role == .turned) and self.isFieldsetHere(index);
    }

    noinline fn isFieldsetHere(self: *const Tree, index: Index) bool {
        if (self.get(index).html_role == .fieldset) return self.framedIn(index) == none;
        const around = self.get(index).parent;
        return self.get(around).html_role == .fieldset and self.framedIn(around) == index;
    }

    /// The rendered legend of `index`, a fieldset that has one; `none` for every other box.
    pub fn legendOf(self: *const Tree, index: Index) Index {
        const box = self.get(index);
        if (box.first_child == none or !self.isFieldset(index)) return none;
        return if (self.get(box.first_child).out_of_flow == .legend) box.first_child else none;
    }

    /// `legend_rooms` of fieldset `index`.
    pub fn setLegendRoom(self: *Tree, allocator: Allocator, index: Index, room: f64) Allocator.Error!void {
        const before = self.fieldsetRoom(index);
        if (room != 0) try self.legend_rooms.put(allocator, index, room) else _ = self.legend_rooms.swapRemove(index);
        if (room == before) return;
        // It is a part of what a size container is told to be (`Layout.contentSize`), and no box around the legend may be another one for it.
        const box = self.get(index);
        const holder = if (box.html_role == .turned) box.parent else index;
        if (holder != none and self.get(holder).isSizeContainer()) self.noteSized(holder);
    }

    /// How much room `index`'s legend takes below its border; 0 for a box that is no fieldset,
    /// for which that is one test wherever it is asked.
    pub fn legendRoom(self: *const Tree, index: Index) callconv(hot) f64 {
        const role = self.get(index).html_role;
        return if (role == .fieldset or role == .turned) self.fieldsetRoom(index) else 0;
    }

    noinline fn fieldsetRoom(self: *const Tree, index: Index) f64 {
        return self.legend_rooms.get(index) orelse 0;
    }

    /// The paddings of `index`'s box without that.
    pub fn ownPaddings(self: *const Tree, index: Index) [4]f64 {
        const framed = self.framedIn(index);
        if (framed != none) return self.turnOf(framed).sidesOut(f64, self.ownPaddings(framed));
        var own = self.get(index).padding;
        own[0] -= self.legendRoom(index);
        return own;
    }

    /// `content_shifts` of `index`.
    pub fn setContentShift(self: *Tree, allocator: Allocator, index: Index, shift: f64) Allocator.Error!void {
        const box = self.get(index);
        if (shift != 0) {
            try self.content_shifts.put(allocator, index, shift);
        } else if (box.more.contents_shifted) _ = self.content_shifts.swapRemove(index);
        box.more.contents_shifted = shift != 0;
    }

    /// Box `index` has none between two layouts (columns.zig), and has it again.
    pub fn dropContentShift(self: *Tree, index: Index) void {
        _ = self.content_shifts.swapRemove(index);
        self.get(index).more.contents_shifted = false;
    }

    pub fn putContentShift(self: *Tree, index: Index, shift: f64) void {
        // (There was room for it before it was taken out.)
        self.content_shifts.putAssumeCapacity(index, shift);
        self.get(index).more.contents_shifted = true;
    }

    /// How far below the top of `index`'s content box its contents begin.
    pub fn contentShift(self: *const Tree, index: Index) f64 {
        return if (self.get(index).more.contents_shifted) self.content_shifts.get(index) orelse 0 else 0;
    }

    /// `line_areas` and `block_rows` of inline box `index`, which has a block's line.
    pub fn setLineArea(self: *Tree, allocator: Allocator, index: Index, area: platform.Rect, rows: []const bool) Allocator.Error!void {
        const own = try allocator.dupe(bool, rows);
        errdefer allocator.free(own);
        try self.line_areas.ensureUnusedCapacity(allocator, 1);
        const entry = try self.block_rows.getOrPut(allocator, index);
        if (entry.found_existing) allocator.free(entry.value_ptr.*);
        entry.value_ptr.* = own;
        self.line_areas.putAssumeCapacity(index, area);
        self.get(index).flags.block_line = true;
    }

    /// It has none.
    pub fn dropLineArea(self: *Tree, allocator: Allocator, index: Index) void {
        const box = self.get(index);
        if (!box.flags.block_line) return;
        box.flags.block_line = false;
        _ = self.line_areas.swapRemove(index);
        if (self.block_rows.fetchSwapRemove(index)) |entry| allocator.free(entry.value);
    }

    /// `suppressed` of `index`, which is laid out again: nothing of it is, until its
    /// layout says so.
    pub inline fn showAll(self: *Tree, index: Index) void {
        if (self.suppressed.count() != 0) _ = self.suppressed.swapRemove(index);
    }

    /// Whether nothing of box `index` is there for a line-clamp container around it:
    /// it, or a box that it is in, comes after the last line. An absolutely positioned
    /// box does where its containing block does (CSS Overflow 4 5.3.1). Or nobody sees it,
    /// for its anchor is not seen (`anchors.isOutOfSight`).
    pub fn isSuppressed(self: *const Tree, index: Index) bool {
        if (self.anchors.unseen != 0 and anchors_mod.isOutOfSight(self, index)) return true;
        if (self.suppressed.count() == 0) return false;
        var at = index;
        while (at != none) : (at = self.containingBlock(at)) {
            if (self.suppressed.get(at)) |shown| if (shown == 0) return true;
        }
        return false;
    }

    /// The fragments of box `index` that are there (`suppressed`).
    pub fn shownFragments(self: *const Tree, index: Index) []const platform.Rect {
        const all = self.fragmentsOf(self.get(index));
        if (self.suppressed.count() == 0) return all;
        return all[0..@min(all.len, self.suppressed.get(index) orelse return all)];
    }

    /// The absolute position that what is in frame `frame` is placed from: its
    /// content box's (`content_shifts`), and (0, 0) for none, the initial
    /// containing block's.
    pub fn contentOrigin(self: *const Tree, frame: Index) Origin {
        if (self.has_turned) return self.turnedOrigin(frame);
        var point: platform.Point = .{};
        var at = frame;
        while (at != none) {
            const f = self.get(at);
            const b = f.border();
            point.x += f.x + b[left] + f.padding[left];
            point.y += f.y + b[top] + f.padding[top] + self.contentShift(at);
            at = self.moveInFrame(at, &point);
        }
        return .{ .x = point.x, .y = point.y };
    }

    /// `contentOrigin` where some space on the way is turned.
    noinline fn turnedOrigin(self: *const Tree, frame: Index) Origin {
        if (frame == none) return Origin.into(.{}, self.page, self.window);
        const box = self.get(frame);
        var moved: platform.Point = .{};
        var around = self.turnedOrigin(self.moveInFrame(frame, &moved)).at(moved.x + box.x, moved.y + box.y);
        if (box.html_role == .turned) {
            const turn = self.turnOf(frame);
            around = around.into(turn, turn.size(.{ .width = box.width, .height = box.height }));
        }
        const border = box.border();
        return around.at(border[left] + box.padding[left], border[top] + box.padding[top] + self.contentShift(frame));
    }

    /// How the contents of turned box `index` lie in the box that it is in.
    pub fn turnOf(self: *const Tree, index: Index) Turn {
        return .of(self.get(self.get(index).parent).style.writing_mode);
    }

    /// Which way lines run, and from where.
    pub const Flow = struct {
        lines: LayoutStyle.WritingMode = .horizontal_tb,
        direction: LayoutStyle.Direction = .ltr,

        pub fn of(style: *const LayoutStyle) Flow {
            return .{ .lines = style.writing_mode, .direction = style.direction };
        }

        pub fn eql(self: Flow, other: Flow) bool {
            return self.lines == other.lines and self.direction == other.direction;
        }
    };

    /// How the lines of the root element run, and with them those of the page: as it says, but where it is an HTML html element with a body, and neither has
    /// any containment, as the body says, "instead of from the root element's own values" (CSS Writing Modes 4 8). Chrome (HTMLHtmlElement
    /// `PropagateWritingModeAndDirectionFromBody`) and Firefox (nsIFrame `PropagateWritingModeToSelfAndAncestors`) take both from it.
    pub fn principal(self: *const Tree) Flow {
        if (self.lines_of.node == 0) return self.lines_of.root;
        return self.principalBy(self.of(.{ .id = self.lines_of.node }) orelse none);
    }

    /// The same for who has the box of that body.
    pub fn principalBy(self: *const Tree, body: Index) Flow {
        return if (body == none or self.get(self.root).style.contained or self.get(body).style.contained) self.lines_of.root else self.lines_of.body;
    }

    /// The turned box in box `index`, that holds all that is in it; none where its lines run as those around it.
    // inline: asked of each box of each layout, and one comparison is the answer in a page without a turned one.
    pub inline fn turnedIn(self: *const Tree, index: Index) Index {
        return if (self.has_turned) self.turnedInside(index) else none;
    }

    fn turnedInside(self: *const Tree, index: Index) Index {
        const first = self.get(index).first_child;
        return if (first != none and self.get(first).html_role == .turned) first else none;
    }

    /// The turned box in `index` where that has the border and the paddings of the element, and `index` has none: a table's captions stand outside of its
    /// border and a fieldset's legend on it, on the sides that their lines say (turn.zig `framesInside`). None for any other box.
    pub fn framedIn(self: *const Tree, index: Index) callconv(hot) Index {
        const own = self.turnedIn(index);
        return if (own != none and turn_mod.framesInside(self.get(index).html_role, self.get(own).style.display.inner, self.get(index).style)) own else none;
    }

    /// The baseline of box `index` (`Box.baseline`), and of one with other lines than those around it that of what it holds: how far it is from the left
    /// border edge where they go down there, and from the top one otherwise. NaN for none.
    pub fn baselineOf(self: *const Tree, index: Index) f64 {
        const own = self.turnedIn(index);
        return if (own == none) self.get(index).baseline else self.turnedBaseline(index, own);
    }

    /// `baselineOf` box `index`, whose lines cross those around it, as it was when it was asked last how wide it is by its contents (turned.zig `widths`).
    /// NaN for any other box.
    pub fn askedBaselineOf(self: *const Tree, index: Index) f64 {
        const own = self.turnedIn(index);
        if (own == none) return std.math.nan(f64);
        const turn = self.turnOf(own);
        const across = &(self.itemOf(own) orelse return std.math.nan(f64)).across;
        if (!turn.crosses) return std.math.nan(f64);
        const box = self.get(index);
        return box.border()[3] + style_mod.paddings(box.style, 0)[3] + (if (turn.from_right) across.width - across.baseline else across.baseline);
    }

    noinline fn turnedBaseline(self: *const Tree, index: Index, own: Index) f64 {
        const inside = self.get(own);
        const turn = self.turnOf(own);
        const at = turn.rectIn(.{ .y = inside.baseline }, .{ .width = inside.width, .height = inside.height });
        const box = self.get(index);
        const border = box.border();
        // (NaN through all of it, where there is none.)
        return if (turn.crosses) border[3] + box.padding[3] + inside.x + at.x else border[0] + box.padding[0] + inside.y + at.y;
    }

    /// The edges of turned box `index` that has the border (`Box.edges`), and the room of its legend.
    pub noinline fn framedEdges(self: *const Tree, index: Index) [4]f64 {
        var edges = self.get(index).edges();
        edges[0] += self.legendRoom(index);
        return edges;
    }

    /// How far in the padding edge is of what box `index` is of (`Box.edges`), wherever its border is.
    pub fn edgesOf(self: *const Tree, index: Index) [4]f64 {
        const own = self.framedIn(index);
        return if (own == none) self.get(index).edges() else self.turnOf(own).sidesOut(f64, self.get(own).edges());
    }

    /// Its border.
    pub fn borderOf(self: *const Tree, index: Index) [4]f64 {
        const own = self.framedIn(index);
        return if (own == none) self.get(index).border() else self.turnOf(own).sidesOut(f64, self.get(own).border());
    }

    /// The box that is around what box `index` holds: itself, or the turned one in it.
    pub fn insideOf(self: *const Tree, index: Index) callconv(hot) Index {
        const own = self.turnedIn(index);
        return if (own == none) index else own;
    }

    /// How the space that box `index` is in lies on the page; of a turned box that of what is in it.
    pub fn spaceOf(self: *const Tree, index: Index) callconv(hot) Turn {
        return @bitCast(self.get(index).style.space);
    }

    /// Mark `index` and its ancestors' extents stale, up to the first one
    /// already stale (whose ancestors are too: a box is laid out only inside
    /// a layout of its ancestors, or as the root of one whose ancestors this
    /// marks).
    pub fn invalidateOverflow(self: *Tree, index: Index) void {
        self.reaches_known = false;
        var at = index;
        while (at != none) {
            const box = self.get(at);
            if (!box.flags.overflow_valid) return;
            box.flags.overflow_valid = false;
            at = box.parent;
        }
    }
};

/// Lines from a border box's origin.
pub const Edges = struct { left: f64, top: f64, right: f64, bottom: f64 };

/// Where on the page the positions are from that a frame's contents have, or what is in a box from its corner
/// (`Tree.contentOrigin`, `flowOrigin`, `cornerOf`), from the initial containing block's origin. Who reads where a
/// box is asks this for the rectangle, and adds nothing itself: the layout's positions and the page's are two things.
///
/// Where the space of those positions is turned (turn.zig) `x` and `y` are where they are from on the page as it is seen from there: its corner is the
/// page's, and across is across in the space. So what is in one space is where it is by one addition, and one turn of that is where it is on the page.
pub const Origin = struct {
    x: f64 = 0,
    y: f64 = 0,
    turn: Turn = .{},

    /// Where `own` is on the page, whose position is from here.
    pub fn rect(self: Origin, own: platform.Rect) callconv(hot) platform.Rect {
        const seen = self.seenRect(own);
        return if (self.turn.isNone()) seen else self.turn.rect(seen);
    }

    /// Where it is on the page as it is seen from the space.
    pub fn seenRect(self: Origin, own: platform.Rect) callconv(hot) platform.Rect {
        return .{ .x = self.x + own.x, .y = self.y + own.y, .width = own.width, .height = own.height };
    }

    /// The same for who asks where all is as the space sees it.
    pub fn asSeen(self: Origin) callconv(hot) Origin {
        return .{ .x = self.x, .y = self.y };
    }

    /// `point` of the page as the space sees it.
    pub fn under(self: Origin, point: platform.Point) callconv(hot) platform.Point {
        return if (self.turn.isNone()) point else self.turn.back().point(point);
    }

    /// `rect` of what may have no end on some side.
    pub fn edges(self: Origin, own: Edges) Edges {
        const seen: Edges = .{ .left = self.x + own.left, .top = self.y + own.top, .right = self.x + own.right, .bottom = self.y + own.bottom };
        if (self.turn.isNone()) return seen;
        const across: Edges = if (self.turn.crosses) .{ .left = seen.top, .top = seen.left, .right = seen.bottom, .bottom = seen.right } else seen;
        // (Each side from what it was: a literal that is given to what it reads is written field by field.)
        return .{
            .left = if (self.turn.from_right) -across.right else across.left,
            .top = if (self.turn.from_below) -across.bottom else across.top,
            .right = if (self.turn.from_right) -across.left else across.right,
            .bottom = if (self.turn.from_below) -across.top else across.bottom,
        };
    }

    /// Where the positions are from that are from the point `x` and `y` of these.
    pub fn at(self: Origin, x: f64, y: f64) callconv(hot) Origin {
        return .{ .x = self.x + x, .y = self.y + y, .turn = self.turn };
    }

    /// The same where it is seen, what is around it scrolled `by` so far.
    pub fn scrolled(self: Origin, by: platform.Point) callconv(hot) Origin {
        const own = if (self.turn.isNone()) by else self.turn.back().point(by);
        return .{ .x = self.x - own.x, .y = self.y - own.y, .turn = self.turn };
    }

    /// Where the positions are from in a space that lies so in this one, in a box as large as `size` whose corner is here.
    pub fn into(self: Origin, turn: Turn, size: platform.Size) Origin {
        const corner = turn.corner(size);
        const own = turn.back().point(.{ .x = self.x + corner.x, .y = self.y + corner.y });
        return .{ .x = own.x, .y = own.y, .turn = turn.within(self.turn) };
    }
};

pub const ChildIterator = struct {
    tree: *const Tree,
    at: Index,

    pub fn next(self: *ChildIterator) ?Index {
        if (self.at == none) return null;
        const current = self.at;
        self.at = self.tree.get(current).next_sibling;
        return current;
    }
};

/// `Tree.boxesOf`.
pub const LevelIterator = struct {
    tree: *const Tree,
    level: Index,
    at: Index,

    pub fn next(self: *LevelIterator) ?Index {
        while (self.at != none) {
            const here = self.at;
            const box = self.tree.get(here);
            const goes_in = box.isWrapper() and box.first_child != none;
            self.at = if (goes_in) box.first_child else self.after(here);
            if (!box.isWrapper()) return here;
        }
        return null;
    }

    /// What comes next where nothing in `index` does.
    fn after(self: *const LevelIterator, index: Index) Index {
        var at = index;
        while (at != self.level) : (at = self.tree.get(at).parent) {
            const sibling = self.tree.get(at).next_sibling;
            if (sibling != none) return sibling;
        }
        return none;
    }
};

/// One LayoutStyle per distinct computed value, counted: every box that
/// holds it is one reference ([ruling geo2-21]: a 3,000-element page held
/// one 600-byte copy per element). A style no box holds is freed.
pub const StyleStore = struct {
    set: std.ArrayHashMapUnmanaged(*Shared, void, Context, true) = .empty,

    /// The style of every box is in one (`Tree.fontOf`).
    pub const Shared = struct {
        style: LayoutStyle,
        refs: u32 = 1,
        /// The font of what is written in it, and how far a box of it goes from its baseline: a line asks for both of each box that is on it. (Not where a font is the page's own: `Tree.fontOf`.)
        font: text_metrics.Font,
        metrics: inline_layout.Metrics,
        /// What few styles say, and every layout of a block asks.
        rare: Rare,

        pub const Rare = packed struct(u16) {
            /// Something in it makes a block a formatting context of its own (block.zig `isApart`).
            is_apart: bool,
            /// One of its sizes is `stretch`, or its width is by what is in the box (block.zig `isHeldByContents`; math.zig `widthsBefore`).
            stretches: bool,
            held_by_contents: bool,
            /// It asks for columns (columns.zig `asksFor`).
            columns: bool,
            /// Its height is none of its contents' (style.zig `holdsHeight`).
            holds_height: bool,
            _: u11 = 0,
        };

        pub fn of(style: *const LayoutStyle) Shared {
            const font: text_metrics.Font = .of(style);
            return .{
                .style = style.*,
                .font = font,
                .metrics = inline_layout.metricsOf(style, font),
                .rare = .{ .is_apart = block_layout.isApart(style), .stretches = style_mod.stretches(style), .held_by_contents = block_layout.isHeldByContents(style) or style.display.inner.isInFormula(), .columns = columns_mod.asksFor(style), .holds_height = style_mod.holdsHeight(style) },
            };
        }

        pub fn around(style: *const LayoutStyle) callconv(hot) *const Shared {
            return @alignCast(@fieldParentPtr("style", style));
        }
    };

    const Context = struct {
        pub fn hash(_: Context, shared: *Shared) u32 {
            return @truncate(style_mod.hashStyle(&shared.style));
        }
        pub fn eql(_: Context, a: *Shared, b: *Shared, _: usize) bool {
            return style_mod.sameStyle(&a.style, &b.style);
        }
    };

    const Adapted = struct {
        pub fn hash(_: Adapted, style: *const LayoutStyle) u32 {
            return @truncate(style_mod.hashStyle(style));
        }
        pub fn eql(_: Adapted, a: *const LayoutStyle, b: *Shared, _: usize) bool {
            return style_mod.sameStyle(a, &b.style);
        }
    };

    pub fn deinit(self: *StyleStore, allocator: Allocator) void {
        for (self.set.keys()) |shared| destroy(allocator, shared);
        self.set.deinit(allocator);
    }

    fn destroy(allocator: Allocator, shared: *Shared) void {
        if (shared.style.step_count != 0) allocator.free(style_mod.stepsOf(&shared.style));
        if (shared.style.fonts) |fonts| fonts.release();
        if (shared.style.grid) |grid| style_mod.freeGrid(allocator, grid);
        if (shared.style.placement) |placement| allocator.destroy(placement);
        if (shared.style.anchors) |anchors| style_mod.freeAnchors(allocator, anchors);
        if (shared.style.picture_count != 0) allocator.free(style_mod.picturesOf(&shared.style));
        allocator.destroy(shared);
    }

    /// The kept style equal to `value`, one reference more.
    pub fn intern(self: *StyleStore, allocator: Allocator, value: *const LayoutStyle) Allocator.Error!*const LayoutStyle {
        const entry = try self.set.getOrPutAdapted(allocator, value, Adapted{});
        if (entry.found_existing) {
            entry.key_ptr.*.refs += 1;
            return &entry.key_ptr.*.style;
        }
        errdefer self.set.swapRemoveAt(entry.index);
        const shared = try allocator.create(Shared);
        shared.* = .of(value);
        // Its own: the source's are the next style's (LayoutStyle.steps, `grid`).
        shared.style.step_count = 0;
        shared.style.picture_count = 0;
        shared.style.grid = null;
        shared.style.placement = null;
        shared.style.anchors = null;
        shared.style.fonts = null;
        errdefer destroy(allocator, shared);
        if (value.step_count != 0) {
            shared.style.steps = (try allocator.dupe(platform.LayoutStep, style_mod.stepsOf(value))).ptr;
            shared.style.step_count = value.step_count;
        }
        if (value.grid) |grid| shared.style.grid = try style_mod.copyGrid(allocator, grid);
        if (value.placement) |placement| {
            const copy = try allocator.create(platform.LayoutPlacement);
            copy.* = placement.*;
            shared.style.placement = copy;
        }
        if (value.anchors) |anchors| shared.style.anchors = try style_mod.copyAnchors(allocator, anchors);
        if (value.picture_count != 0) {
            shared.style.pictures = (try allocator.dupe(platform.LayoutPicture, style_mod.picturesOf(value))).ptr;
            shared.style.picture_count = value.picture_count;
        }
        if (value.fonts) |fonts| {
            fonts.retain();
            shared.style.fonts = fonts;
        }
        entry.key_ptr.* = shared;
        return &shared.style;
    }

    pub fn retain(_: *StyleStore, style: *const LayoutStyle) void {
        const shared: *Shared = @alignCast(@constCast(@fieldParentPtr("style", style)));
        shared.refs += 1;
    }

    pub fn release(self: *StyleStore, allocator: Allocator, style: *const LayoutStyle) void {
        const shared: *Shared = @alignCast(@constCast(@fieldParentPtr("style", style)));
        shared.refs -= 1;
        if (shared.refs != 0) return;
        _ = self.set.swapRemoveAdapted(style, Adapted{});
        destroy(allocator, shared);
    }

    pub fn count(self: *const StyleStore) usize {
        return self.set.count();
    }
};

/// How many boxes of nodes a box can be in: a node with more of them above it
/// has no box, nor has anything under it - it measures 0 by 0, as one with
/// display: none does. The functions here and beside this one call themselves
/// for a box's children - they make, lay out, measure, compare and free it - so
/// a page as deep as its script made it ended the process: at 8,192 elements in
/// the release build, on a main thread's 8 MB (GitHub #830).
///
/// THE NUMBER cuts no page: the HTML parser nests 512 elements, and script
/// that makes a page nests what a person wrote - the deepest box of the New
/// York Times' front page is in 38 others, YouTube's in 29, GitHub's and
/// Wikipedia's in 35 (2026-12-22). WebKit makes no renderer past 512 levels
/// (Settings::defaultMaximumRenderTreeDepth; style/StyleTreeResolver.cpp,
/// isTooDeepToRender). Gecko lays no frame out past 1,026, "Blink's magic depth
/// limit from its HTML parser times two", which "just about fits" 8 MB
/// (MAX_REFLOW_DEPTH, layout/generic/nsIFrame.h; nsContainerFrame::
/// IsFrameTreeTooDeep gives the frame no size). Blink has no bound of its own
/// after the parser's, and a deeper page ends its process. Here 4,096 boxes of
/// every kind in one another fit 8 MB in the release build, and 1,024 in a
/// Debug one.
pub const max_depth = 1024;

/// The styles a pass has read, for the pass alone (GitHub #847), one reference
/// each.
pub const ReadStyles = struct {
    /// By the source's number of each (LayoutSource.styleNumber), less one: the
    /// second element of a kind takes the style that the first one's was kept
    /// as, with no copy of its values, no hash and no comparison.
    numbered: std.ArrayList(?*const LayoutStyle) = .empty,
    /// By node: the style of one whose box is another one now (incremental.zig
    /// `check`), until its level is generated.
    // tombstones: short-lived - one pass's, in its scratch arena.
    waiting: std.AutoHashMapUnmanaged(u64, *const LayoutStyle) = .empty,
    /// Read in full all the same, and compared: a wrong number is a box with
    /// another's style (`Layout.verify_incremental`).
    verify: bool = false,

    /// Gives every reference back, as the pass ends.
    pub fn deinit(self: *ReadStyles, tree: *Tree, allocator: Allocator) void {
        for (self.numbered.items) |kept| if (kept) |style| tree.styles.release(allocator, style);
        var it = self.waiting.valueIterator();
        while (it.next()) |style| tree.styles.release(allocator, style.*);
        self.* = .{};
    }

    fn of(self: *const ReadStyles, number: u32) ?*const LayoutStyle {
        return if (number <= self.numbered.items.len) self.numbered.items[number - 1] else null;
    }

    fn put(self: *ReadStyles, scratch: Allocator, number: u32, style: *const LayoutStyle) Allocator.Error!void {
        // One whose style could not be read left its place empty.
        if (number > self.numbered.items.len) try self.numbered.appendNTimes(scratch, null, number - self.numbered.items.len);
        self.numbered.items[number - 1] = style;
    }
};

/// The element boxes of a level that is generated again (incremental.zig
/// `regenerateLevel`), offered to the builder: each is linked as it is where
/// its node is met (`Builder.boxOf`).
///
/// They stand in the order the source lists their nodes in, but for the ones
/// that moved. So the box after the one linked last is looked at first, then
/// the first one not linked yet, and only a node that is neither, and has a
/// box somewhere, is looked for by its id: a level with one child changed is
/// linked again with no look-up a child (GitHub #847).
pub const Offered = struct {
    /// The box whose level it is.
    level: Index,
    /// The boxes in it, outer ones first, that hold a details element's contents (`detailsRuns`): what is in them is the level's too.
    inner: std.ArrayList(Index) = .empty,
    entries: std.ArrayList(Entry) = .empty,
    /// The entry after the one linked last, and the first one not linked.
    after: usize = 0,
    first: usize = 0,
    /// The entries by their nodes, once one was not the next.
    // tombstones: none - nothing is removed.
    by_node: std.AutoHashMapUnmanaged(u64, u32) = .empty,
    /// The boxes made new under one of these (`holds`).
    made: std.ArrayList(Index) = .empty,
    /// `Tree.has_fixed` when the level was offered: `Entry.held` is known.
    has_fixed: bool,
    /// What `Entry.held` was asked for, and what a new parent says.
    held_before: HeldUnder = .{},
    held_now: HeldUnder = .{},

    pub const Entry = struct {
        node: u64,
        box: Index,
        /// Its parent in the level as it was: `level`, or an anonymous box.
        parent: Index,
        /// What its layout read of that one.
        around: Around,
        /// How many counted boxes it was in, more than the level's own are.
        deeper: u8 = 0,
        /// Whether a box around it held the fixed boxes in it there; false in
        /// a tree that has none.
        held: bool,
        linked: bool = false,
    };

    /// What a box reads of the one that it is laid out in, besides the room it
    /// is offered: which of its margins and insets give way, whether it is
    /// an item (block.establishesBfc), and which baseline it was asked for: a new box
    /// has asked for none.
    pub const Around = struct {
        kind: Kind,
        inner: platform.LayoutDisplay.Inner,
        direction: LayoutStyle.Direction,
        asked: AskedBaseline,

        pub fn of(box: *const Box) Around {
            return .{ .kind = box.kind, .inner = box.style.display.inner, .direction = box.style.direction, .asked = box.more.asked_inside };
        }
    };

    fn holds(self: *const Offered, parent: Index) bool {
        return parent == self.level or std.mem.lastIndexOfScalar(Index, self.inner.items, parent) != null;
    }

    /// Whether a box holds the fixed ones under a parent (`Tree.
    /// holderOfFixed`), asked once for the children that have one parent.
    const HeldUnder = struct {
        parent: Index = none,
        held: bool = false,

        pub fn of(self: *HeldUnder, tree: *const Tree, parent: Index) bool {
            if (self.parent != parent) self.* = .{ .parent = parent, .held = tree.holderOfFixed(parent) != none };
            return self.held;
        }
    };

    /// Where `node`'s box stands in `entries`; null when it has none there, or
    /// one that is linked already.
    fn find(self: *Offered, scratch: Allocator, tree: *const Tree, node: LayoutNode) Allocator.Error!?usize {
        const entries = self.entries.items;
        while (self.first < entries.len and entries[self.first].linked) self.first += 1;
        const at = if (self.after < entries.len and entries[self.after].node == node.id)
            self.after
        else if (self.first < entries.len and entries[self.first].node == node.id)
            self.first
        else found: {
            if (tree.of(node) == null) return null;
            if (self.by_node.count() == 0) {
                try self.by_node.ensureTotalCapacity(scratch, @intCast(entries.len));
                for (entries, 0..) |entry, i| self.by_node.putAssumeCapacity(entry.node, @intCast(i));
            }
            break :found self.by_node.get(node.id) orelse return null;
        };
        return if (entries[at].linked) null else at;
    }

    /// The box at `at`, taken to be linked.
    fn take(self: *Offered, at: usize) Index {
        self.entries.items[at].linked = true;
        self.after = at + 1;
        return self.entries.items[at].box;
    }
};

/// A display: contents element, which has no box to ask (`Tree.contents`).
pub const Contents = struct {
    /// The node whose box's level holds its children's boxes.
    level: u64,
    /// It is a details element that is closed: all but its first summary is skipped.
    skips: bool,
};

/// Generates boxes for `tree` from `reader`: a whole document (`build`), or
/// the boxes of one level again (`regenerate`, incremental.zig).
pub const Builder = struct {
    /// The Browser's general allocator: the tree's lists and its styles.
    allocator: Allocator,
    reader: source_mod.Reader,
    tree: *Tree,
    quirks: platform.QuirksMode = .no_quirks,
    /// While a level is generated again: the element boxes of that level
    /// that may be linked into the new one instead of generated again (in the
    /// reader's scratch).
    offered: ?*Offered = null,
    /// The styles the pass has read; null: each is read in full.
    read: ?*ReadStyles = null,
    /// Takes each node whose style is read for a level: a report of its style
    /// has nothing more to say in the pass (incremental.zig `Pass.checked`).
    seen: ?*Few(u64) = null,
    /// Something went elsewhere in the batch that the pass reads (`foreignIn`).
    moved: bool = false,
    /// A foreignObject was left out of its drawing, since an element around it has a box
    /// still where it came from (foreign.isReached).
    unreached: bool = false,
    /// How many boxes of nodes the boxes made now are in (`max_depth`), and
    /// how many those of the level that is generated again are.
    depth: u32 = 0,
    level_depth: u32 = 0,
    /// How the space lies on the page that the boxes made now are in (turn.zig), and that of the level that is generated again.
    space: Turn = .{},
    level_space: Turn = .{},

    /// Generate boxes under `parent`, a box of the tree, from here on.
    pub fn begin(self: *Builder, parent: Index) void {
        self.depth = self.tree.nesting(parent) + 1;
        self.level_depth = self.depth;
        self.space = self.tree.spaceOf(self.tree.insideOf(parent));
        self.level_space = self.space;
    }

    /// `style`, which `node`'s element says by the page's sides, as the space sees it that is entered now, for texts that stand in the place of an element
    /// with no box: the caller's reference of the one goes, and is one of the other then.
    fn placed(self: *Builder, style: *const LayoutStyle) Allocator.Error!*const LayoutStyle {
        if (self.space.isNone()) return style;
        var value = style.*;
        turn_mod.turnStyle(&value, self.space);
        const kept = try self.tree.styles.intern(self.allocator, &value);
        self.tree.styles.release(self.allocator, style);
        return kept;
    }

    /// The style of the box of an element whose own is `style`, a new reference, in a space that lies `space` on the page. It is as that sees it; and where
    /// the element's lines do not run as those there it says nothing of what is in the box, which the box of nobody in it does (`turnedIn`). (For nearly
    /// every box it is the element's own, and nobody asks.)
    pub fn seat(self: *Builder, style: *const LayoutStyle, space: Turn, role: HtmlRole, replaced: Replaced) Allocator.Error!*const LayoutStyle {
        var value = style.*;
        turn_mod.turnStyle(&value, space);
        if (turnsInside(&value, role, replaced)) turn_mod.outside(&value, role) else if (replaced == .no) value.writing_mode = .horizontal_tb;
        return self.tree.styles.intern(self.allocator, &value);
    }

    /// Whether what is in a box has a space of its own there, whose style in the space that it is in is `style`. (A writing mode is no matter of the rows
    /// and the columns of a table, CSS Writing Modes 4 3.2. TODO: a customizable select and what a drawing shows have their contents by the
    /// lines around them still.)
    pub fn turnsInside(style: *const LayoutStyle, role: HtmlRole, replaced: Replaced) bool {
        if (style.writing_mode == .horizontal_tb or replaced != .no) return false;
        switch (role) {
            .other, .root, .body, .table, .cell, .column, .button, .input_button, .alternative, .ticked, .fieldset, .legend, .formula, .space => {},
            .list_box => return true,
            .drawing, .word_break, .frameset, .foreign_object, .option, .drawn_option, .option_group, .group_label, .turned => return false,
        }
        if (style.base_select) return false;
        return style.display.box != .internal or style.display.internal == .table_cell or style.display.internal == .table_caption;
    }

    /// The style of the box of nobody in `box`, whose element's own is `style`.
    pub fn insideStyle(box: *const Box, style: *const LayoutStyle) LayoutStyle {
        var value = turn_mod.inside(style, .of(style.writing_mode), box.html_role);
        // (A button has its contents in its middle, HTML 15.5.3: here that is across.)
        if (box.html_role == .input_button or (box.html_role == .button and value.display.inner == .flow_root)) value.align_content = .{ .position = .center };
        // "vertical-align" of a cell is about its own lines, whichever way those of the table run (CSS Align 3 5.1.1; Chrome 160, Firefox 162 and Safari 27.3).
        if (style.display.box == .internal and !box.html_role.isButton() and Turn.of(box.style.writing_mode).crosses) value.align_content = if (style.align_content.position != .normal) style.align_content else switch (style.vertical_align.kind) {
            .middle => .{ .position = .center },
            .bottom => .{ .position = .end },
            else => .{ .position = .start },
        };
        // (Where they run beside the table's own the cell moves this box as a whole, by either of the two: table.zig `alignCells`.)
        if (style.display.box == .internal and style.display.internal == .table_cell and !box.html_role.isButton() and !Turn.of(box.style.writing_mode).crosses) value.align_content = .{};
        // (One that says nothing is as high as a line all the same.)
        if (box.html_role == .input_button) value.line_if_empty = true;
        return value;
    }

    /// The box of nobody that holds what is in box `index`, whose element's own style is `style` and whose lines do not run as those around it.
    pub noinline fn turnedInside(self: *Builder, index: Index, style: *const LayoutStyle) Allocator.Error!Index {
        const value = insideStyle(self.tree.get(index), style);
        const kept = try self.tree.styles.intern(self.allocator, &value);
        const made = try self.append(index, .{ .node = .none, .node_kind = .none, .kind = .block, .style = kept, .html_role = .turned });
        try self.tree.hearColumns(self.allocator, made, kept);
        if (kept.display.inner.isNoFlow()) if (self.tree.formulaOf(index)) |record| {
            const facts = record.facts;
            try self.tree.keepFormula(self.allocator, made, &facts);
        };
        self.tree.has_turned = true;
        if (kept.display.inner == .table and kept.border_collapse) try self.tree.collapsing.put(self.allocator, made, true);
        try self.tree.keepNear(self.allocator, true, true);
        if (self.offered) |offered| if (offered.holds(index)) try offered.inner.append(self.reader.scratch, made);
        return made;
    }

    /// Where a text of an element of `style` stands that is one upright letter in `parent`: "similar to the contents of an inline-block box with a horizontal writing mode and a line-height of 1em
    /// [...] the effective size of the composition is assumed to be 1em square" (CSS Writing Modes 4 9.1.2). Nobody's box of that size, and the turned one in it. (What is wider than the square is
    /// drawn as wide as it is: paint.zig `letters`.)
    noinline fn combined(self: *Builder, parent: Index, style: *const LayoutStyle, text: LayoutNode) Allocator.Error!Index {
        const fonts = self.fontsOfCombined(style, text);
        var value = anonymousStyle(style);
        value.space = 0;
        value.writing_mode = .horizontal_tb;
        value.letters = .along_lines;
        value.combines = false;
        value.display = .{ .outer = .inline_, .inner = .flow_root };
        value.width = .fixed(style.font_size);
        value.height = value.width;
        value.line_height = .{ .kind = .length, .value = style.font_size };
        value.letter_spacing = 0;
        value.text_indent = .fixed(0);
        value.text_align = .center;
        value.text_wrap_mode = .nowrap;
        value.fonts = fonts;
        const own = value;
        turn_mod.turnStyle(&value, self.space);
        const kept = try self.tree.styles.intern(self.allocator, &value);
        const box = try self.append(parent, .{ .node = .none, .node_kind = .none, .kind = .atomic_inline, .style = kept });
        if (self.offered) |offered| if (offered.holds(parent)) try offered.inner.append(self.reader.scratch, box);
        return self.turnedInside(box, &own);
    }

    /// The fonts of combined text `node`: those of its style, or the same with letters of theirs that are so narrow that all of it stands in the square ("OpenType
    /// implementations must use width-specific variants (OpenType features hwid/twid/qwid [...]) to compress text in cases where those variants are available for
    /// all typographic character units in the composition", 9.1.3). They are there for all of them where all of them fit.
    fn fontsOfCombined(self: *Builder, style: *const LayoutStyle, node: LayoutNode) ?*platform.LayoutFonts {
        const fonts = style.fonts orelse return null;
        const read: text_metrics.Text = if (style.text_transform == .none) .same(self.reader.text(node)) else self.reader.shownText(node, .none);
        const text = std.mem.trim(u8, read.shown, " \t\n\r\x0c");
        var value = style.*;
        value.letter_spacing = 0;
        const room = style.font_size + 1.0 / 64.0;
        if (text.len == 0 or text_metrics.Font.of(&value).width(text) <= room) return fonts;
        var count: usize = 0;
        var rest = text;
        while (rest.len != 0) : (count += 1) {
            if (count == 4) return fonts;
            rest = rest[text_metrics.letterLength(rest)..];
        }
        if (count < 2) return fonts;
        value.fonts = fonts.narrow[count - 2] orelse return fonts;
        return if (text_metrics.Font.of(&value).width(text) <= room) value.fonts else fonts;
    }

    /// Whether text box `index` is one upright letter (`combined`).
    pub fn isCombined(tree: *const Tree, index: Index) bool {
        const around = tree.get(index).parent;
        if (around == none or tree.get(around).html_role != .turned) return false;
        const box = tree.get(tree.get(around).parent);
        return box.kind == .atomic_inline and box.node.id == 0;
    }

    /// The text box in atomic inline `index` where that is one upright letter.
    pub fn combinedIn(tree: *const Tree, index: Index) ?Index {
        const box = tree.get(index);
        if (box.node.id != 0 or box.kind != .atomic_inline) return null;
        const inside = tree.turnedIn(index);
        const text = if (inside == none) none else tree.get(inside).first_child;
        return if (text != none and tree.get(text).kind == .text) text else null;
    }

    /// `node`'s computed style, shared with every box whose values are the
    /// same, one reference the caller owns; null when it has none.
    pub fn styleOf(self: *Builder, node: LayoutNode) Allocator.Error!?*const LayoutStyle {
        const read = self.read orelse return self.readStyle(node);
        if (read.waiting.count() != 0) if (read.waiting.fetchRemove(node.id)) |kept| return kept.value;
        const told = self.reader.styleNumber(node);
        if (told == 0) return self.readStyle(node);
        if (read.of(told)) |kept| {
            if (read.verify) self.checkNumber(node, kept);
            self.tree.styles.retain(kept);
            return kept;
        }
        const style = (try self.readStyle(node)) orelse return null;
        errdefer self.tree.styles.release(self.allocator, style);
        try read.put(self.reader.scratch, told, style);
        self.tree.styles.retain(style);
        return style;
    }

    /// `node`'s style read value by value, and the kept one equal to it.
    fn readStyle(self: *Builder, node: LayoutNode) Allocator.Error!?*const LayoutStyle {
        // (The declaration alone, as in `block.layoutBlockLevel`: 992 bytes a call, all of which `Reader.style` writes before anything reads them.)
        @setRuntimeSafety(builtin.mode == .debug);
        var computed: LayoutStyle = undefined;
        return self.readStyleInto(&computed, node);
    }

    fn readStyleInto(self: *Builder, computed: *LayoutStyle, node: LayoutNode) Allocator.Error!?*const LayoutStyle {
        if (!self.reader.style(node, computed)) return null;
        return try self.tree.styles.intern(self.allocator, computed);
    }

    /// Whether `node` has the values of `kept`, the style its number says.
    noinline fn checkNumber(self: *Builder, node: LayoutNode, kept: *const LayoutStyle) void {
        var computed: LayoutStyle = undefined;
        // None where the read ran out of memory: nothing to compare.
        if (!self.reader.style(node, &computed)) return;
        if (!style_mod.sameStyle(kept, &computed)) std.debug.panic("html_layout: two nodes with one style number have two styles", .{});
    }

    /// The root element's style: its display blockified (Display 4 2.7),
    /// `contents` on it computing to block.
    pub fn rootStyle(computed: *const LayoutStyle) LayoutStyle {
        var style = computed.*;
        style.display = .{ .outer = .block, .inner = if (computed.display.box == .normal and computed.display.inner != .flow) computed.display.inner else .flow_root, .list_item = computed.display.list_item };
        return style;
    }

    pub fn build(self: *Builder, document: LayoutNode) Allocator.Error!void {
        const children = try self.reader.children(document);
        for (children) |child| {
            if (self.reader.kind(child) != .element) continue;
            const computed = (try self.styleOf(child)) orelse continue;
            if (computed.display.box == .none) {
                self.tree.styles.release(self.allocator, computed);
                continue;
            }
            defer self.tree.styles.release(self.allocator, computed);
            // On a copy of its own: the computed style may be another
            // element's too.
            var blockified = rootStyle(computed);
            const flow = try self.principal(child, computed);
            blockified.writing_mode = flow.lines;
            blockified.direction = flow.direction;
            const is_turned = self.tree.lines_of.root.lines != .horizontal_tb or self.tree.lines_of.body.lines != .horizontal_tb;
            if (is_turned) try self.tree.keepNear(self.allocator, true, true);
            const style = try self.tree.styles.intern(self.allocator, &blockified);
            self.tree.page = .of(style.writing_mode);
            self.tree.has_turned = is_turned;
            self.space = self.tree.page;
            self.tree.root = try self.element(none, child, .element, style);
            break;
        }
        if (self.tree.root == none) return;
        try self.fixup(self.tree.root);
        if (self.tree.has_first_lines) try first_line.arrange(self);
        if (self.tree.sheets != null) try sheets_mod.put(self);
    }

    /// `Tree.principal` before there is a box, and what that is by.
    fn principal(self: *Builder, root: LayoutNode, style: *const LayoutStyle) Allocator.Error!Tree.Flow {
        const kept = &self.tree.lines_of;
        kept.* = .{ .root = .of(style) };
        self.tree.body = 0;
        const local, const space = self.reader.name(root);
        if (space != .html or !std.mem.eql(u8, local, "html")) return kept.root;
        const inside = try self.reader.children(root);
        self.tree.body = self.reader.bodyAmong(inside);
        for (inside) |child| {
            if (self.reader.kind(child) != .element) continue;
            const named, const its_space = self.reader.name(child);
            if (its_space != .html or !std.mem.eql(u8, named, "body")) continue;
            const own = (try self.styleOf(child)) orelse continue;
            defer self.tree.styles.release(self.allocator, own);
            // (The first that has a box, as a pass that hears of another one finds it: incremental.zig `markBodies`.)
            if (own.display.box == .none or own.display.box == .contents) continue;
            kept.body = .of(own);
            kept.node = child.id;
            return if (style.contained or own.contained) kept.root else kept.body;
        }
        return kept.root;
    }

    /// A box more as the last one in `parent`. It takes the caller's reference on its style, and gives that back where there is no memory for it.
    pub fn append(self: *Builder, parent: Index, box: Box) Allocator.Error!Index {
        errdefer self.tree.styles.release(self.allocator, box.style);
        const index = try self.tree.add(self.allocator, box);
        if (parent != none) self.tree.link(parent, index);
        return index;
    }

    /// The box kind an element's (or pseudo-element box's) style makes, and
    /// what it is out of flow as - before block-in-inline (`fixup`), and
    /// before what holds a fixed one is known (`element`). A button "behaves as
    /// 'inline-block'" where it is inline (HTML 15.5.3). A replaced element whose
    /// display is a table part's "is handled instead as though the author had
    /// declared [...] inline" (CSS Tables 3 2.1), as a button is in the browsers.
    /// `floats`: not in a flex container, where `float` has no effect (CSS Flexbox
    /// 1 3).
    pub fn kindOf(style: *const LayoutStyle, replaced: Replaced, what: What, floats: bool) struct { Kind, OutOfFlow } {
        const out_of_flow: OutOfFlow = switch (style.position) {
            .absolute => if (style.top_layer) .page else .absolute,
            .fixed => .fixed,
            else => if (!floats) .no else switch (style.float) {
                .left => .float_left,
                .right => .float_right,
                .none => .no,
            },
        };
        // A `<br>` and a `<wbr>` are a part of the text around them, whatever their style says of their display and their position (Blink's LayoutBR and
        // LayoutWordBreak, and WebKit's RenderLineBreak, are a kind of text; in Gecko one with `display: block` or `float` is a box). So a line break in a
        // flex container is no item of its own (CSS Flexbox 1 4, "each child text sequence"), though the display of each child there is `block`.
        switch (what) {
            .line_break => return .{ .line_break, .no },
            .word_break => return .{ .inline_box, .no },
            .legend => return .{ .block, .legend },
            .other, .button => {},
        }
        var kind: Kind = undefined;
        const internal = style.display.box == .internal;
        const as_inline = internal and out_of_flow == .no and (replaced != .no or what == .button);
        if (as_inline) {
            kind = .atomic_inline;
        } else if (internal) {
            kind = switch (style.display.internal) {
                .ruby_base, .ruby_text, .ruby_base_container, .ruby_text_container => if (out_of_flow == .no) .inline_box else .block,
                else => .block,
            };
        } else if (style.display.outer == .block or out_of_flow != .no) {
            kind = .block;
        } else if (replaced != .no or style.display.inner != .flow and style.display.inner != .ruby or what == .button) {
            kind = .atomic_inline;
        } else {
            kind = .inline_box;
        }
        return .{ kind, out_of_flow };
    }

    /// What decides an element's kind besides its style.
    pub const What = enum { other, line_break, word_break, button, legend };

    /// Whether a legend of `style` is the rendered one of the box that it is in, `parent`: the first in a fieldset of those that are neither floated nor out of the flow
    /// (HTML 15.3.12). It is made as such, or as one block among others, and made again where it is the other one then (`takeOffered`).
    fn isRendered(self: *const Builder, parent: Index, style: *const LayoutStyle) bool {
        const tree = self.tree;
        if (parent == none or !tree.isFieldset(parent)) return false;
        if (style.float != .none or style.position == .absolute or style.position == .fixed) return false;
        var it = tree.children(parent);
        while (it.next()) |child| if (tree.get(child).out_of_flow == .legend) return false;
        return true;
    }

    /// Whether `node` is a `<br>` or a `<wbr>`, for who asks `kindOf` about one that has no box yet.
    pub fn breakIn(self: *Builder, node: LayoutNode) What {
        const local, const space = self.reader.name(node);
        if (space != .html) return .other;
        return if (std.mem.eql(u8, local, "br")) .line_break else if (std.mem.eql(u8, local, "wbr")) .word_break else .other;
    }

    /// Whether `local` names an HTML element whose box its attributes
    /// decide (a replaced element or a form control): an attribute change
    /// generates it again (incremental.zig).
    fn readsAttributes(named: ?Named) bool {
        return switch (named orelse return false) {
            .img, .video, .canvas, .iframe, .embed, .object, .audio, .textarea, .select, .meter, .progress, .svg, .input, .frameset, .legend => true,
            else => false,
        };
    }

    /// The HTML elements whose box is not that of their style alone. (Looked up once for each box
    /// that is made, for most are of none of these: `std.meta.stringToEnum` compares the names that
    /// are as long.)
    const Named = enum { br, wbr, body, table, td, th, col, colgroup, button, frameset, fieldset, legend, img, video, canvas, iframe, embed, object, audio, textarea, select, meter, progress, svg, input };

    /// What an element that is not the root is by its name.
    fn roleNamed(named: ?Named) HtmlRole {
        return switch (named orelse return .other) {
            .body => .body,
            .table => .table,
            .td, .th => .cell,
            .col, .colgroup => .column,
            .button => .button,
            .wbr => .word_break,
            .frameset => .frameset,
            .fieldset => .fieldset,
            .legend => .legend,
            else => .other,
        };
    }

    /// The box of element (or pseudo-element box) `node` with `style` (a
    /// reference the box takes) under `parent`, and its children's. (`childrenOf`,
    /// `boxOf` and this are on the stack once for each box around, so what each
    /// needs before the next is entered is in functions that have returned by then:
    /// block.Midway.)
    pub fn element(self: *Builder, parent: Index, node: LayoutNode, node_kind: platform.LayoutNodeKind, style: *const LayoutStyle) Allocator.Error!Index {
        var inside: Inside = .nothing;
        const index = try self.elementAlone(parent, node, node_kind, style, &inside);
        if (inside == .nothing) return index;
        // (What a part of a table that stands elsewhere is to be in counts from here on: it is made when all of the level is.)
        const boxes = 1 + if (parent == none) 0 else self.tree.get(parent).part().wrappersAround(self.tree.get(index).part());
        self.depth += boxes;
        defer self.depth -= boxes;
        const own = self.tree.get(index).style;
        switch (inside) {
            .select => try self.selectChildren(index, node, own),
            .foreign => try self.foreignIn(index, node, own),
            .group => try self.groupIn(index, node, own),
            .turned => try self.turnedChildren(self.tree.get(index).first_child, node),
            .children, .nothing => try self.childrenOf(index, node, own),
        }
        return index;
    }

    /// Whose boxes are still to be made in an element's box: its children's, a
    /// customizable select's (`selectChildren`), a drawing's (`foreignIn`), or those of a
    /// group of options (`groupIn`).
    /// Or its children's in the box of nobody that is in it (`turnedInside`).
    const Inside = enum { nothing, children, select, foreign, group, turned };

    /// `node`'s children in turned box `index`, all that its element's box has.
    pub noinline fn turnedChildren(self: *Builder, index: Index, node: LayoutNode) Allocator.Error!void {
        const around = self.space;
        const style = self.tree.get(index).style;
        self.space = @bitCast(style.space);
        self.depth += 1;
        defer {
            self.space = around;
            self.depth -= 1;
        }
        try self.childrenOf(index, node, style);
    }

    /// `element` without its children.
    noinline fn elementAlone(self: *Builder, parent: Index, node: LayoutNode, node_kind: platform.LayoutNodeKind, own_style: *const LayoutStyle, inside: *Inside) Allocator.Error!Index {
        var style = own_style;
        // (Until a box has it.)
        var is_held = true;
        errdefer if (is_held) self.tree.styles.release(self.allocator, own_style);
        var local: []const u8 = "";
        var html = false;
        var space: platform.LayoutNamespace = .other;
        // (Nothing else has a box there: `foreignIn`.)
        const is_foreign = parent != none and self.tree.get(parent).isDrawing();
        if (node_kind == .element) {
            const name = self.reader.name(node);
            local = name[0];
            space = name[1];
            html = space == .html and !is_foreign;
        }
        // `local` is borrowed until the next read: what it decides, first.
        const named: ?Named = if (html) std.meta.stringToEnum(Named, local) else null;
        const is_input = named == .input;
        const is_image = named == .img;
        const is_select = named == .select;
        const in_list: HtmlRole = if (html and (self.tree.list_boxes != 0 or self.tree.has_top_layer)) self.roleInList(parent, local) else .other;
        var role: HtmlRole = if (html and parent == none) .root else roleNamed(named);
        const svg = space == .svg and std.mem.eql(u8, local, "svg");
        const foreign_svg = svg and parent != none;
        if (svg and parent == none) role = .drawing;
        // (Its facts are read once more when it has its box: a record that is none would be a wide gap on the stack of every element of every page.)
        const part_of_formula: ?platform.LayoutMath.Kind = if (space == .mathml) self.formulaKind(node, own_style) else null;
        if (part_of_formula) |which| role = if (which == .space) .space else .formula;
        const reads_attributes = readsAttributes(named) or foreign_svg or role == .cell or role == .column or in_list != .other or part_of_formula != null;
        // (Everything in a set that has a box is one, or a set itself: `isFramed`. A frame that is in none shows nothing, HTML 15.6.)
        const framed = role != .frameset and parent != none and self.tree.get(parent).html_role == .frameset;
        // How many rows a list box shows (HTML 15.5.16), which lays out its children, as a
        // customizable select does (`appearance: base-select`). Neither is a replaced box.
        const rows: f64 = if (is_select) try self.rowsOf(node) else 0;
        if (rows != 0) role = .list_box else if (in_list != .other) role = in_list;
        const base_select = is_select and style.base_select and rows == 0;
        var replaced: Replaced = if (base_select or rows != 0) .no else if (framed) .frame else if (is_select) .select else if (html) try self.replacedKind(node, named) else if (foreign_svg) .svg else .no;
        // (In quirks mode a picture that is not there and has both of its sizes is a box of them, HTML 15.4.2.)
        if (is_image and replaced == .no and self.quirks == .quirks and style.width.kind != .auto and style.height.kind != .auto) replaced = .image;
        if (style.is_picture and parent != none and !is_foreign and (html or !svg)) replaced = .image;
        // (In Chrome, Firefox and Safari it is as any other box then, and what is in it stands at its top: no button's layout.)
        if (style.holds_generated and is_input) {
            replaced = .no;
            role = .ticked;
        }
        if (replaced == .no and role == .other) {
            if (is_image) role = .alternative;
            if (is_input) role = if (self.reader.naturalSize(node).nested_content) .alternative else .input_button;
        }
        if (is_foreign) {
            role = .foreign_object;
            self.tree.has_foreign = true;
        }
        const floats = parent == none or !self.tree.get(parent).isItemContainer();
        // (`seat` gave a reference of its own.)
        const is_seated = own_style.writing_mode != .horizontal_tb or !self.space.isNone();
        if (is_seated) style = try self.seat(own_style, self.space, role, replaced);
        defer if (is_seated) self.tree.styles.release(self.allocator, own_style);
        is_held = false;
        var kind, var out_of_flow = kindOf(style, replaced, if (named == .br) .line_break else if (role == .word_break) .word_break else if (role.isButton() or role == .alternative or role == .ticked) .button else if (role == .legend and self.isRendered(parent, style)) .legend else .other, floats);
        // (Each child of an element of a formula stands in its place there, as a flex item does whose display the source has said so of: CSS Display 3 2.7.)
        if (!floats and kind == .atomic_inline and self.tree.get(parent).style.display.inner == .math) kind = .block;
        if (style.top_layer) self.tree.has_top_layer = true;
        if (style.clip_path) self.tree.has_clip_paths = true;
        if (style.transformed) self.tree.any_moved = true;
        if (style.blends) self.tree.any_blends = true;
        if (out_of_flow == .fixed) {
            self.tree.has_fixed = true;
            if (!style.top_layer and self.tree.holderOfFixed(parent) != none) {
                out_of_flow = .fixed_held;
                self.tree.has_fixed_held = true;
            }
        }
        const index = try self.append(parent, .{
            .node = node,
            .node_kind = node_kind,
            .kind = kind,
            .style = style,
            .replaced = replaced,
            .html_role = role,
            .out_of_flow = out_of_flow,
            .flags = .{ .reads_attributes = reads_attributes or base_select },
        });
        try self.tree.hearColumns(self.allocator, index, style);
        try self.tree.by_node.put(self.allocator, node.id, index);
        self.passesNoneOn(node);
        if (role == .cell or role == .column or part_of_formula == .cell) _ = try self.readSpan(index);
        if (part_of_formula != null) try self.keepFacts(index, node, own_style);
        const part = self.tree.get(index).part();
        if (part == .table and style.border_collapse) try self.tree.collapsing.put(self.allocator, index, true);
        if ((part == .column or part == .column_group) and style.visibility == .collapse) self.tree.hides_columns = true;
        if (style.position == .sticky) try self.tree.sticky.put(self.allocator, index, {});
        if (style.size_container and node_kind == .element) try self.tree.keepContainer(self.allocator, index, self.tree.get(index).holdsNoBox() or self.tree.skips(style));
        if (role == .list_box) {
            self.tree.selects += 1;
            self.tree.list_boxes += 1;
            try self.tree.naturals.put(self.allocator, index, .{ .height = rows });
        }
        if (replaced != .no) {
            if (replaced == .select) self.tree.selects += 1;
            try self.tree.naturals.put(self.allocator, index, try self.naturalOf(node, replaced));
            // (Its popup is there, whatever its button is drawn as.)
            if (replaced == .select and style.picker_open) inside.* = .select;
            if (replaced != .svg) return index;
        }
        if (replaced == .svg or role == .drawing) {
            try self.tree.drawings.put(self.allocator, index, false);
            if (!self.tree.skips(style)) inside.* = .foreign;
            return index;
        }
        if (self.tree.get(index).more.waits) return index;
        if (self.tree.skips(style) or self.tree.get(index).isBarren() or role == .space) return index;
        const turns = turnsInside(style, role, replaced);
        const holder = if (turns) try self.turnedInside(index, own_style) else index;
        if (role == .alternative) try self.signIn(holder, self.tree.get(holder).style);
        if (node_kind != .element or role == .input_button or role == .alternative) {
            try self.write(index);
            return index;
        }
        if (turns) {
            inside.* = .turned;
            return index;
        }
        if (role == .option) {
            // Its label, read when laid out.
            try self.textIn(index, node, style);
            return index;
        }
        inside.* = if (base_select) .select else if (role == .option_group) .group else .children;
        return index;
    }

    noinline fn formulaKind(self: *const Builder, node: LayoutNode, style: *const LayoutStyle) ?platform.LayoutMath.Kind {
        return if (self.formulaIn(node, style)) |facts| facts.kind else null;
    }

    noinline fn keepFacts(self: *Builder, index: Index, node: LayoutNode, style: *const LayoutStyle) Allocator.Error!void {
        if (self.formulaIn(node, style)) |*facts| try self.tree.keepFormula(self.allocator, index, facts);
    }

    /// What element `node` says of its layout, whose `style` has `math` in its display; null for one that is none of MathML's.
    pub fn formulaIn(self: *const Builder, node: LayoutNode, style: *const LayoutStyle) ?platform.LayoutMath {
        const inner = style.display.inner;
        if (inner != .math and inner != .math_text and !(style.display.box == .normal and inner == .table)) return null;
        if (self.reader.name(node)[1] != .mathml) return null;
        const facts = self.reader.math(node);
        // (Any other element with `display: table` is as one of HTML's.)
        return if ((inner == .table) == (facts.kind == .table)) facts else null;
    }

    /// The box of the text that `node` says it shows (LayoutSource.text), if any, in box `parent`
    /// of `style`.
    pub fn textIn(self: *Builder, parent: Index, node: LayoutNode, style: *const LayoutStyle) Allocator.Error!void {
        // (Columns alone have a box in a group of these.)
        if (self.tree.get(parent).part() == .column_group) return;
        const content = self.reader.text(node);
        if (content.len == 0) return;
        self.tree.styles.retain(style);
        _ = try self.append(parent, .{ .node = .none, .node_kind = .text, .kind = .text, .style = style, .cache = .{ .width = Box.textHash(content) } });
    }

    /// What HTML element `local` is in a list box, whose box, or one in it, is `parent`; `.other`
    /// anywhere else.
    noinline fn roleInList(self: *const Builder, parent: Index, local: []const u8) HtmlRole {
        const is_group = std.mem.eql(u8, local, "optgroup");
        if (!is_group and !std.mem.eql(u8, local, "option")) return .other;
        const list = self.tree.listBoxOf(parent);
        if (list == none) return if (is_group and self.tree.isInPicker(parent)) .option_group else .other;
        return if (is_group) .option_group else if (self.tree.nodeStyle(list).base_select) .drawn_option else .option;
    }

    /// How many rows select `node` shows as a list box, and 0 if it is a drop-down box (HTML
    /// 15.5.16): its display size, which is 4 with `multiple` where it says none (4.10.7).
    fn rowsOf(self: *Builder, node: LayoutNode) Allocator.Error!f64 {
        const multiple = (try self.reader.attribute(node, "multiple")) != null;
        const rows = try self.number(node, "size", if (multiple) 4 else 1);
        // (One row of many choices is the button of a popup.)
        return if (rows > 1) rows else 0;
    }

    /// The boxes in `parent`, option group `node`'s: a row with its label, one with nothing in it
    /// where the page has none, and its children's. Not above a `<legend>`, which is the label
    /// then (HTML 4.10.9).
    pub fn groupIn(self: *Builder, parent: Index, node: LayoutNode, style: *const LayoutStyle) Allocator.Error!void {
        const has_legend = for (try self.reader.children(node)) |child| {
            if (self.reader.kind(child) != .element) continue;
            const named = self.reader.name(child);
            if (named[1] == .html and std.mem.eql(u8, named[0], "legend")) break true;
        } else false;
        if (!has_legend and self.tree.get(parent).part() != .column_group) {
            var row = anonymousStyle(style);
            const list = self.tree.listBoxOf(parent);
            if (list == none or self.tree.nodeStyle(list).base_select) {
                // As such a list, and the popup of a select, has a legend: `padding-inline: 0.5em; min-block-size: 1lh` (HTML 15.5.16).
                row.min_height = .fixed(style_mod.lineHeight(style, text_metrics.Font.of(style)));
                row.padding = .{ .{}, .fixed(0.5 * style.font_size), .{}, .fixed(0.5 * style.font_size) };
            } else {
                // As the other has an option (html.css).
                row.min_height = .fixed(1.2 * style.font_size);
                row.padding = .{ .{}, .fixed(2), .fixed(1), .fixed(2) };
            }
            const kept = try self.tree.styles.intern(self.allocator, &row);
            const label = try self.append(parent, .{ .node = .none, .node_kind = .none, .kind = .block, .style = kept, .html_role = .group_label });
            try self.textIn(label, node, kept);
        }
        try self.childrenOf(parent, node, style);
    }

    /// What is written in box `index`: a pseudo-element's text, or the label of a button or of a picture, which is read when it is laid out;
    /// and the pictures among it (LayoutStyle.pictures). "Each value specified contributes an inline-level box to the element's contents, in the
    /// order specified. For <image>, this is an inline anonymous replaced element; for the others, it's an anonymous inline run of text" (CSS
    /// Content 3 1.1).
    pub noinline fn write(self: *Builder, index: Index) Allocator.Error!void {
        const tree = self.tree;
        const its = tree.get(index);
        if (its.style.display.list_item and (its.node_kind == .before or its.node_kind == .after or its.node_kind == .legend)) try self.markerIn(tree.insideOf(index), its.node);
        const content = self.reader.text(tree.get(index).node);
        return self.writeIn(tree.insideOf(index), content, style_mod.picturesOf(tree.nodeStyle(index)));
    }

    /// The marker of the pseudo-element `item`, a list item, whose box is `parent`: there is one for it as for an element's (CSS Pseudo 4 4.1).
    noinline fn markerIn(self: *Builder, parent: Index, item: LayoutNode) Allocator.Error!void {
        const source = self.reader.source;
        const marker = (source.markerOf orelse return)(source.context, item);
        if (marker.id != 0) try self.childOf(parent, marker, self.tree.get(parent).style);
    }

    fn writeIn(self: *Builder, index: Index, content: []const u8, pictures: []const platform.LayoutPicture) Allocator.Error!void {
        const tree = self.tree;
        const style = tree.nodeStyle(index);
        const hash = Box.textHash(content);
        const length = content.len;
        var at: usize = 0;
        for (pictures) |*picture| {
            if (picture.at > at and at < length) try self.writeText(index, style, hash);
            at = @max(at, picture.at);
            // An item where it is in a flex container or a grid, as in Firefox 162. (In Chrome 160 and Safari 27.3 it is on a line of nobody's, with
            // the texts beside it, and the room for the letters that hang below a line is under it.)
            const is_item = tree.get(index).isItemContainer();
            var value = anonymousStyle(style);
            value.display = .{ .outer = if (is_item) .block else .inline_ };
            const kept = try tree.styles.intern(self.allocator, &value);
            const made = try self.append(index, .{ .node = .none, .node_kind = .none, .kind = if (is_item) .block else .atomic_inline, .replaced = .image, .style = kept });
            try tree.naturals.put(self.allocator, made, picture.size);
        }
        if (at < length) try self.writeText(index, style, hash);
    }

    /// `hash`: of all that is written in `parent` (`Box.textHash`).
    fn writeText(self: *Builder, parent: Index, style: *const LayoutStyle, hash: f64) Allocator.Error!void {
        self.tree.styles.retain(style);
        _ = try self.append(parent, .{ .node = .none, .node_kind = .text, .kind = .text, .style = style, .cache = .{ .width = hash } });
    }

    /// What the attributes of cell or column `index` say (HTML 4.9.11, 4.9.4): whether that is another thing than it was.
    pub fn readSpan(self: *Builder, index: Index) Allocator.Error!bool {
        const tree = self.tree;
        const node = tree.get(index).node;
        // (3.5.3: of an `mtd` "always reading colspan as columnspan".)
        const of_formula = tree.get(index).html_role == .formula;
        const is_cell = tree.get(index).html_role == .cell or of_formula;
        const span: Span = .{
            .columns = try self.countIn(node, if (of_formula) "columnspan" else if (is_cell) "colspan" else "span", 1, 1000),
            .rows = if (is_cell) try self.countIn(node, "rowspan", 0, 65534) else 1,
            .nowrap = is_cell and !of_formula and self.quirks == .quirks and try self.reader.attribute(node, "nowrap") != null,
        };
        const was = tree.spanOf(index);
        if (std.meta.eql(span, was)) return false;
        if (std.meta.eql(span, Span{})) _ = tree.spans.swapRemove(index) else try tree.spans.put(self.allocator, index, span);
        return true;
    }

    /// "the rules for parsing non-negative integers" (HTML 2.3.4.2) for a count of columns or rows, which is 1 where they find none, or one that is less
    /// than `least`, and `most` where it is more.
    fn countIn(self: *Builder, node: LayoutNode, name: []const u8, least: u16, most: u16) Allocator.Error!u16 {
        const raw = (try self.reader.attribute(node, name)) orelse return 1;
        var value = std.mem.trimStart(u8, raw, " \t\n\r\x0c");
        const is_negative = value.len != 0 and value[0] == '-';
        if (is_negative or (value.len != 0 and value[0] == '+')) value = value[1..];
        if (value.len == 0 or !std.ascii.isDigit(value[0])) return 1;
        var count: u32 = 0;
        for (value) |digit| {
            if (!std.ascii.isDigit(digit)) break;
            count = @min(count * 10 + (digit - '0'), 65535);
        }
        if (count < least or (is_negative and count != 0)) return 1;
        return @intCast(@min(count, most));
    }

    /// The sign for a picture that is not there (HTML 15.4.2, "optionally with an icon indicating that an image is missing"), in the box
    /// `index` of its text, whose style is `style`: 16 by 16 px, where a line begins, and the text goes around it. (Chrome's: Blink's
    /// HTMLImageFallbackHelper. Firefox has none beside a text.)
    noinline fn signIn(self: *Builder, index: Index, style: *const LayoutStyle) Allocator.Error!void {
        var sign = anonymousStyle(style);
        sign.float = if (style.direction == .rtl) .right else .left;
        sign.width = .fixed(16);
        sign.height = .fixed(16);
        const kept = try self.tree.styles.intern(self.allocator, &sign);
        _ = try self.append(index, .{ .node = .none, .node_kind = .none, .kind = .block, .style = kept, .out_of_flow = if (style.direction == .rtl) .float_right else .float_left });
    }

    /// The boxes of the foreignObject elements that the drawing of `node` shows, whose
    /// box is `parent`, each with what is in it (SVG 2 12.1).
    pub fn foreignIn(self: *Builder, parent: Index, node: LayoutNode, style: *const LayoutStyle) Allocator.Error!void {
        for (try self.reader.foreignObjects(node, .{})) |*found| {
            if (self.moved and !foreign.isReached(self.tree, self.reader, node, found.node)) {
                self.unreached = true;
                continue;
            }
            try self.childOf(parent, found.node, style);
        }
    }

    /// A customizable select's children (HTML 15.5.16): "the first child element of the select if the first child element is a button" is its own content; the rest is in the box of its ::picker(select), which
    /// is there while the picker is shown and is a popover: in the top layer, placed by the select (anchors.zig).
    pub fn selectChildren(self: *Builder, parent: Index, node: LayoutNode, style: *const LayoutStyle) Allocator.Error!void {
        const children = try self.reader.children(node);
        const holder: LayoutNode = for (children) |child| {
            if (self.reader.kind(child) == .picker) break child;
        } else .none;
        var is_past = false;
        const rest = try self.reader.scratch.alloc(LayoutNode, children.len);
        var count: usize = 0;
        for (children) |child| switch (self.reader.kind(child)) {
            .picker => {},
            // (What stands beside what is in the button, and the button's own text.)
            .backdrop, .marker, .before, .after, .picker_icon, .label => try self.childOf(parent, child, style),
            else => |kind| {
                if (!is_past and kind == .element) {
                    is_past = true;
                    const named = self.reader.name(child);
                    if (named[1] == .html and std.mem.eql(u8, named[0], "button")) {
                        try self.childOf(parent, child, style);
                        continue;
                    }
                }
                rest[count] = child;
                count += 1;
            },
        };
        if (holder.id == 0 or !style.picker_open) return;
        var run: Run = .{ .parent = parent, .style = style, .children = rest[0..count], .holder = holder };
        defer run.end(self);
        try self.enterHolder(&run);
        if (run.parent != parent) try self.tree.by_node.put(self.allocator, holder.id, run.parent);
        for (run.children) |child| try self.childOf(run.parent, child, run.style);
    }

    /// Flat-tree siblings whose boxes are being made, where, and the style their
    /// text takes: `childrenOf`'s node's children, or a display: contents
    /// element's.
    const Run = struct {
        children: []const LayoutNode = &.{},
        next: usize = 0,
        parent: Index,
        style: *const LayoutStyle,
        /// It holds a reference of `style`.
        holds: bool = false,
        /// Which of a details element's children they are (`detailsRuns`): its contents, which are in a box of their own from when the
        /// run begins (`enterContents`).
        contents: enum { no, to_enter, entered } = .no,
        /// ... after the line for a legend, of an element that has no summary.
        legend: bool = false,
        /// The node of ::details-content, if it has a style (LayoutStyle.details_own).
        holder: LayoutNode = .none,

        fn end(self: Run, builder: *Builder) void {
            if (self.contents == .entered) builder.depth -= 1;
            if (self.holds) builder.tree.styles.release(builder.allocator, self.style);
        }
    };

    /// The run whose boxes are made now, and those that it interrupted, in the pass's scratch.
    const Runs = struct {
        run: Run,
        outer: std.ArrayList(Run) = .empty,

        /// The next node whose box is made; null once the last run has ended.
        noinline fn next(self: *Runs, builder: *Builder) Allocator.Error!?LayoutNode {
            while (self.run.next == self.run.children.len) {
                self.run.end(builder);
                self.run = self.outer.pop() orelse return null;
                if (self.run.contents == .to_enter) try builder.enterContents(&self.run);
            }
            defer self.run.next += 1;
            return self.run.children[self.run.next];
        }

        /// The children of `node`, an element with no box of its own whose `style` is this run's to release, come in its place.
        noinline fn interrupt(self: *Runs, builder: *Builder, node: LayoutNode, style: *const LayoutStyle) Allocator.Error!void {
            self.outer.append(builder.reader.scratch, self.run) catch |err| {
                builder.tree.styles.release(builder.allocator, style);
                return err;
            };
            self.run = .{ .parent = self.run.parent, .style = style, .holds = true };
            try builder.enter(&self.outer, &self.run, node);
        }

        /// After an error.
        noinline fn abandon(self: *Runs, builder: *Builder) void {
            self.run.end(builder);
            for (self.outer.items) |interrupted| interrupted.end(builder);
        }
    };

    /// The boxes of `node`'s flat-tree children, under `parent`; `style` is `node`'s. The children of a display: contents element are
    /// `parent`'s boxes too, in its place: such elements in one another are a list here, not a call each - none makes a box, so
    /// `max_depth` counts none of them (GitHub #830).
    pub fn childrenOf(self: *Builder, parent: Index, node: LayoutNode, style: *const LayoutStyle) Allocator.Error!void {
        var runs: Runs = .{ .run = .{ .parent = parent, .style = style } };
        errdefer runs.abandon(self);
        try self.enter(&runs.outer, &runs.run, node);
        while (try runs.next(self)) |child| {
            const inner = (try self.boxOf(runs.run.parent, child, runs.run.style)) orelse continue;
            try runs.interrupt(self, child, inner);
        }
    }

    /// `run`, which has the parent and the style of `node`'s children, given the children.
    noinline fn enter(self: *Builder, outer: *std.ArrayList(Run), run: *Run, node: LayoutNode) Allocator.Error!void {
        run.children = try self.reader.children(node);
        if (run.style.details) try self.detailsRuns(outer, run);
        const parent = self.tree.get(run.parent);
        const is_list = if (parent.html_role == .turned) self.tree.get(parent.parent).html_role == .list_box and self.tree.get(parent.parent).node.id == node.id else parent.html_role == .list_box and parent.node.id == node.id;
        if (is_list) run.children = try self.elementsAmong(run.children);
    }

    /// Those of a list box's children that have a box in it: no text that is right in the select is
    /// shown, nor is anything before or after them, in Firefox and Safari as in a drop-down box
    /// (Chrome shows a ::before).
    noinline fn elementsAmong(self: *Builder, children: []const LayoutNode) Allocator.Error![]const LayoutNode {
        const elements = try self.reader.scratch.alloc(LayoutNode, children.len);
        var count: usize = 0;
        for (children) |child| if (self.reader.kind(child) == .element) {
            elements[count] = child;
            count += 1;
        } else self.noBox(child);
        return elements[0..count];
    }

    /// A details element's children (HTML 15.5.5), in the two slots of its shadow tree: its first summary child - a line for "its own
    /// legend" where there is none, by the source's word (`LayoutNodeKind.legend`) or an empty one - and the rest in a block of its own, whose contents a closed
    /// one skips as `content-visibility: hidden` does. `run` is what comes before that block from here on; that block's contents and
    /// what comes after it are the two runs that it interrupts.
    ///
    /// The two are the items of a details that is a flex or a grid container, and its parent's children where its `display` is
    /// `contents`, as in Chrome, Firefox and Safari.
    fn detailsRuns(self: *Builder, outer: *std.ArrayList(Run), run: *Run) Allocator.Error!void {
        const style = run.style;
        var holder: LayoutNode = .none;
        const children = if (style.details_own) try self.withoutHolder(run.children, &holder) else run.children;
        const parts = try self.reader.scratch.alloc(LayoutNode, children.len);
        // ::marker and ::before stand first, and the legend behind them; ::after last (LayoutSource.children).
        var has_legend = false;
        var first: usize = 0;
        while (first < children.len) : (first += 1) switch (self.reader.kind(children[first])) {
            .backdrop, .marker, .before => parts[first] = children[first],
            .legend => {
                parts[first] = children[first];
                has_legend = true;
            },
            else => break,
        };
        const last = if (children.len > first and self.reader.kind(children[children.len - 1]) == .after) children.len - 1 else children.len;
        const summary = for (children[first..last], first..) |child, at| {
            if (self.reader.kind(child) != .element) continue;
            const named = self.reader.name(child);
            if (named[1] == .html and std.mem.eql(u8, named[0], "summary")) break at;
        } else null;
        if (summary) |at| {
            parts[first] = children[at];
            @memcpy(parts[first + 1 ..][0 .. at - first], children[first..at]);
            @memcpy(parts[at + 1 .. last], children[at + 1 .. last]);
            first += 1;
        } else @memcpy(parts[first..last], children[first..last]);
        const contents = parts[first..last];
        const skipped = !style.details_open and !self.tree.lays_out_skipped;
        if (skipped) for (contents) |child| self.noBox(child);
        try outer.ensureUnusedCapacity(self.reader.scratch, 2);
        // The last to end holds the style.
        outer.appendAssumeCapacity(.{ .parent = run.parent, .style = style, .children = children[last..], .holds = run.holds });
        outer.appendAssumeCapacity(.{ .parent = run.parent, .style = style, .children = if (skipped) &.{} else contents, .contents = .to_enter, .legend = summary == null and !has_legend, .holder = holder });
        run.holds = false;
        run.children = parts[0..first];
    }

    /// `children` but for the ::details-content among them, which goes to `holder`.
    noinline fn withoutHolder(self: *Builder, children: []const LayoutNode, holder: *LayoutNode) Allocator.Error![]const LayoutNode {
        for (children, 0..) |child, i| {
            if (self.reader.kind(child) != .details_content) continue;
            holder.* = child;
            return std.mem.concat(self.reader.scratch, LayoutNode, &.{ children[0..i], children[i + 1 ..] });
        }
        return children;
    }

    /// `enterContents`, of contents whose box has a style of its own, `run.holder`'s: none is made where that has `display: none` or `contents`.
    noinline fn enterHolder(self: *Builder, run: *Run) Allocator.Error!void {
        run.contents = .entered;
        self.depth += 1;
        const read = (try self.styleOf(run.holder)) orelse return self.skipRest(run);
        switch (read.display.box) {
            .none => {
                self.tree.styles.release(self.allocator, read);
                return self.skipRest(run);
            },
            .contents => {
                errdefer self.tree.styles.release(self.allocator, read);
                run.style = try self.placed(read);
                run.holds = true;
                return;
            },
            else => {},
        }
        // (Its lines run as those of the element do. TODO: a `writing-mode` that a page says for it alone.)
        defer self.tree.styles.release(self.allocator, read);
        var own = read.*;
        turn_mod.turnStyle(&own, self.space);
        self.lieAsAround(&own, run.parent);
        const style = try self.tree.styles.intern(self.allocator, &own);
        const kind, var out_of_flow = kindOf(style, .no, .other, run.parent == none or !self.tree.get(run.parent).isItemContainer());
        if (out_of_flow == .fixed) {
            self.tree.has_fixed = true;
            if (!style.top_layer and self.tree.holderOfFixed(run.parent) != none) {
                out_of_flow = .fixed_held;
                self.tree.has_fixed_held = true;
            }
        }
        if (style.top_layer) self.tree.has_top_layer = true;
        if (style.clip_path) self.tree.has_clip_paths = true;
        if (style.transformed) self.tree.any_moved = true;
        if (style.blends) self.tree.any_blends = true;
        const box = try self.append(run.parent, .{ .node = run.holder, .node_kind = self.reader.kind(run.holder), .kind = kind, .style = style, .out_of_flow = out_of_flow });
        try self.tree.hearColumns(self.allocator, box, style);
        if (style.position == .sticky) try self.tree.sticky.put(self.allocator, box, {});
        if (self.offered) |offered| if (offered.holds(run.parent)) try offered.inner.append(self.reader.scratch, box);
        run.parent = box;
        run.style = style;
        if (self.tree.skips(style)) return self.skipRest(run);
    }

    /// Nothing in `run` has a box.
    fn skipRest(self: *Builder, run: *Run) void {
        for (run.children) |child| self.noBox(child);
        run.children = &.{};
    }

    /// `style`, of a box of nobody in a details element, has its lines as `parent` does that it is in. (That is the element's own box, but where its `display` is `contents`.
    /// APPROXIMATION: a `writing-mode` of such a one says nothing then, where each of its two slots would be a box with lines of its own.)
    fn lieAsAround(self: *const Builder, style: *LayoutStyle, parent: Index) void {
        const around = self.tree.get(parent).style;
        style.writing_mode = around.writing_mode;
        style.space = around.space;
    }

    /// The box of a details element's contents, `run`'s, made after what comes before it.
    fn enterContents(self: *Builder, run: *Run) Allocator.Error!void {
        const style = run.style;
        if (run.legend) {
            var legend = anonymousStyle(style);
            legend.line_if_empty = true;
            self.lieAsAround(&legend, run.parent);
            const legend_style = try self.tree.styles.intern(self.allocator, &legend);
            _ = try self.append(run.parent, .{ .node = .none, .node_kind = .none, .kind = .block, .style = legend_style });
        }
        if (run.holder.id != 0) return self.enterHolder(run);
        var contents = anonymousStyle(style);
        self.lieAsAround(&contents, run.parent);
        if (!style.details_open) {
            contents.content_visibility_hidden = true;
            contents.size_containment = .size;
            contents.contained = true;
            contents.paint_containment = true;
            contents.layout_containment = true;
        }
        const contents_style = try self.tree.styles.intern(self.allocator, &contents);
        const box = try self.append(run.parent, .{ .node = .none, .node_kind = .none, .kind = .block, .style = contents_style });
        if (self.offered) |offered| if (offered.holds(run.parent)) try offered.inner.append(self.reader.scratch, box);
        run.parent = box;
        run.contents = .entered;
        self.depth += 1;
    }

    /// The boxes of flat-tree child `child`, appended under `parent`.
    pub fn childOf(self: *Builder, parent: Index, child: LayoutNode, parent_style: *const LayoutStyle) Allocator.Error!void {
        const style = (try self.boxOf(parent, child, parent_style)) orelse return;
        defer self.tree.styles.release(self.allocator, style);
        try self.childrenOf(parent, child, style);
    }

    /// The box of flat-tree child `child`, with what is in it, appended under
    /// `parent`. For an element with display: contents, whose children's boxes
    /// are the caller's to make in its place, its style: a reference the caller
    /// owns.
    fn boxOf(self: *Builder, parent: Index, child: LayoutNode, parent_style: *const LayoutStyle) Allocator.Error!?*const LayoutStyle {
        var met: Met = undefined;
        switch (try self.meet(parent, child, parent_style, &met)) {
            .passed => return null,
            .contents => return met.style,
            .box => {
                const made = try self.element(parent, child, met.kind, met.style);
                if (self.offered != null) try self.noteMade(parent, made);
                return null;
            },
        }
    }

    /// A child whose box, or whose children's boxes in its place, are still to be made: what it is, and its style, a reference
    /// whoever makes them owns.
    const Met = struct { style: *const LayoutStyle, kind: platform.LayoutNodeKind };

    /// `box`, an element's, was made under `parent`, which may be in the level that is generated again.
    noinline fn noteMade(self: *Builder, parent: Index, box: Index) Allocator.Error!void {
        const offered = self.offered.?;
        if (offered.holds(parent)) try offered.made.append(self.reader.scratch, box);
    }

    /// Whether `child` of a frameset has a rectangle there: a frame, or another set (HTML 15.6 step 6).
    noinline fn isFramed(self: *Builder, child: LayoutNode) bool {
        if (self.reader.kind(child) != .element) return false;
        const local, const namespace = self.reader.name(child);
        return namespace == .html and (std.mem.eql(u8, local, "frame") or std.mem.eql(u8, local, "frameset"));
    }

    /// Whether text `node`, which `style` has combined, is spaces alone where a line of block `parent` begins: they collapse there, and are no letter. (Behind something on a line they are one, as in
    /// Chrome 160, Firefox 162 and Safari 27.3.)
    noinline fn beginsWithNothing(self: *Builder, parent: Index, node: LayoutNode, style: *const LayoutStyle) bool {
        if (parent == none or self.tree.get(parent).kind == .inline_box or !@import("letters.zig").collapsesSpaces(style)) return false;
        for (self.reader.text(node)) |byte| if (!std.ascii.isWhitespace(byte)) return false;
        self.tree.has_combined_spaces = true;
        var before: ?Index = null;
        var it = self.tree.children(parent);
        while (it.next()) |child| if (self.tree.get(child).inFlow()) {
            before = child;
        };
        return switch (self.tree.get(before orelse return true).kind) {
            .text, .inline_box, .atomic_inline, .line_break, .anonymous_block => false,
            .block => true,
        };
    }

    /// Flat-tree child `child` of `parent`: a text has its box here; an element that is to have one (`box`), or its children in
    /// its place (`contents`), is `met`.
    noinline fn meet(self: *Builder, parent: Index, child: LayoutNode, parent_style: *const LayoutStyle, met: *Met) Allocator.Error!enum { passed, contents, box } {
        self.tree.visits += 1;
        if (parent != none and self.tree.get(parent).html_role == .frameset and !self.isFramed(child)) {
            self.noBox(child);
            return .passed;
        }
        // "Children of a 'table-column-group' which are not 'table-column' are treated as if they had 'display: none'" (CSS Tables 3 2.2.1).
        const columns_alone = parent != none and self.tree.get(parent).part() == .column_group;
        switch (self.reader.kind(child)) {
            .text, .label => {
                if (columns_alone or self.reader.text(child).len == 0) {
                    self.noBox(child);
                    return .passed;
                }
                // (One in an element without a box is on the lines of what is around that.)
                const is_one = parent_style.combines and self.space.crosses;
                if (is_one and self.beginsWithNothing(parent, child, parent_style)) {
                    self.noBox(child);
                    return .passed;
                }
                const holder = if (is_one) try self.combined(parent, parent_style, child) else parent;
                const own_style = if (is_one) self.tree.get(holder).style else parent_style;
                self.tree.styles.retain(own_style);
                const index = try self.append(holder, .{ .node = child, .node_kind = .text, .kind = .text, .style = own_style });
                try self.tree.by_node.put(self.allocator, child.id, index);
            },
            .element, .backdrop, .before, .after, .marker, .checkmark, .picker_icon, .legend => |kind| {
                if (self.depth >= max_depth) {
                    self.noBox(child);
                    return .passed;
                }
                // An element box of the level being generated again, whose
                // own subtree is current: linked as it is (incremental.zig).
                if (kind == .element) if (self.offered) |offered| if (try self.takeOffered(offered, child, parent)) |kept| {
                    self.tree.link(parent, kept);
                    return .passed;
                };
                const read = try self.styleOf(child);
                if (self.seen) |seen| {
                    errdefer if (read) |style| self.tree.styles.release(self.allocator, style);
                    _ = try seen.add(self.reader.scratch, child.id);
                }
                const style = read orelse {
                    self.noBox(child);
                    if (self.tree.defers) try self.tree.unsaid.put(self.allocator, child.id, {});
                    return .passed;
                };
                switch (style.display.box) {
                    .none => {
                        self.tree.styles.release(self.allocator, style);
                        self.noBox(child);
                        self.passesNoneOn(child);
                        return .passed;
                    },
                    .contents => {
                        self.noBox(child);
                        errdefer self.tree.styles.release(self.allocator, style);
                        // (The two boxes of a details element, which are its parent's children then, are no columns.)
                        if (columns_alone and style.details) {
                            self.tree.styles.release(self.allocator, style);
                            self.passesNoneOn(child);
                            return .passed;
                        }
                        if (kind == .element) {
                            try self.tree.contents.put(self.allocator, child.id, .{ .level = self.tree.levelNode(parent), .skips = style.details and !style.details_open });
                            if (style.anchors != null or self.tree.anchors.boxless.count() != 0) try anchors_mod.hearBoxless(self.tree, self.allocator, child.id, style);
                            met.* = .{ .style = try self.placed(style), .kind = kind };
                            return .contents;
                        }
                        // (`Reader.standsAlone`.)
                        if (kind == .before or kind == .after) {
                            met.* = .{ .style = style, .kind = kind };
                            return .box;
                        }
                        self.tree.styles.release(self.allocator, style);
                        return .passed;
                    },
                    else => {},
                }
                // An outside ::marker sits outside its list item's content
                // box, and moves nothing in it but the first line (`Marker`).
                if (kind == .marker and style.list_style_position == .outside) {
                    const marker = self.tree.markerBeside(parent, style);
                    self.tree.styles.release(self.allocator, style);
                    self.noBox(child);
                    if (marker != null) _ = try self.tree.setMarker(self.allocator, parent, marker);
                    return .passed;
                }
                const is_no_part = columns_alone and (Part.ofDisplay(&style.display) != .column or (kind == .element and self.isNoPart(child) catch |err| {
                    self.tree.styles.release(self.allocator, style);
                    return err;
                }));
                if (is_no_part) {
                    self.tree.styles.release(self.allocator, style);
                    self.noBox(child);
                    return .passed;
                }
                met.* = .{ .style = style, .kind = kind };
                return .box;
            },
            .document, .none, .first_letter, .details_content, .picker => {},
        }
        return .passed;
    }

    /// Whether `box`, a block, is one only for the formula that it is in (`kindOf`).
    fn wouldBeOnLine(box: *const Box) bool {
        if (box.out_of_flow != .no) return false;
        const display = &box.style.display;
        return if (display.box == .internal) box.replaced != .no or box.html_role.isButton() else display.outer == .inline_;
    }

    /// `child`'s box in the level that is generated again, to be linked under
    /// `parent` as it is; null when it has none there, or none that would be
    /// the same made here.
    fn takeOffered(self: *Builder, offered: *Offered, child: LayoutNode, parent: Index) Allocator.Error!?Index {
        const at = (try offered.find(self.reader.scratch, self.tree, child)) orelse return null;
        // One that floats is none in a flex container, and was none where that was.
        const kept = self.tree.get(offered.entries.items[at].box);
        const around = self.tree.get(parent);
        if (kept.style.float != .none and !kept.out_of_flow.isPositioned() and kept.out_of_flow.isFloat() == around.isItemContainer()) return null;
        // What would be on a line is a block in an element of a formula alone.
        const in_formula = around.style.display.inner == .math;
        if (kept.kind == .atomic_inline and in_formula or kept.kind == .block and !in_formula and wouldBeOnLine(kept)) return null;
        // So a foreignObject is one in a drawing alone, and a frame in a frameset.
        if ((kept.html_role == .foreign_object) != around.isDrawing()) return null;
        if ((kept.replaced == .frame) != (around.html_role == .frameset and kept.html_role != .frameset)) return null;
        // And in a group of columns there is nothing but these.
        if (around.part() == .column_group and kept.part() != .column) return null;
        // Nor is an option a row but in a list box: what came into one, or out of it, with
        // options in it is made again.
        if (parent != offered.level and self.tree.listBoxOf(parent) != self.tree.listBoxOf(offered.level)) return null;
        // Nor is every legend the rendered one of a fieldset.
        if (kept.html_role == .legend and (kept.out_of_flow == .legend) != self.isRendered(parent, kept.style)) return null;
        // Deeper in the tree than it was: an element around it that had
        // display: contents makes a box now.
        const wrappers = around.part().wrappersAround(kept.part());
        // Nor does what is in it run as it did, where the element around it has other lines.
        if (self.space != self.level_space) return null;
        if (self.depth + wrappers != self.level_depth + offered.entries.items[at].deeper and !self.standsHere(offered.entries.items[at].box)) return null;
        // A box around it came to hold the fixed ones in it, or holds them no
        // more: they have another containing block.
        if (offered.has_fixed) {
            const entry = &offered.entries.items[at];
            if (offered.held_now.of(self.tree, parent) != entry.held and self.tree.hasFixed(entry.box)) return null;
        }
        return offered.take(at);
    }

    /// Whether the boxes of `kept`, made at the level's own depth, are what
    /// they would be made here: no element of them is, or was, in the last place
    /// a box can be in, whose children have none (`max_depth`).
    fn standsHere(self: *const Builder, kept: Index) bool {
        const tree = self.tree;
        // How many boxes of nodes `at` is in. (Two more may be around it as a part of a table: `Part.wrappersAround`.)
        var inside: usize = @max(self.depth, self.level_depth) + 2;
        if (inside + tree.boxes.items.len < max_depth) return true;
        var at = kept;
        while (true) {
            const box = tree.get(at);
            if (box.node_kind == .element and inside + 1 >= max_depth) return false;
            if (box.first_child != none) {
                inside += @intFromBool(box.isCounted());
                at = box.first_child;
                continue;
            }
            while (at != kept and tree.get(at).next_sibling == none) {
                at = tree.get(at).parent;
                inside -= @intFromBool(tree.get(at).isCounted());
            }
            if (at == kept) return true;
            at = tree.get(at).next_sibling;
        }
    }

    /// `node`, read where it is now, makes no box there (display: none or
    /// contents, an outside ::marker, no style, an empty Text node): the
    /// node-to-box map keeps no entry for it. A box the map named for it is
    /// not its box. Either it stands in a level the node has left: a node
    /// moved, met in its new level, which another report of the batch
    /// generated again, before the report of its leaving frees its old box.
    /// Or it is the box being generated again, freed after its level. A node
    /// that makes a box here takes the entry (`element`, `childOf`'s Text
    /// branch), so no entry ever names a box where the node is not. That is
    /// what incremental.zig's readers of the map rely on: `stale` reads a box
    /// whose node has no entry, or another, as one standing where its node
    /// was; and a `.style` report asks LayoutSource.styleChanged about the
    /// node where it is now - the read here answered its style - so taking
    /// the box it left for its own skipped that box as unchanged, and Debug's
    /// check of the answer panicked (GitHub #671).
    fn noBox(self: *Builder, node: LayoutNode) void {
        _ = self.tree.by_node.remove(node.id);
    }

    /// Whether element `node` is replaced, a button or a line break: what a table's part is by its `display` is an inline box then (`kindOf`).
    pub fn isNoPart(self: *Builder, node: LayoutNode) Allocator.Error!bool {
        const local, const space = self.reader.name(node);
        if (space != .html) return std.mem.eql(u8, local, "svg");
        const named = std.meta.stringToEnum(Named, local) orelse return false;
        if (named == .button or named == .input or named == .br or named == .wbr) return true;
        return try self.replacedKind(node, named) != .no;
    }

    /// `node` is no `display: contents` element, whatever it was (`Tree.contents`).
    inline fn passesNoneOn(self: *Builder, node: LayoutNode) void {
        if (self.tree.contents.count() != 0) _ = self.tree.contents.swapRemove(node.id);
    }

    /// HTML 15.4 and 15.5: which elements are replaced, and as what.
    fn replacedKind(self: *Builder, node: LayoutNode, named: ?Named) Allocator.Error!Replaced {
        return switch (named orelse return .no) {
            // HTML 15.4.2, and an object is replaced as an img is (15.4.1), unless
            // what is in its place, its text or its nested content, lays out as an
            // ordinary element's.
            .img => if (self.reader.naturalSize(node).nested_content) .no else .image,
            .object => if (self.reader.naturalSize(node).nested_content) .no else .object,
            .video => .video,
            .canvas => .canvas,
            .iframe => .iframe,
            .embed => .embed,
            .audio => .audio,
            .textarea => .textarea,
            // (A list box is none: `elementAlone`.)
            .select => .select,
            .meter => .meter,
            .progress => .progress,
            .svg => .svg,
            .input => try self.replacedInput(node),
            else => .no,
        };
    }

    fn replacedInput(self: *Builder, node: LayoutNode) Allocator.Error!Replaced {
        const type_value = (try self.reader.attribute(node, "type")) orelse "text";
        if (date_fields.indexOf(type_value) != null) return .date_input;
        const Entry = struct { []const u8, Replaced };
        const types = [_]Entry{
            .{ "checkbox", .checkbox }, .{ "radio", .radio }, .{ "range", .range },
            .{ "color", .color },       .{ "file", .file },   .{ "image", .image_input },
            .{ "submit", .no },         .{ "reset", .no },    .{ "button", .no },
        };
        for (types) |entry| {
            if (!std.ascii.eqlIgnoreCase(type_value, entry[0])) continue;
            return if (entry[1] == .image_input and self.reader.naturalSize(node).nested_content) .no else entry[1];
        }
        return .text_input;
    }

    /// The natural size a replaced element's layout starts from.
    fn naturalOf(self: *Builder, node: LayoutNode, replaced: Replaced) Allocator.Error!platform.NaturalSize {
        return switch (replaced) {
            .image, .video, .image_input, .svg, .embed, .object => self.reader.naturalSize(node),
            .canvas => natural: {
                const own = self.reader.naturalSize(node);
                break :natural if (own.has_width) own else .{
                    .has_width = true,
                    .has_height = true,
                    .width = try self.integer(node, "width") orelse 300,
                    .height = try self.integer(node, "height") orelse 150,
                };
            },
            .text_input => .{ .width = try self.number(node, "size", 20) },
            // Which of them it is.
            .date_input => .{ .width = @floatFromInt(date_fields.indexOf((try self.reader.attribute(node, "type")) orelse "") orelse 0) },
            .textarea => .{ .width = try self.number(node, "cols", 20), .height = try self.number(node, "rows", 2) },
            // (How wide a drop-down box's labels are is measured when it is laid out,
            // `has_width`: Tree.naturalOf.)
            else => .{},
        };
    }

    /// `integer` for an attribute that takes no zero; `default` when absent or
    /// invalid.
    fn number(self: *Builder, node: LayoutNode, name: []const u8, default: f64) Allocator.Error!f64 {
        const parsed = (try self.integer(node, name)) orelse return default;
        return if (parsed == 0) default else parsed;
    }

    /// HTML's rules for parsing non-negative integers; null when the attribute is
    /// absent or invalid.
    fn integer(self: *Builder, node: LayoutNode, name: []const u8) Allocator.Error!?f64 {
        const raw = (try self.reader.attribute(node, name)) orelse return null;
        var value = std.mem.trimStart(u8, raw, " \t\n\r\x0c");
        // "(The "+" is ignored, but it is not conforming.)" And of the numbers with the other sign 0 alone is not less than 0.
        const is_minus = std.mem.startsWith(u8, value, "-");
        if (is_minus or std.mem.startsWith(u8, value, "+")) value = value[1..];
        var end: usize = 0;
        while (end < value.len and std.ascii.isDigit(value[end])) end += 1;
        if (end == 0) return null;
        const parsed = std.fmt.parseInt(u32, value[0..end], 10) catch return null;
        return if (is_minus and parsed != 0) null else @floatFromInt(parsed);
    }

    /// CSS 2 9.2.1.1's anonymous block boxes through the subtree of `index`.
    pub fn fixup(self: *Builder, index: Index) Allocator.Error!void {
        var it = self.tree.children(index);
        while (it.next()) |child| try self.fixup(child);
        try self.fixupLevel(index);
        if (self.tree.has_letters and self.tree.get(index).style.first_letter != .as_it_is) try first_letter.arrange(self, index);
    }

    /// `fixup`'s work at `index`'s own level: the anonymous blocks around the
    /// inline runs of a block container that holds blocks too, and around those of
    /// a flex container, whose items they are. An inline box that holds blocks has
    /// none (inline.zig). Before that the parts of a table have what they stand in.
    pub fn fixupLevel(self: *Builder, index: Index) Allocator.Error!void {
        const tree = self.tree;
        var box = tree.get(index);
        if (box.kind == .text or box.kind == .line_break or box.replaced != .no) return;
        if (tree.isFieldset(index)) tree.raiseLegend(index);
        if (box.part().isTabular()) return self.fixupTable(index);
        if (tree.has_rubies and box.node.id != 0) {
            const display = &box.style.display;
            if (!ruby.isOf(display) or ruby.isPartOfContent(display)) try ruby.wrap(self, index) else if (box.kind != .anonymous_block and display.box == .normal) try ruby.arrange(self, index);
            // (The new boxes may have moved all of them.)
            box = tree.get(index);
        }
        if (tree.has_run_ins and box.isFrame() and !box.isItemContainer()) try self.runIn(index);
        try self.fixupKinds(index);
    }

    /// What `fixupLevel` does where each child of `index` stands in the box that it is to be in.
    fn fixupKinds(self: *Builder, index: Index) Allocator.Error!void {
        const tree = self.tree;
        var shape = shapeOf(tree, index);
        if (shape.has_part) {
            try self.wrapParts(index);
            shape = shapeOf(tree, index);
        }
        if (tree.get(index).isFrame() and shape.has_inline and (shape.has_block or tree.get(index).isItemContainer())) try self.wrapInlineRuns(index);
        setLevelShape(tree, index);
    }

    /// `display: run-in` of the children of `index` (CSS 2.1 of 2009, 9.2.3; CSS Display 4 2.1 has the same in other words): "1. If the run-in box contains a block box, the run-in box becomes a block
    /// box. 2. If a sibling block box (that does not float and is not absolutely positioned) follows the run-in box, the run-in box becomes the first inline box of the block box. A run-in cannot run
    /// in to a block that already starts with a run-in or that itself is a run-in. 3. Otherwise, the run-in box becomes a block box."
    ///
    /// (Chrome 160, Firefox 162 and Safari 27.3 have none of it. `display: run-in` is no declaration there.)
    noinline fn runIn(self: *Builder, index: Index) Allocator.Error!void {
        const tree = self.tree;
        const kids = try self.takeChildren(index);
        const gone = try self.reader.scratch.alloc(bool, kids.len);
        @memset(gone, false);
        var i = kids.len;
        while (i != 0) {
            i -= 1;
            if (!isRunIn(tree.get(kids[i])) or !tree.get(kids[i]).inFlow() or tree.get(kids[i]).kind != .inline_box) continue;
            const into = if (holdsBlock(tree, kids[i])) none else for (kids[i + 1 ..], gone[i + 1 ..]) |next, is_gone| {
                if (is_gone or !tree.get(next).inFlow() or self.collapsibleWhiteSpace(next, false)) continue;
                break if (takesRunIn(tree, next)) next else none;
            } else none;
            if (into == none) {
                tree.get(kids[i]).kind = .block;
                // (What is in it was in an inline box until now.)
                try self.fixupLevel(kids[i]);
                continue;
            }
            gone[i] = true;
            // The lines of what else is in it begin with this.
            const first = tree.get(into).first_child;
            const lines = if (first != none and tree.get(first).kind == .anonymous_block) first else into;
            const own = try self.takeChildren(lines);
            tree.link(lines, kids[i]);
            for (own) |child| tree.link(lines, child);
            // (Not `fixupLevel`: the box that ran in stands in its block now, and does not look for one there.)
            if (lines == into) try self.fixupKinds(into);
        }
        for (kids, gone) |kid, is_gone| if (!is_gone) tree.link(index, kid);
    }

    fn isRunIn(box: *const Box) bool {
        return box.kind != .text and box.node.id != 0 and box.style.display.box == .normal and box.style.display.outer == .run_in and box.style.display.inner == .flow;
    }

    fn holdsBlock(tree: *const Tree, index: Index) bool {
        var it = tree.children(index);
        while (it.next()) |child| {
            const box = tree.get(child);
            // (A run-in in it is one: it becomes a block box in there.)
            if (box.inFlow() and (box.isBlockLevel() or box.kind == .inline_box and (isRunIn(box) or holdsBlock(tree, child)))) return true;
        }
        return false;
    }

    fn takesRunIn(tree: *const Tree, index: Index) bool {
        const box = tree.get(index);
        if (box.kind != .block or box.replaced != .no or box.node.id == 0 or isRunIn(box) or box.style.display.box != .normal or box.style.display.inner != .flow or box.html_role == .fieldset or box.html_role.isButton()) return false;
        var first = box.first_child;
        if (first != none and tree.get(first).kind == .anonymous_block) first = tree.get(first).first_child;
        return first == none or !isRunIn(tree.get(first));
    }

    const Shape = struct {
        has_block: bool = false,
        has_inline: bool = false,
        /// A part of a table that does not stand there as it is.
        has_part: bool = false,
    };

    /// What is in the flow of `index`, which is no table, row or group of rows.
    fn shapeOf(tree: *const Tree, index: Index) Shape {
        var shape: Shape = .{};
        const part = tree.get(index).part();
        var it = tree.children(index);
        while (it.next()) |child| {
            const c = tree.get(child);
            if (!c.inFlow()) continue;
            if (c.isBlockLevel()) shape.has_block = true else shape.has_inline = true;
            if (!part.holds(c.part())) shape.has_part = true;
        }
        return shape;
    }

    /// "For each box C in a sequence of consecutive proper table children, if C is misparented then generate an anonymous 'table' or
    /// 'inline-table' box T around C and all consecutive siblings of C that are proper table children. (If C's parent is an 'inline' box, then T must
    /// be an 'inline-table' box ...)" (CSS Tables 3 2.2.1), for the parts of a table in `index`, which is none of one, or a cell. What is between two of
    /// them and white space alone has no box.
    fn wrapParts(self: *Builder, index: Index) Allocator.Error!void {
        const tree = self.tree;
        const kids = try self.takeChildren(index);
        const on_line = !tree.get(index).isFrame();
        var i: usize = 0;
        while (i < kids.len) {
            if (!isPart(tree.get(kids[i]))) {
                tree.link(index, kids[i]);
                i += 1;
                continue;
            }
            const wrapper = try self.wrapperIn(index, .{ .outer = if (on_line) .inline_ else .block, .inner = .table });
            tree.link(wrapper, kids[i]);
            i += 1;
            while (true) {
                var next = i;
                while (next < kids.len and self.collapsibleWhiteSpace(kids[next], true)) next += 1;
                if (next == kids.len or !isPart(tree.get(kids[next]))) break;
                for (kids[i..next]) |space| tree.freeSubtree(self.allocator, space);
                tree.link(wrapper, kids[next]);
                i = next + 1;
            }
            try self.fixupTable(wrapper);
        }
    }

    fn isPart(box: *const Box) bool {
        return box.inFlow() and box.part().isInTable();
    }

    /// The rest of 2.2.1 for `index`, which is a table, a group of rows or a row: a cell of nobody around each run of what is no child for it, be it out
    /// of the flow ("represented as inline elements of zero width and height"); one of white space alone has no box. What is in the top layer is in no
    /// table, and has no part in either.
    fn fixupTable(self: *Builder, index: Index) Allocator.Error!void {
        const tree = self.tree;
        const part = tree.get(index).part();
        var stands = true;
        var wrapped = false;
        var it = tree.children(index);
        while (it.next()) |child| {
            const c = tree.get(child);
            // (It has its cells of nobody already where the level around it was made again and it was not.)
            if (c.isWrapper()) wrapped = true;
            if (!isElsewhere(c) and !(c.inFlow() and part.holds(c.part()))) stands = false;
        }
        if (!stands) {
            const kids = try self.takeChildren(index);
            var i: usize = 0;
            while (i < kids.len) {
                var end = i;
                var is_white = true;
                while (end < kids.len) : (end += 1) {
                    const c = tree.get(kids[end]);
                    if (c.inFlow() and part.holds(c.part())) break;
                    if (is_white) is_white = isElsewhere(c) or self.collapsibleWhiteSpace(kids[end], true);
                }
                if (end == i) {
                    tree.link(index, kids[i]);
                    i += 1;
                    continue;
                }
                if (is_white) {
                    for (kids[i..end]) |kid| if (isElsewhere(tree.get(kid))) tree.link(index, kid) else tree.freeSubtree(self.allocator, kid);
                } else {
                    const wrapper = try self.wrapperIn(index, .{ .box = .internal, .internal = .table_cell });
                    for (kids[i..end]) |kid| tree.link(wrapper, kid);
                    try self.fixupLevel(wrapper);
                    wrapped = true;
                }
                i = end;
            }
        }
        const box = tree.get(index);
        box.flags.level_block = box.first_child != none;
        // (What comes or goes beside one of them may be of it, or part it: incremental.zig.)
        box.flags.level_inline = wrapped;
    }

    /// Whether nothing around `box` in the tree is around it on the page (CSS Position 4 3.1).
    fn isElsewhere(box: *const Box) bool {
        return box.style.top_layer and !box.inFlow();
    }

    /// The children of `index`, in the pass's scratch, none of which is linked any more.
    pub fn takeChildren(self: *Builder, index: Index) Allocator.Error![]const Index {
        const tree = self.tree;
        var kids: std.ArrayList(Index) = .empty;
        var it = tree.children(index);
        while (it.next()) |child| try kids.append(self.reader.scratch, child);
        tree.get(index).first_child = none;
        tree.get(index).last_child = none;
        return kids.items;
    }

    /// A box of nobody, a table's or a part's, as the last child of `index`.
    fn wrapperIn(self: *Builder, index: Index, display: platform.LayoutDisplay) Allocator.Error!Index {
        var value = anonymousStyle(self.tree.nodeStyle(index));
        value.display = display;
        const style = try self.tree.styles.intern(self.allocator, &value);
        const wrapper = try self.append(index, .{ .node = .none, .node_kind = .none, .kind = if (display.box == .normal and display.outer == .inline_) .atomic_inline else .block, .style = style });
        if (display.inner == .table and style.border_collapse) try self.tree.collapsing.put(self.allocator, wrapper, true);
        return wrapper;
    }

    /// `index`'s level flags (`Flags.level_block`, `level_inline`) from its
    /// children as they are: after its inline runs were wrapped, so a run of
    /// white space that was dropped counts for nothing.
    fn setLevelShape(tree: *Tree, index: Index) void {
        var block_level = false;
        var inline_level = false;
        var it = tree.children(index);
        while (it.next()) |child| {
            const c = tree.get(child);
            if (!c.inFlow()) continue;
            // (The parts of a table in one of nobody's: what comes or goes beside them may be of it, or part it.)
            if (c.isWrapper()) {
                block_level = true;
                inline_level = true;
            } else if (c.isBlockLevel()) {
                block_level = true;
            } else {
                inline_level = true;
            }
        }
        const box = tree.get(index);
        box.flags.level_block = block_level;
        box.flags.level_inline = inline_level;
    }

    /// Wrap each run of inline-level children of `index` (and the
    /// out-of-flow boxes inside the run) in an anonymous block box; a run of
    /// only collapsible white space is dropped. In a flex container a run ends at
    /// an out-of-flow box too (as in Chrome and Firefox), and one of white space
    /// alone has no box whatever `white-space` says (CSS Flexbox 1 4).
    fn wrapInlineRuns(self: *Builder, index: Index) Allocator.Error!void {
        const tree = self.tree;
        const items = tree.get(index).isItemContainer();
        // No *Box is held across append: a new wrapper may move the boxes.
        const parent_style = tree.nodeStyle(index);
        const kids = try self.takeChildren(index);
        var i: usize = 0;
        while (i < kids.len) {
            const child = kids[i];
            if (endsRun(tree.get(child), items)) {
                tree.link(index, child);
                i += 1;
                continue;
            }
            // A run: up to the next in-flow block-level child.
            var end = i;
            var visible = false;
            while (end < kids.len) : (end += 1) {
                const c = tree.get(kids[end]);
                if (endsRun(c, items)) break;
                if (c.inFlow() and !self.collapsibleWhiteSpace(kids[end], items)) visible = true;
            }
            if (!visible) {
                // Out-of-flow boxes of a dropped run stay the parent's; its
                // white space has no box.
                for (kids[i..end]) |c| {
                    if (!tree.get(c).inFlow()) {
                        tree.link(index, c);
                    } else {
                        tree.freeSubtree(self.allocator, c);
                    }
                }
                i = end;
                continue;
            }
            const value = anonymousStyle(parent_style);
            const style = try tree.styles.intern(self.allocator, &value);
            const wrapper = try self.append(index, .{ .node = .none, .node_kind = .none, .kind = .anonymous_block, .style = style });
            for (kids[i..end]) |c| tree.link(wrapper, c);
            i = end;
        }
    }

    /// Whether child `box` stands beside a run of inline-level boxes, and in none.
    fn endsRun(box: *const Box, items: bool) bool {
        // (The rendered legend is on the border, beside the contents: `raiseLegend`.)
        if (box.out_of_flow == .legend) return true;
        return if (box.inFlow()) box.isBlockLevel() else items;
    }

    /// A text box of nothing but white space that collapses away (CSS Text 3
    /// 4.1.1: spaces, tabs and segment breaks under `white-space-collapse:
    /// collapse`), or of any white space (`preserved`).
    pub fn collapsibleWhiteSpace(self: *Builder, index: Index, preserved: bool) bool {
        const box = self.tree.get(index);
        if (box.kind != .text) return false;
        if (box.style.white_space_collapse != .collapse and !preserved) return false;
        for (textOf(self.tree, self.reader, index)) |c| switch (c) {
            ' ', '\t', '\n', '\r', 0x0c => {},
            else => return false,
        };
        return true;
    }
};

/// A text box's text: its Text node's data, or its pseudo-element's
/// generated text or its button's label (the node of the box around it, or around
/// the anonymous one that a flex container has its text in), what of that is
/// between the pictures around it. Borrowed until the next read.
pub fn textOf(tree: *const Tree, reader: source_mod.Reader, index: Index) []const u8 {
    if (tree.given_text) |text| return text.own;
    const around = boxWithText(tree, index) orelse return "";
    var text = reader.text(tree.get(around).node);
    if (tree.get(around).style.picture_count != 0) {
        const first, const last = betweenPictures(tree, around, index);
        // (A text that is another one since is made again with its boxes: incremental.zig `recheckGeneratedText`.)
        text = text[@min(first, text.len)..@min(last, text.len)];
    }
    if (tree.text_cuts.count() == 0) return text;
    const cut = tree.text_cuts.getPtr(index) orelse return text;
    return text[@min(cut.from, text.len)..@min(cut.to, text.len)];
}

/// ... and what is shown for it (LayoutStyle.text_transform), borrowed as that is.
pub fn shownOf(tree: *const Tree, reader: source_mod.Reader, index: Index) text_metrics.Text {
    return shownIn(tree, reader, index, tree.get(index).style);
}

/// The same in `style`, that of the box on a first line: the source is asked of that then.
pub fn shownIn(tree: *const Tree, reader: source_mod.Reader, index: Index, style: *const LayoutStyle) text_metrics.Text {
    if (tree.given_text) |text| return text;
    if (style.text_transform == .none) return .same(textOf(tree, reader, index));
    const around = boxWithText(tree, index) orelse return .{};
    var text = reader.shownText(tree.get(around).node, if (tree.letterAround(index)) |letter| tree.get(letter).node else .none);
    if (tree.get(around).style.picture_count != 0) {
        const first, const last = betweenPictures(tree, around, index);
        text = text.part(first, last);
    }
    if (tree.text_cuts.count() == 0) return text;
    const cut = tree.text_cuts.getPtr(index) orelse return text;
    return text.part(cut.from, cut.to);
}

/// The same for the lines that are made of it now. Where the text is written nowhere in the document and is another one than the box was made of, the layout hears of
/// it later in the pass, and it may be the old one again by then: so the box is of neither (`Box.textHash`), and is laid out once more when it is asked about. (A size
/// container in another one is as wide as that at first, and then as wide as a rule says that asks for the other's size: what is in it is written for the one width
/// and for the other in one pass.)
pub fn shownForLines(tree: *const Tree, reader: source_mod.Reader, index: Index) text_metrics.Text {
    const box = tree.get(index);
    if (tree.given_text != null or box.node.id != 0 or box.node_kind != .text) return shownOf(tree, reader, index);
    const around = boxWithText(tree, index) orelse return .{};
    // (Beside pictures it has a part of what is written, and so it has behind a first letter.)
    const in_parts = tree.get(around).style.picture_count != 0 or tree.text_cuts.count() != 0 and tree.text_cuts.contains(index);
    if (in_parts and !box.saysText(reader.text(tree.get(around).node))) box.cache.width = std.math.nan(f64);
    const text = shownOf(tree, reader, index);
    if (!in_parts and !box.saysText(text.own)) box.cache.width = std.math.nan(f64);
    return text;
}

/// Whether the text of box `index` is in Chinese or Japanese (LayoutSource.isIdeographic).
pub fn isIdeographic(tree: *const Tree, reader: source_mod.Reader, index: Index) bool {
    return reader.isIdeographic(tree.get(boxWithText(tree, index) orelse return false).node);
}

/// The language of its ideographs (LayoutSource.hanOf).
pub fn hanOf(tree: *const Tree, reader: source_mod.Reader, index: Index) platform.LayoutHan {
    return reader.hanOf(tree.get(boxWithText(tree, index) orelse return .unsaid).node);
}

/// The box whose node has the text that box `index` has: itself, or the nearest one around it that has a node.
fn boxWithText(tree: *const Tree, index: Index) ?Index {
    var at = index;
    while (at != none) : (at = tree.get(at).parent) {
        if (tree.get(at).node.id != 0 and tree.get(at).node_kind != .first_letter) return at;
    }
    return null;
}

/// Where the text of box `index` begins and ends in what is written in box `around`, which has pictures among it.
pub noinline fn betweenPictures(tree: *const Tree, around: Index, index: Index) struct { usize, usize } {
    const pictures = style_mod.picturesOf(tree.get(around).style);
    var before: usize = 0;
    var at = tree.get(around).first_child;
    while (at != index and at != none) : (at = tree.following(at, around)) before += @intFromBool(tree.get(at).replaced != .no);
    return .{ if (before == 0) 0 else pictures[before - 1].at, if (before == pictures.len) std.math.maxInt(usize) else pictures[before].at };
}

/// An anonymous box's style: it inherits the inherited properties of its
/// parent and takes the initial value of the rest (CSS 2 9.2.1.1).
pub fn anonymousStyle(parent: *const LayoutStyle) LayoutStyle {
    var style: LayoutStyle = .{};
    style.display = .{ .outer = .block };
    style.visibility = parent.visibility;
    style.pointer_events_none = parent.pointer_events_none;
    style.font_size = parent.font_size;
    style.line_height = parent.line_height;
    style.font_generic = parent.font_generic;
    style.font_family = parent.font_family;
    style.font_family_len = parent.font_family_len;
    style.fonts = parent.fonts;
    style.font_italic = parent.font_italic;
    style.font_weight = parent.font_weight;
    style.font_size_adjust = parent.font_size_adjust;
    style.font_size_adjust_by = parent.font_size_adjust_by;
    style.letter_spacing = parent.letter_spacing;
    style.word_spacing = parent.word_spacing;
    style.text_indent = parent.text_indent;
    style.indent_hangs = parent.indent_hangs;
    style.indents_each = parent.indents_each;
    if (parent.text_indent.step_count != 0) {
        style.steps = parent.steps;
        style.step_count = parent.step_count;
    }
    style.text_align = parent.text_align;
    style.text_align_last = parent.text_align_last;
    style.aligns_blocks = parent.aligns_blocks;
    style.text_transform = parent.text_transform;
    style.capitals = parent.capitals;
    style.emojis = parent.emojis;
    style.without_kerning = parent.without_kerning;
    style.white_space_collapse = parent.white_space_collapse;
    style.text_wrap_mode = parent.text_wrap_mode;
    style.text_wrap_style = parent.text_wrap_style;
    style.word_break = parent.word_break;
    style.ruby_under = parent.ruby_under;
    style.ruby_align = parent.ruby_align;
    style.ruby_over_spaces = parent.ruby_over_spaces;
    style.text_justify = parent.text_justify;
    style.line_break = parent.line_break;
    style.line_break_ideographic = parent.line_break_ideographic;
    style.hyphens = parent.hyphens;
    style.autospace = parent.autospace;
    style.spacing_trim = parent.spacing_trim;
    style.han = parent.han;
    style.hyphen_text = parent.hyphen_text;
    style.hyphen_len = parent.hyphen_len;
    style.tab_size = parent.tab_size;
    style.tab_in_px = parent.tab_in_px;
    style.overflow_wrap = parent.overflow_wrap;
    style.direction = parent.direction;
    style.letters = parent.letters;
    style.dominant_baseline = parent.dominant_baseline;
    // What of it is said of the lines of a block, and not of an inline box: these hold some of them.
    switch (parent.unicode_bidi) {
        .bidi_override, .isolate_override, .plaintext => style.unicode_bidi = parent.unicode_bidi,
        .normal, .embed, .isolate => {},
    }
    style.writing_mode = parent.writing_mode;
    style.list_style_position = parent.list_style_position;
    style.border_collapse = parent.border_collapse;
    style.border_spacing = parent.border_spacing;
    style.caption_bottom = parent.caption_bottom;
    style.orphans = parent.orphans;
    style.widows = parent.widows;
    style.space = parent.space;
    style.text_box_over = parent.text_box_over;
    style.text_box_under = parent.text_box_under;
    return style;
}
