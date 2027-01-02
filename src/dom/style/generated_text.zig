//! What stands in a box that CSS generates, where the `content` of the box does not say it: the values of counters (CSS Lists 3 4), the marks of
//! a quotation (CSS Content 3 4) and the number of a list item in its marker (CSS Lists 3 3.4). GitHub #1187.
//!
//! A counter's value, and how deep a quotation is in others, is what every box before it in the document makes of it. So one walk over the
//! elements that have boxes, in the order of the flat tree, counts them all and writes each text; it is made when the layout of a document asks
//! for the first of them, and a document that has none never makes one. From there on the texts are kept. A change of what a count reads - an
//! element that comes or goes, a style that counts or that shows a counter - makes it `outdated`, and the next layout counts again: it is told
//! of the texts that are others now, and of no other box.
//!
//! What the browsers do: Blink walks its layout tree in the same way once a counter's use or a directive for one changed (StyleEngine::
//! UpdateCounters, CountersAttachmentContext) and keeps the depth of quotations by scopes (StyleContainmentScopeTree); Gecko keeps a list of
//! uses and changes for each counter in the order of the tree (nsCounterManager) and one of the quotation marks (nsQuoteList), and goes over
//! the list from its beginning; WebKit has a tree of nodes for each counter (CounterNode, RenderCounter). A walk needs nothing kept beside the
//! elements while they change, and what it reads of each is in a style that is there.

const std = @import("std");
const builtin = @import("builtin");
const css = @import("css");
const dropping = @import("dropping");
const runtime = @import("runtime");
const bridge = @import("../instance_bridge.zig");
const details_contents = @import("../details_contents.zig");
const element_style = @import("element_style.zig");
const engine_mod = @import("engine.zig");
const hooks = @import("hooks.zig");
const invariant = @import("invariant");
const layout_source = @import("../layout_source.zig");
const NodeBase = @import("../node_base.zig").NodeBase;
const selector_matching = @import("../selector_matching.zig");
const slot_helpers = @import("../slot_helpers.zig");

const Allocator = std.mem.Allocator;
const ComputedStyle = css.computed_style.ComputedStyle;
const Error = engine_mod.Error;
const Instance = runtime.Instance;
const Longhand = css.properties.Longhand;
const Reader = engine_mod.TreeStyleReader;
const Styles = css.counter_representation.Styles;
const Value = css.counter_representation.Value;

const none = std.math.maxInt(u32);

/// What a count reads of a style. (The marks of `quotes: auto` are its element's language as well.)
const read_longhands = [_]Longhand{
    .display,             .counter_reset, .counter_increment,  .counter_set, .content,        .quotes,
    .list_style_type,     .contain,       .content_visibility, .appearance,  .container_type, .list_style_image,
    .list_style_position, .direction,     .writing_mode,
};

/// Whether a count may find something else where the style of an element, or of one of its pseudo-elements, is `new` and was `old`.
pub fn readsDiffer(old: *const ComputedStyle, new: *const ComputedStyle) bool {
    if (old == new) return false;
    inline for (read_longhands) |l| if (!old.get(l).eql(new.get(l))) return true;
    return false;
}

/// Whether an element or a pseudo-element of the style `style` counts, or shows what is counted.
pub fn takesPart(style: *const ComputedStyle) bool {
    if (style.display().list_item or style.get(.counter_reset) == .counters or style.get(.counter_increment) == .counters or style.get(.counter_set) == .counters) return true;
    return isCounted(style.get(.content));
}

/// Whether a computed `content` has a counter or a quotation mark in it.
pub fn isCounted(content: css.style_values.Value) bool {
    if (content != .content) return false;
    for (shownItems(content.content)) |item| if (item.kind == .counter or item.kind == .quote) return true;
    return false;
}

fn shownItems(content: *const css.style_values.Content) @FieldType(css.style_values.Content, "items") {
    return if (content.alternate) |alternate| content.items[0..alternate] else content.items;
}

/// Whether `content` has a picture in it.
pub fn hasPicture(content: *const css.style_values.Content) bool {
    for (shownItems(content)) |item| if (item.kind == .image) return true;
    return false;
}

/// Whether the marker of a list item of the style `style` may be a picture, or that of a marker which has it from there. It is one once that has come
/// (generated_pictures.zig), and what `Marker` says until then, or for good: "If the <image> represents a valid image [...]. Otherwise, the element has no marker image"
/// (CSS Lists 3 3.3).
pub fn hasMarkerImage(style: *const ComputedStyle) bool {
    return !isKeyword(style.get(.list_style_image), .none);
}

/// What the marker of a list item has in it, where its own `content` is `normal` and no picture is there for it (CSS Lists 3 3.2).
pub const Marker = union(enum) {
    nothing,
    /// A symbol, which is drawn and not written: a disc, a circle or a square.
    bullet,
    /// The triangle of a summary.
    disclosure,
    /// A string, in its CSS form.
    string: []const u8,
    /// The item's number in a counter style, which a declaration in the tree `scope` names.
    number: struct { style: []const u8, scope: u64 },

    pub fn of(style: *const ComputedStyle) Marker {
        return switch (style.get(.list_style_type)) {
            .keyword => |word| if (word == .none) .nothing else .bullet,
            .scoped_name => |named| .{ .number = .{ .style = named.name.bytes, .scope = named.scope.serial } },
            .text => |text| named: {
                const name = text.bytes;
                if (name.len != 0 and name[0] == '"') break :named .{ .string = name };
                for ([_][]const u8{ "circle", "square" }) |bullet| if (std.mem.eql(u8, name, bullet)) break :named .bullet;
                for ([_][]const u8{ "disclosure-open", "disclosure-closed" }) |triangle| if (std.mem.eql(u8, name, triangle)) break :named .disclosure;
                break :named .{ .number = .{ .style = name, .scope = 0 } };
            },
            else => .nothing,
        };
    }
};

/// Where the lines of `style` run.
fn pointerOf(style: *const ComputedStyle) css.counter_representation.Styles.Pointer {
    const is_rtl = style.keyword(.direction) == .rtl;
    if (style.keyword(.writing_mode) == .horizontal_tb) return if (is_rtl) .left else .right;
    return if (is_rtl != (style.keyword(.writing_mode) == .sideways_lr)) .up else .down;
}

fn isKeyword(value: css.style_values.Value, word: css.style_values.Keyword) bool {
    return value == .keyword and value.keyword == word;
}

/// Whether the marker of a list item is in its line (CSS Lists 3 3.5): of an inline one it always is. One that is a block on a line (`inline flow-root list-item`) has it beside itself (Chrome 160
/// and Firefox 162: WPT css/css-lists/inline-block-list.html).
pub fn isInside(style: *const ComputedStyle) bool {
    const display = style.display();
    return style.keyword(.list_style_position) == .inside or (display.outer == .inline_ and display.inner == .flow);
}

/// The texts of one document, kept by its style engine from the first count on.
pub const GeneratedText = struct {
    allocator: Allocator,
    /// By the number that the renderer has for the pseudo-element (layout_source.idOf).
    texts: Texts = .empty,
    characters: std.ArrayList(u8) = .empty,
    /// A count for who reads the texts and not where they stand (`read`): the number of every list item has its text, also of one whose marker is
    /// beside it, and `ends` has where each item of a `content` ends. In any other count it has that of one with a picture in it alone.
    parts: bool = false,
    ends: std.ArrayList(u32) = .empty,
    /// Something that a count reads has changed.
    outdated: bool = true,
    /// The last count did not find every style: some wait for the size of a container.
    lacking: bool = false,
    /// It goes into what is not shown as well: the contents of a closed details, of `content-visibility: hidden` and of a replaced element, in
    /// which the layout asked for a text.
    everywhere: bool = false,
    /// The marks of a language are in a text.
    by_language: bool = false,
    /// The elements in which nothing counts are marked (ElementStyle.Walk.uncounted), and the next count passes them by. The document's own
    /// texts alone keep the marks: whoever counts for itself reads everything, and leaves none.
    marks: Marks = .none,
    /// The texts that the layout has as they were, and is still to be told of.
    waiting: std.ArrayList(u64) = .empty,
    /// The elements that a count for a layout went by and whose style, or a pseudo-element's, it made again (`wentBy`). The layout asked about none of
    /// them, and an update finds them made. So they are told when the layout has nothing else to read (`report`): until then it may be reading what is in
    /// a size container, and takes what it hears of a style for one that it reads there.
    gone_by: std.ArrayList(GoneBy) = .empty,
    /// Whoever keeps `gone_by` for this one, which is gone when the layout asks: Debug builds count twice (`check`).
    teller: ?*GeneratedText = null,
    inputs: Inputs = .{},
    words: Words,
    styles: Styles,
    /// Debug builds, and tests: the counts, and the elements that they came to.
    counts: usize = 0,
    visits: usize = 0,

    const Texts = std.AutoHashMapUnmanaged(u64, Text);

    const Marks = enum { none, made, trusted };

    const Text = struct {
        now: Range,
        /// What the layout has, where that is another one.
        had: Range = .{},
        is: enum(u8) {
            /// No layout has asked for it.
            unread,
            read,
            /// `had` was read, and the layout has not been told.
            waits,
        } = .unread,
        /// Its first item's place in `ends`, and how many it has there; and those of what the layout has.
        ends: u32 = 0,
        items: u32 = 0,
        had_ends: u32 = 0,
        had_items: u32 = 0,

        fn endsOf(self: Text, all: []const u32, of: enum { now, had }) []const u32 {
            return if (of == .now) all[self.ends..][0..self.items] else all[self.had_ends..][0..self.had_items];
        }
    };

    const Range = struct { start: u32 = 0, end: u32 = 0 };

    const GoneBy = struct {
        number: u64,
        /// What inherits from it may be another one too.
        below: bool,
    };

    /// What moves without a word to the layout about an element.
    const Inputs = struct { rules: u64 = 0, slots: u64 = 0, everywhere: bool = false };

    pub fn create(allocator: Allocator) Allocator.Error!*GeneratedText {
        const self = try allocator.create(GeneratedText);
        self.* = .{ .allocator = allocator, .words = .init(allocator), .styles = .init(allocator, null) };
        return self;
    }

    pub fn destroy(self: *GeneratedText) void {
        const allocator = self.allocator;
        self.texts.deinit(allocator);
        self.characters.deinit(allocator);
        self.ends.deinit(allocator);
        self.waiting.deinit(allocator);
        self.gone_by.deinit(allocator);
        self.words.deinit();
        self.styles.deinit();
        allocator.destroy(self);
    }

    fn bytes(self: *const GeneratedText, range: Range) []const u8 {
        return self.characters.items[range.start..range.end];
    }

    /// The text of the pseudo-element whose number is `number` (layout_source.idOf); nothing for one that has none.
    pub fn textOf(self: *const GeneratedText, number: u64) []const u8 {
        return self.bytes((self.texts.get(number) orelse return "").now);
    }

    /// What the item `item` of its `content` says of it, in a count with `parts`.
    pub fn partOf(self: *const GeneratedText, number: u64, item: usize) []const u8 {
        const text = self.texts.get(number) orelse return "";
        const ends = self.ends.items[text.ends..];
        return self.bytes(.{ .start = if (item == 0) text.now.start else ends[item - 1], .end = ends[item] });
    }

    /// Count again: the layout is told of what is another text now at the next `report`.
    fn count(self: *GeneratedText, engine: *engine_mod.StyleEngine, document: *Instance, reader: *Reader) Error!void {
        const inputs: Inputs = .{ .rules = engine.rulesEpoch(), .slots = engine.slotVersion(), .everywhere = self.everywhere };
        if (self.counts == 0 or inputs.rules != self.inputs.rules) {
            self.styles.deinit();
            self.styles = .init(self.allocator, .{ .context = engine, .find = engine_mod.counterStyleOf });
        }
        // Rules of other names, or a slot with other nodes, are no change of an element that says so.
        if (self.marks == .trusted and !std.meta.eql(inputs, self.inputs)) self.marks = .made;
        self.words.trim();
        self.counts += 1;
        var scratch: std.heap.ArenaAllocator = .init(self.allocator);
        defer scratch.deinit();
        var walk: Walk = .{ .kept = self, .reader = reader, .scratch = scratch.allocator() };
        const counts = reader.counts;
        defer reader.counts = counts;
        reader.counts = self.teller orelse self;
        errdefer walk.texts.deinit(self.allocator);
        errdefer walk.characters.deinit(self.allocator);
        errdefer walk.ends.deinit(self.allocator);
        // (Half a count leaves half of the marks.)
        walk.marks = self.marks;
        if (self.marks == .trusted) self.marks = .made;
        try walk.run(document);
        if (self.marks != .none) self.marks = .trusted;
        if (walk.starts.items.len != 0) {
            // A reversed counter without a first value has one that what is counted in it says (CSS Lists 3 4.4.2): known now.
            walk.known = true;
            walk.marks = self.marks;
            try walk.run(document);
        }
        try self.compare(&walk);
        self.texts.deinit(self.allocator);
        self.characters.deinit(self.allocator);
        self.ends.deinit(self.allocator);
        self.texts = walk.texts;
        self.characters = walk.characters;
        self.ends = walk.ends;
        self.lacking = walk.lacking;
        self.by_language = walk.by_language;
        self.outdated = false;
        // (The walk may have had the sheets compiled, or a slot's nodes found.)
        self.inputs = .{ .rules = engine.rulesEpoch(), .slots = engine.slotVersion(), .everywhere = self.everywhere };
    }

    /// What counts in the element `node` or below it may be something else: the next count goes there.
    pub fn unsettle(self: *GeneratedText, node: *NodeBase) void {
        self.outdated = true;
        var at: ?*NodeBase = node;
        while (at) |each| : (at = engine_mod.whatItIsIn(each)) {
            const state = (if (each.node_type == NodeBase.ELEMENT_NODE) element_style.existingOfNode(each) else null) orelse continue;
            // One that is not passed by is in none that is.
            if (!state.walk.uncounted and each != node) return;
            state.walk.uncounted = false;
        }
    }

    /// What the layout has of the texts that `walk` made goes over to them.
    fn compare(self: *GeneratedText, walk: *Walk) Error!void {
        self.waiting.clearRetainingCapacity();
        if (self.texts.count() == 0) return;
        var made = walk.texts.iterator();
        while (made.next()) |entry| {
            const old = self.texts.get(entry.key_ptr.*) orelse continue;
            if (old.is == .unread) continue;
            const place = if (old.is == .waits) old.had else old.now;
            const had = self.bytes(place);
            const had_ends = old.endsOf(self.ends.items, if (old.is == .waits) .had else .now);
            const text = entry.value_ptr;
            if (std.mem.eql(u8, had, walk.characters.items[text.now.start..text.now.end]) and sameEnds(had_ends, place.start, text.endsOf(walk.ends.items, .now), text.now.start)) {
                text.is = .read;
                continue;
            }
            const start = walk.characters.items.len;
            try walk.characters.appendSlice(self.allocator, had);
            text.had = .{ .start = @intCast(start), .end = @intCast(walk.characters.items.len) };
            text.had_ends = @intCast(walk.ends.items.len);
            text.had_items = @intCast(had_ends.len);
            for (had_ends) |end| try walk.ends.append(self.allocator, end - place.start + text.had.start);
            text.is = .waits;
            try self.waiting.append(self.allocator, entry.key_ptr.*);
        }
    }

    /// Whether the items of two texts, which begin at `a_start` and `b_start`, end at the same places in them: the pictures among one stand where they stood.
    fn sameEnds(a: []const u32, a_start: u32, b: []const u32, b_start: u32) bool {
        if (a.len != b.len) return false;
        for (a, b) |x, y| if (x - a_start != y - b_start) return false;
        return true;
    }

    fn isStale(self: *const GeneratedText, engine: *const engine_mod.StyleEngine) bool {
        return self.outdated or self.lacking or self.inputs.rules != engine.rulesEpoch() or self.inputs.slots != engine.slotVersion();
    }

    /// A count that a layout's pass asked for has made the style of `element` again, whose box has another one: see `gone_by`.
    pub fn wentBy(self: *GeneratedText, element: *Instance, below: bool) Error!void {
        try self.gone_by.append(self.allocator, .{ .number = layout_source.idOf(element, .none).id, .below = below });
    }

    /// Tell the layout of the texts that are others now, and of the elements that were gone by. Whether there are any.
    fn report(self: *GeneratedText, document: *Instance) bool {
        const document_node = bridge.getNodeBase(document) orelse return false;
        var told = false;
        while (self.gone_by.pop()) |gone| {
            const element = (layout_source.resolve(document, .{ .id = gone.number }) orelse continue).node;
            const node = bridge.getNodeBase(element) orelse continue;
            const state = element_style.existingOfNode(node) orelse continue;
            const cached = if (state.cached) |*cached| cached else continue;
            // (It may have asked since.)
            if (layout_source.mayDiffer(state, cached.style)) {
                layout_source.changedIn(document_node, element, .style);
                told = true;
            }
            if (gone.below) {
                layout_source.inheritedChanged(element, node, cached.generated);
                told = true;
            }
        }
        if (self.waiting.items.len == 0) return told;
        while (self.waiting.pop()) |number| {
            if (self.texts.getPtr(number)) |text| text.is = .unread;
            const resolved = layout_source.resolve(document, .{ .id = number }) orelse continue;
            if (element_style.existingOf(resolved.node)) |state| state.layout.markPseudo(layout_source.pseudoName(resolved.pseudo));
            layout_source.changedIn(document_node, resolved.node, .style);
        }
        return true;
    }
};

/// The texts of `document` as they are now, with `parts`, for who reads them and not where they stand: a count of its own, which keeps nothing at
/// the elements and tells nobody. The caller's to `destroy`. Null for a document without a style engine.
pub fn read(allocator: Allocator, document: *Instance) Error!?*GeneratedText {
    const engine = hooks.engineOf(document) orelse return null;
    const self = try GeneratedText.create(allocator);
    errdefer self.destroy();
    self.parts = true;
    self.everywhere = true;
    var reader: Reader = .init(allocator);
    defer reader.deinit();
    const scope = reader.open(document);
    defer scope.close();
    try self.count(engine, document, scope.reader() orelse return error.OutOfMemory);
    return self;
}

// ---------------------------------------------------------------------------
// What the layout's source asks (dom.layout_source)
// ---------------------------------------------------------------------------

/// The text of the pseudo-element whose number is `number`, one that is counted, for the layout of `document`: valid until the next count.
/// Null for one that no count finds. In a pass, what the pass has read already stands until the layout is told of it.
pub fn textFor(document: *Instance, number: u64, reader: *Reader) Error!?[]const u8 {
    const engine = hooks.engineOf(document) orelse return null;
    const rare = try engine.ensureRare();
    const kept = rare.generated_text orelse made: {
        const made = try GeneratedText.create(engine.allocator);
        made.marks = .made;
        rare.generated_text = made;
        break :made made;
    };
    if (kept.texts.getPtr(number) == null) {
        if (kept.isStale(engine)) try kept.count(engine, document, reader);
        if (kept.texts.getPtr(number) == null and !kept.everywhere) {
            kept.everywhere = true;
            try kept.count(engine, document, reader);
        }
    }
    const text = kept.texts.getPtr(number) orelse return null;
    if (text.is == .waits) return kept.bytes(text.had);
    text.is = .read;
    return kept.bytes(text.now);
}

/// The text of the ::marker whose number is `number`, that of a list item which stands outside of it, where a point is asked for beside the item or how large the marker is: no layout has a use for it. All of
/// the document's are counted where the first one is asked for, and stand until something that a count reads is another. Valid until the next count.
pub fn markerText(document: *Instance, number: u64) Error![]const u8 {
    const engine = hooks.engineOf(document) orelse return "";
    const rare = try engine.ensureRare();
    const kept = rare.marker_text orelse made: {
        const made = try GeneratedText.create(engine.allocator);
        made.parts = true;
        made.everywhere = true;
        rare.marker_text = made;
        break :made made;
    };
    if (kept.isStale(engine)) {
        var reader: Reader = .init(engine.allocator);
        defer reader.deinit();
        const scope = reader.open(document);
        defer scope.close();
        try kept.count(engine, document, scope.reader() orelse return error.OutOfMemory);
        // (The layout is current when these are asked for, and hears of a style by itself.)
        dropping.all(&kept.gone_by);
    }
    return kept.textOf(number);
}

/// How much of what `textFor` answered for the pseudo-element whose number is `number` is before the item `item` of its `content`, a picture.
pub fn placeOf(document: *Instance, number: u64, item: usize) usize {
    const engine = hooks.engineOf(document) orelse return 0;
    const kept = (engine.rare orelse return 0).generated_text orelse return 0;
    const text = kept.texts.get(number) orelse return 0;
    const waits = text.is == .waits;
    const ends = text.endsOf(kept.ends.items, if (waits) .had else .now);
    return if (item < ends.len) ends[item] - (if (waits) text.had else text.now).start else 0;
}

/// Whether texts of `document` are kept, which a pass of its layout has to settle.
pub fn isKept(document: *Instance) bool {
    const engine = hooks.engineOf(document) orelse return false;
    const rare = engine.rare orelse return false;
    return rare.generated_text != null;
}

/// The texts of `document` are counted again if they have to be, and its open layout is told of those that are others now. Whether there are any.
/// `ends`: the layout has nothing else to read.
pub fn settle(document: *Instance, reader: *Reader, ends: bool) Error!bool {
    const engine = hooks.engineOf(document) orelse return false;
    const rare = engine.rare orelse return false;
    const kept = rare.generated_text orelse return false;
    // With none kept there is nothing to tell of: the next one that is asked for is counted then (`textFor`).
    if (kept.texts.count() == 0) return kept.report(document);
    if (kept.isStale(engine)) try kept.count(engine, document, reader);
    if (builtin.mode == .debug and ends) try check(engine, kept, document, reader);
    return kept.report(document);
}

/// Debug builds: the kept texts are what a count makes now, or a change of one was missed.
fn check(engine: *engine_mod.StyleEngine, kept: *GeneratedText, document: *Instance, reader: *Reader) Error!void {
    if (kept.visits > 4096 * kept.counts) return;
    const other: *GeneratedText = try .create(kept.allocator);
    defer other.destroy();
    other.everywhere = kept.everywhere;
    other.teller = kept;
    const was = kept.outdated;
    try other.count(engine, document, reader);
    // (A style that the count made may be another one, which says so.)
    if (kept.outdated and !was) return;
    if (other.lacking) return;
    if (other.texts.count() != kept.texts.count()) invariant.fail(@src(), "a generated text came or went, and the count of before was kept");
    var texts = other.texts.iterator();
    while (texts.next()) |entry| {
        const text = kept.texts.getPtr(entry.key_ptr.*) orelse invariant.fail(@src(), "a generated text came, and the count of before was kept");
        if (!std.mem.eql(u8, kept.bytes(text.now), other.bytes(entry.value_ptr.now))) invariant.fail(@src(), "a generated text is another one, and the count of before was kept");
    }
}

/// A child of `node`, of `document`, came or went, or it shows other children: what is counted may be something else.
pub fn treeMoved(document: *Instance, node: *NodeBase) void {
    const engine = hooks.engineOf(document) orelse return;
    const rare = engine.rare orelse return;
    unsettleIn(rare, node);
}

/// What counts in the element `node` or below it may be something else.
pub fn unsettleIn(rare: *engine_mod.StyleEngine.Rare, node: *NodeBase) void {
    if (rare.generated_text) |kept| kept.unsettle(node);
    if (rare.marker_text) |kept| kept.outdated = true;
}

/// How many elements the counts of `document` came to: for the tests that count what a change costs.
pub fn visitsOf(document: *Instance) usize {
    const engine = hooks.engineOf(document) orelse return 0;
    const rare = engine.rare orelse return 0;
    return if (rare.generated_text) |kept| kept.visits else 0;
}

/// The language of `element` and of what is in it is another one. Whether the marks of some quotation may be, which its layout is told of.
pub fn languageMoved(engine: *engine_mod.StyleEngine) bool {
    const rare = engine.rare orelse return false;
    const kept = rare.generated_text orelse return false;
    if (kept.by_language) kept.outdated = true;
    return kept.by_language;
}

// ---------------------------------------------------------------------------
// The names and the functions of the texts
// ---------------------------------------------------------------------------

/// The names of the counters, each with a number, and the counter() and counters() that were read.
const Words = struct {
    arena: std.heap.ArenaAllocator,
    names: std.StringHashMapUnmanaged(u32) = .empty,
    uses: std.StringHashMapUnmanaged(Use) = .empty,

    /// `list-item`'s number.
    const list_item = 0;

    fn init(allocator: Allocator) Words {
        return .{ .arena = .init(allocator) };
    }

    fn deinit(self: *Words) void {
        self.arena.deinit();
    }

    /// Between two counts: a page that makes names without end does not make this grow so.
    fn trim(self: *Words) void {
        if (self.names.count() + self.uses.count() < 4096) return;
        self.names = .empty;
        self.uses = .empty;
        _ = self.arena.reset(.free_all);
    }

    fn numberOf(self: *Words, name: []const u8) Allocator.Error!u32 {
        if (std.mem.eql(u8, name, "list-item")) return list_item;
        if (self.names.get(name)) |number| return number;
        const a = self.arena.allocator();
        const number: u32 = @intCast(self.names.count() + 1);
        try self.names.put(a, try a.dupe(u8, name), number);
        return number;
    }

    /// The function that `text`, an item of a computed `content`, is.
    fn useOf(self: *Words, text: []const u8) Allocator.Error!Use {
        if (self.uses.get(text)) |use| return use;
        const a = self.arena.allocator();
        const use = try self.read(a, text);
        try self.uses.put(a, try a.dupe(u8, text), use);
        return use;
    }

    fn read(self: *Words, a: Allocator, text: []const u8) Allocator.Error!Use {
        const all = std.mem.startsWith(u8, text, "counters(");
        // A symbol's name by itself: it is drawn as that symbol, whatever the value.
        if (!all and !std.mem.startsWith(u8, text, "counter(")) return .{ .counter = list_item, .style = try a.dupe(u8, text) };
        var inner = text[if (all) "counters(".len else "counter(".len..];
        if (std.mem.endsWith(u8, inner, ")")) inner = inner[0 .. inner.len - 1];
        var stream = css.properties.Stream.init(inner);
        const name = try css.tokenizer.decode(a, stream.next().value);
        var use: Use = .{ .counter = try self.numberOf(name), .all = all };
        if (all) {
            _ = stream.next();
            use.separator = try css.tokenizer.decode(a, stream.next().stringContents());
        }
        if (stream.atEnd()) return use;
        _ = stream.next();
        _ = stream.peek();
        const style = std.mem.trim(u8, inner[stream.peeked_offset..], " ");
        // (A page's own name is as it is written, and a predefined one in any case of its letters.)
        const lower = try std.ascii.allocLowerString(a, style);
        use.predefined = css.counter_style_descriptors.isPredefined(lower);
        use.style = if (use.predefined) lower else try a.dupe(u8, style);
        return use;
    }
};

const Use = struct {
    counter: u32,
    /// counters(): the values of all the counters of the name, with `separator` between them.
    all: bool = false,
    separator: []const u8 = "",
    style: []const u8 = "decimal",
    predefined: bool = true,
};

// ---------------------------------------------------------------------------
// The count
// ---------------------------------------------------------------------------

/// A counter that is in scope (CSS Lists 3 4.4).
const Counter = struct {
    name: u32,
    /// The one of the same name that it is nested in: its place, or `none`.
    outer: u32,
    /// How many boxes the element is in that made it.
    depth: u32,
    value: Value,
    reversed: bool = false,
    /// Which one it is of those whose first value was not said, or `none`.
    start: u32 = none,
};

/// The first value of a reversed counter that is not said, as far as what counts in it was met (4.4.2).
const Start = struct { sum: i64 = 0, last: i64 = 0, set: bool = false };

/// An element whose contents the walk is in.
const Open = struct {
    element: *Instance,
    node: *NodeBase,
    children: Children = .none,
    /// Its ::after is still to come.
    after: bool,
    /// It has a box.
    boxed: bool,
    /// It made a counter for list items.
    resets: bool = false,
    /// Something in it or below it counts, or could not be asked.
    counts: bool,
    /// What is around it, where what counts in it stays in it (CSS Contain 2 3.4).
    around: ?Around = null,
    /// What is around its contents, where they are skipped: what counts in them stays in them, and is over before its ::after, which is none of them. They are
    /// boxes in a box of their own then, also those of an element that has none, which would stand among its siblings.
    skipped: ?Around = null,

    const Around = struct { floor: u32, quotes: u32 };

    const Children = union(enum) {
        none,
        /// The next one.
        listed: ?*NodeBase,
        assigned: struct { slot: *slot_helpers.SlotState, at: usize },
        /// A details': its first summary comes before the rest, wherever it stands.
        summary: *NodeBase,
        /// ... which are `shown` while the element is open.
        contents: struct { next: ?*NodeBase, summary: ?*NodeBase = null, shown: bool },
    };
};

const Walk = struct {
    kept: *GeneratedText,
    reader: *Reader,
    scratch: Allocator,
    texts: GeneratedText.Texts = .empty,
    characters: std.ArrayList(u8) = .empty,
    ends: std.ArrayList(u32) = .empty,
    lacking: bool = false,
    by_language: bool = false,

    /// The counters in scope, in the order in which they were made: those of an element's contents end with it, and stand at the end.
    counters: std.ArrayList(Counter) = .empty,
    /// By the number of a name, the place of its innermost counter, or `none`.
    innermost: std.ArrayList(u32) = .empty,
    /// How many boxes the walk is in.
    depth: u32 = 0,
    /// The counters before this place are around an element with style containment that the walk is in: nothing in it changes them.
    floor: u32 = 0,
    /// How many quotations are open.
    quotes: u32 = 0,
    /// The language that was asked for last, and its marks: most quotations of a page are in one.
    language: ?struct { tag: []const u8, marks: *const css.quote_marks.Marks } = null,
    open: std.ArrayList(Open) = .empty,
    /// The reversed counters without a first value that were met, and which is met next.
    starts: std.ArrayList(Start) = .empty,
    met: u32 = 0,
    /// Every one of `starts` is known: the walk before this one counted them.
    known: bool = false,
    marks: GeneratedText.Marks = .none,

    fn run(self: *Walk, document: *Instance) Error!void {
        self.texts.clearRetainingCapacity();
        self.characters.clearRetainingCapacity();
        self.ends.clearRetainingCapacity();
        self.counters.clearRetainingCapacity();
        self.innermost.clearRetainingCapacity();
        self.open.clearRetainingCapacity();
        self.depth = 0;
        self.floor = 0;
        self.quotes = 0;
        self.met = 0;
        var root = (bridge.getNodeBase(document) orelse return).firstElementChild();
        while (root) |node| : (root = node.nextElementSibling()) {
            try self.enter(node);
            while (self.open.items.len != 0) {
                const child = self.nextIn(&self.open.items[self.open.items.len - 1]) orelse {
                    try self.leave();
                    continue;
                };
                if (child.node_type == NodeBase.ELEMENT_NODE) try self.enter(child);
            }
        }
    }

    /// The next of the flat tree's children of `open`.
    fn nextIn(self: *Walk, open: *Open) ?*NodeBase {
        while (true) switch (open.children) {
            .none => return null,
            .listed => |child| {
                const node = child orelse return null;
                open.children = .{ .listed = node.next_sibling };
                return node;
            },
            .assigned => |*in| {
                if (in.at == in.slot.assigned_nodes.items.len) return null;
                defer in.at += 1;
                return in.slot.assigned_nodes.items[in.at].get() orelse continue;
            },
            .summary => |summary| {
                open.children = .{ .contents = .{ .next = open.node.firstChild(), .summary = summary, .shown = details_contents.isShown(open.node) } };
                return summary;
            },
            .contents => |*in| {
                // What a closed one skips has `content-visibility: hidden` around it.
                if (!in.shown) {
                    if (!self.kept.everywhere) return null;
                    in.shown = true;
                    self.skip(open);
                }
                const node = in.next orelse return null;
                in.next = node.next_sibling;
                if (node == in.summary) continue;
                return node;
            },
        };
    }

    /// What counts from here on stays in what the walk is in: what is around that, for `endContained`.
    fn contain(self: *Walk) Open.Around {
        defer self.floor = @intCast(self.counters.items.len);
        return .{ .floor = self.floor, .quotes = self.quotes };
    }

    fn endContained(self: *Walk, around: Open.Around) void {
        self.floor = around.floor;
        self.quotes = around.quotes;
    }

    /// The contents of `open`, which are skipped, begin.
    fn skip(self: *Walk, open: *Open) void {
        open.skipped = self.contain();
        self.depth += 1;
    }

    fn enter(self: *Walk, node: *NodeBase) Error!void {
        if (self.marks == .trusted) if (element_style.existingOfNode(node)) |state| if (state.walk.uncounted) return;
        const element = bridge.getInstanceTyped(Instance, node) orelse return;
        self.kept.visits += 1;
        const style = (try self.reader.walkStyle(element)) orelse {
            // Not to be had yet: this count is not the last one.
            self.lacking = true;
            return self.countsIn();
        };
        const display = style.display();
        const generated = generated: {
            const state = element_style.existingOf(element) orelse return self.countsIn();
            const cached = if (state.cached) |*cached| cached else return self.countsIn();
            if (display.box == .none or cached.rendered == .no) {
                // Nothing in it has a box. (It says so when it is shown.)
                if (self.marks != .none) state.walk.uncounted = true;
                return;
            }
            break :generated cached.generated;
        };
        // 4.5: an element without a box counts nothing. What is in it does, in the place of the element itself.
        const boxed = display.box != .contents;
        var open: Open = .{ .element = element, .node = node, .after = generated.after, .boxed = boxed, .counts = boxed and takesPart(style) };
        const skipped = layout_source.skipsContents(element, node, style);
        // (`style` is another's from the next read on.)
        const numbered = self.kept.parts or isInside(style);
        const marked = boxed and display.list_item and (generated.marker or numbered and Marker.of(style) == .number);
        if (boxed) {
            open.resets = try self.change(style, display.list_item);
            if (layout_source.containsStyle(style)) open.around = self.contain();
            self.depth += 1;
        }
        if (marked) try self.marker(element, numbered);
        if (generated.before and try self.pseudo(element, .before)) open.counts = true;
        if (skipped and self.kept.everywhere and open.around == null) self.skip(&open);
        if (!skipped or self.kept.everywhere) open.children = self.childrenOf(element, node);
        try self.open.append(self.scratch, open);
    }

    fn childrenOf(self: *Walk, element: *Instance, node: *NodeBase) Open.Children {
        return switch (layout_source.listOf(element, node)) {
            .children_of => |parent| list: {
                // What was read here is told of again when it changes, where a count is kept.
                if (self.marks != .none) layout_source.readNow(parent);
                if (parent != node or !details_contents.isDetails(node)) break :list .{ .listed = parent.firstChild() };
                if (details_contents.firstSummary(node)) |first| break :list .{ .summary = first };
                break :list .{ .contents = .{ .next = node.firstChild(), .shown = details_contents.isShown(node) } };
            },
            .assigned_to => |slot| .{ .assigned = .{ .slot = slot, .at = 0 } },
            .nothing => .none,
        };
    }

    fn leave(self: *Walk) Error!void {
        const open = self.open.items[self.open.items.len - 1];
        if (open.skipped) |around| {
            self.depth -= 1;
            self.end();
            self.endContained(around);
        }
        const counts = open.after and try self.pseudo(open.element, .after) or open.counts;
        _ = self.open.pop();
        if (counts) self.countsIn();
        if (self.marks != .none) if (element_style.existingOf(open.element)) |state| {
            state.walk.uncounted = !counts;
        };
        if (!open.boxed) return;
        self.depth -= 1;
        self.end();
        if (open.around) |around| self.endContained(around);
        if (!open.resets) return;
        self.settle();
    }

    /// The box that was met last is left, and the counters that it made go on in the siblings behind it where no box around has one of that name: "take from the parent first, and only take from the
    /// sibling if it's a new counter" (CSS Lists 3, what changed for https://github.com/w3c/csswg-drafts/issues/5477). Firefox and Safari do so; 4.4.1 has the older steps still, by which
    /// `<ol><li>a</li><ol><li>b</li></ol><li>c</li></ol>` numbers the last item as one of the inner list, and Chrome 160 ends every counter with its element that is in another one.
    fn settle(self: *Walk) void {
        var i = self.counters.items.len;
        while (i != 0) {
            i -= 1;
            const counter = &self.counters.items[i];
            if (counter.depth != self.depth) return;
            if (self.innermost.items[counter.name] == i and counter.outer != none and counter.outer >= self.floor) self.innermost.items[counter.name] = counter.outer;
        }
    }

    /// Something in the innermost of the elements that the walk is in counts.
    fn countsIn(self: *Walk) void {
        if (self.open.items.len != 0) self.open.items[self.open.items.len - 1].counts = true;
    }

    /// The counters that were made in the element whose contents end here are out of scope.
    fn end(self: *Walk) void {
        while (self.counters.items.len != 0) {
            const at = self.counters.items.len - 1;
            const counter = self.counters.items[at];
            if (counter.depth <= self.depth) return;
            if (self.innermost.items[counter.name] == at) self.innermost.items[counter.name] = counter.outer;
            self.counters.items.len = at;
        }
    }

    /// What a box of `style` does to the counters (4.4: new ones, then what is added, then what is set). Whether it made one.
    fn change(self: *Walk, style: *const ComputedStyle, list_item: bool) Error!bool {
        var resets = false;
        const reset = style.get(.counter_reset);
        if (reset == .counters) for (reset.counters.entries, 0..) |entry, i| {
            // 4.1: of several of one name the last.
            const again = for (reset.counters.entries[i + 1 ..]) |later| {
                if (std.mem.eql(u8, later.name, entry.name)) break true;
            } else false;
            if (again) continue;
            const name = try self.nameOf(entry.name);
            try self.begin(name, if (entry.number) |number| integerOf(number) else null, entry.reversed);
            resets = true;
        };
        const set = style.get(.counter_set);
        const increment = style.get(.counter_increment);
        var named = false;
        if (increment == .counters) for (increment.counters.entries) |entry| {
            const name = try self.nameOf(entry.name);
            if (name == Words.list_item) named = true;
            try self.add(name, integerOf(entry.number.?), sets(set, entry.name));
        };
        // 4.6: a list item counts itself, unless it says otherwise.
        if (list_item and !named) {
            const reversed = (try self.counterOf(Words.list_item)).reversed;
            try self.add(Words.list_item, if (reversed) -1 else 1, sets(set, "list-item"));
        }
        if (set == .counters) for (set.counters.entries) |entry| {
            const counter = try self.counterOf(try self.nameOf(entry.name));
            const value = integerOf(entry.number.?);
            if (self.startOf(counter)) |start| {
                start.sum += value;
                start.set = true;
            }
            counter.value = value;
        };
        return resets;
    }

    fn sets(set: css.style_values.Value, name: []const u8) bool {
        if (set == .counters) for (set.counters.entries) |entry| if (std.mem.eql(u8, entry.name, name)) return true;
        return false;
    }

    fn integerOf(value: css.style_values.Value) Value {
        return if (value == .integer) std.math.lossyCast(Value, value.integer) else 0;
    }

    fn nameOf(self: *Walk, name: []const u8) Error!u32 {
        const number = try self.kept.words.numberOf(name);
        try self.reach(number);
        return number;
    }

    fn reach(self: *Walk, number: u32) Error!void {
        while (self.innermost.items.len <= number) try self.innermost.append(self.scratch, none);
    }

    /// 4.4.2, "instantiate a counter": in the place of one that this box made, or a sibling before it.
    fn begin(self: *Walk, name: u32, value: ?Value, reversed: bool) Error!void {
        try self.reach(name);
        var counter: Counter = .{ .name = name, .outer = self.innermost.items[name], .depth = self.depth, .value = value orelse 0, .reversed = reversed };
        if (value == null) {
            // Its first value is for the walk after this one to know.
            defer self.met += 1;
            if (self.known) {
                if (self.met < self.starts.items.len) {
                    const start = self.starts.items[self.met];
                    counter.value = std.math.lossyCast(Value, start.sum + start.last);
                }
            } else {
                try self.starts.append(self.scratch, .{});
                counter.start = self.met;
            }
        }
        if (counter.outer != none and self.counters.items[counter.outer].depth == self.depth) {
            const place = counter.outer;
            counter.outer = self.counters.items[place].outer;
            self.counters.items[place] = counter;
            return;
        }
        self.innermost.items[name] = @intCast(self.counters.items.len);
        try self.counters.append(self.scratch, counter);
    }

    /// The counter that a box changes: a new one, where it has none or only one that is around the containment that it is in.
    fn counterOf(self: *Walk, name: u32) Error!*Counter {
        try self.reach(name);
        const at = self.innermost.items[name];
        if (at == none or at < self.floor) try self.begin(name, 0, false);
        return &self.counters.items[self.innermost.items[name]];
    }

    fn startOf(self: *Walk, counter: *const Counter) ?*Start {
        if (counter.start == none) return null;
        const start = &self.starts.items[counter.start];
        return if (start.set) null else start;
    }

    fn add(self: *Walk, name: u32, by: Value, then_set: bool) Error!void {
        const counter = try self.counterOf(name);
        if (self.startOf(counter)) |start| {
            if (by != 0) start.last = -@as(i64, by);
            // (Step 3.3 leaves the element that sets it before it adds what that one counts.)
            if (!then_set) start.sum -= by;
        }
        // One that would go over 32 bits is not counted ("the value must be clamped to that range" in Lists 3 4; Chrome 162, Firefox 164 and Safari 27.3 leave the counter as it is, and so does WPT
        // css-lists/counter-reset-increment-overflow-underflow.html): the number that is shown is one that something had.
        counter.value = std.math.add(Value, counter.value, by) catch counter.value;
    }

    /// The style of the pseudo-element `name` of `element`, whose own was read last; null for one without a box.
    fn styleOf(self: *Walk, element: *Instance, name: []const u8) Error!?*const ComputedStyle {
        const style = (try self.reader.pseudoStyle(element, name)) orelse {
            self.lacking = true;
            return null;
        };
        return if (style.display().box == .none) null else style;
    }

    /// The ::marker of a list item. Its number has a text where that is wanted, `numbered`: in the item's line. Of one beside it only what a page's
    /// own rule says is met, which could open a quotation.
    fn marker(self: *Walk, element: *Instance, numbered: bool) Error!void {
        const style = (try self.styleOf(element, "marker")) orelse return;
        return self.writeMarker(element, .marker, style, numbered);
    }

    /// The marker of the ::before or the ::after of `element`, whose style is `around`.
    noinline fn nestedMarker(self: *Walk, element: *Instance, which: layout_source.Pseudo, around: *const ComputedStyle) Error!void {
        const held = (try engine_mod.styleUnder(element, layout_source.pseudoName(which), around, true)) orelse return;
        defer held.release();
        return self.writeMarker(element, which, held.style, true);
    }

    fn writeMarker(self: *Walk, element: *Instance, which: layout_source.Pseudo, style: *const ComputedStyle, numbered: bool) Error!void {
        const content = style.get(.content);
        if (content == .content) return self.write(element, which, style, content.content);
        if (!numbered or isKeyword(content, .none)) return;
        const number = switch (Marker.of(style)) {
            .number => |number| number,
            else => return,
        };
        try self.reach(Words.list_item);
        const at = self.innermost.items[Words.list_item];
        const start = self.characters.items.len;
        self.kept.styles.pointer = pointerOf(style);
        try self.kept.styles.writeMarker(&self.characters, self.kept.allocator, if (at == none) 0 else self.counters.items[at].value, number.style, number.scope);
        try self.keep(element, which, start, self.ends.items.len);
    }

    /// The ::before or the ::after of `element`. Whether it counts, or shows what is counted.
    fn pseudo(self: *Walk, element: *Instance, comptime which: layout_source.Pseudo) Error!bool {
        const style = (try self.styleOf(element, @tagName(which))) orelse return self.lacking;
        const content = style.get(.content);
        // `none` and `normal`: no box (4.5).
        if (content != .content) return false;
        const counts = takesPart(style);
        const display = style.display();
        const resets = display.box != .contents and try self.change(style, display.list_item);
        if (display.list_item and display.box != .contents) try self.nestedMarker(element, if (which == .before) .before_marker else .after_marker, style);
        try self.write(element, which, style, content.content);
        if (resets) self.settle();
        return counts;
    }

    /// The text of the pseudo-element `which` of `element`, whose style is `style` and whose content is `content`, kept where it is counted.
    fn write(self: *Walk, element: *Instance, which: layout_source.Pseudo, style: *const ComputedStyle, content: *const css.style_values.Content) Error!void {
        const a = self.kept.allocator;
        const start = self.characters.items.len;
        const ends = self.ends.items.len;
        const keeps_ends = self.kept.parts or hasPicture(content);
        self.kept.styles.pointer = pointerOf(style);
        var counted = false;
        for (shownItems(content)) |item| {
            switch (item.kind) {
                .text => try self.characters.appendSlice(a, item.text),
                .counter => {
                    counted = true;
                    try self.writeCounter(element, item.text);
                },
                .quote => {
                    counted = true;
                    try self.writeQuote(element, style, item.text);
                },
                else => {},
            }
            if (keeps_ends) try self.ends.append(a, @intCast(self.characters.items.len));
        }
        if (counted) return self.keep(element, which, start, ends);
        self.characters.items.len = start;
        self.ends.items.len = ends;
    }

    fn keep(self: *Walk, element: *Instance, which: layout_source.Pseudo, start: usize, ends: usize) Error!void {
        try self.texts.put(self.kept.allocator, layout_source.idOf(element, which).id, .{ .now = .{ .start = @intCast(start), .end = @intCast(self.characters.items.len) }, .ends = @intCast(ends), .items = @intCast(self.ends.items.len - ends) });
    }

    /// 4.7: "Outputting Counters".
    fn writeCounter(self: *Walk, element: *Instance, text: []const u8) Error!void {
        const use = try self.kept.words.useOf(text);
        try self.reach(use.counter);
        // "If no counter named <counter-name> exists on an element where counter() or counters() is used, one is first instantiated with a
        // starting value of 0": from here on what is in the element counts in it.
        if (self.innermost.items[use.counter] == none) try self.begin(use.counter, 0, false);
        const a = self.kept.allocator;
        // (A page's own style is looked for from the tree that the element is in.)
        const scope = if (use.predefined) 0 else engine_mod.treeScopeOf(element);
        const innermost = self.innermost.items[use.counter];
        if (!use.all) return self.kept.styles.write(&self.characters, a, self.counters.items[innermost].value, use.style, scope);
        var values: std.ArrayList(Value) = .empty;
        var at = innermost;
        while (at != none) : (at = self.counters.items[at].outer) try values.append(self.scratch, self.counters.items[at].value);
        var i = values.items.len;
        while (i != 0) {
            i -= 1;
            try self.kept.styles.write(&self.characters, a, values.items[i], use.style, scope);
            if (i != 0) try self.characters.appendSlice(a, use.separator);
        }
    }

    /// CSS Content 3 4.2: "Inserting Quotation Marks".
    fn writeQuote(self: *Walk, element: *Instance, style: *const ComputedStyle, keyword: []const u8) Error!void {
        const opens = std.mem.endsWith(u8, keyword, "open-quote");
        // A mark that closes nothing is an error, and nothing is written for it.
        if (!opens and self.quotes == 0) return;
        const depth = if (opens) self.quotes else self.quotes - 1;
        self.quotes = if (opens) self.quotes + 1 else depth;
        if (std.mem.startsWith(u8, keyword, "no-")) return;
        const a = self.kept.allocator;
        switch (style.get(.quotes)) {
            .text => |text| {
                var stream = css.properties.Stream.init(text.bytes);
                // "If the depth is greater than the number of pairs, the last pair is repeated."
                var mark: []const u8 = "";
                var pair: u32 = 0;
                while (!stream.atEnd() and pair <= depth) : (pair += 1) {
                    const first = stream.next();
                    const second = stream.next();
                    mark = (if (opens) first else second).stringContents();
                }
                const decoded = try css.tokenizer.decode(self.scratch, mark);
                try self.characters.appendSlice(a, decoded);
            },
            .keyword => |word| if (word != .none) {
                // `auto`: by the language of the text around the element, not by its own (4.1, and Gecko's nsQuoteNode; Blink takes the
                // element's own).
                self.by_language = true;
                const node = bridge.getNodeBase(element) orelse return;
                const tag = selector_matching.languageAround(node);
                const known = if (self.language) |last| last.tag.ptr == tag.ptr and last.tag.len == tag.len else false;
                if (!known) self.language = .{ .tag = tag, .marks = css.quote_marks.of(tag) };
                try self.characters.appendSlice(a, self.language.?.marks[(if (depth == 0) @as(usize, 0) else 2) + @intFromBool(!opens)]);
            },
            else => {},
        }
    }
};
