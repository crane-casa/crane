//! A keyframe effect's keyframes (Web Animations 1 5.3.1): "process a
//! keyframes argument" (6.6.3), "compute missing keyframe offsets" (5.3.3),
//! the property names of 6.6.2, and the objects getKeyframes() returns.
//!
//! Values are kept as written in CSS after the property's own grammar
//! accepted them (6.6.3 step 8.1 "parse the property value using the syntax
//! specified for that property ... If the property value is invalid, discard
//! the property-value pair"): the CSS module parses and serializes them
//! (css.declarations), so getKeyframes() returns the serialization of the
//! specified value, as the browsers do. What the effect stack applies to a style
//! (5.3.2-5.3.4, effect_stack.zig) is the same values as declarations, parsed
//! once (`Keyframe.declarations`).
//!
//! Spec: https://drafts.csswg.org/web-animations-1/#processing-a-keyframes-argument
const std = @import("std");
const sorting = @import("sorting");
const runtime = @import("runtime");
const engine = @import("engine");
const invariant = @import("invariant");
const dictionaries = @import("dictionaries");
const enums = @import("enums");
const typedefs = @import("typedefs");
const css = @import("css");
const easing_mod = @import("easing.zig");
const interfaces = @import("interfaces");
const ranges = @import("ranges.zig");

const Allocator = std.mem.Allocator;
const JSValue = runtime.JSValue;

pub const CompositeOrAuto = enum { replace, add, accumulate, auto };

/// One animation property-value pair: the property's CSS name (a custom
/// property's as written) and its value serialized. Both OWNED.
pub const Property = struct {
    name: []u8,
    value: []u8,
    /// What the values of the animation are made from.
    exact: Exact = .text,

    /// The text of a value has six digits, and an animation counts with all that
    /// the page gave (CSS Values 4 6; CSSOM, "serialize a CSS component value",
    /// cuts the text alone; GitHub #1908). OWNED.
    pub const Exact = union(enum) {
        /// `value` says it all.
        text,
        /// The value itself, of a property that is one longhand.
        value: css.style_values.Value,
        /// The text as the page wrote it.
        written: []const u8,

        pub fn deinit(self: Exact, allocator: Allocator) void {
            switch (self) {
                .text => {},
                .value => |v| v.release(),
                .written => |text| allocator.free(text),
            }
        }
    };

    pub fn deinit(self: Property, allocator: Allocator) void {
        allocator.free(self.name);
        allocator.free(self.value);
        self.exact.deinit(allocator);
    }

    /// A copy. `name` and `value` are borrowed, `exact` too.
    pub fn of(allocator: Allocator, name: []const u8, value: []const u8, exact: Exact) Allocator.Error!Property {
        const own_name = try allocator.dupe(u8, name);
        errdefer allocator.free(own_name);
        const own_value = try allocator.dupe(u8, value);
        errdefer allocator.free(own_value);
        const own_exact: Exact = switch (exact) {
            .text => .text,
            .value => |v| held: {
                v.retain();
                break :held exact;
            },
            .written => |text| .{ .written = try allocator.dupe(u8, text) },
        };
        return .{ .name = own_name, .value = own_value, .exact = own_exact };
    }
};

/// A keyframe's values as declarations. A copy of the effect shares them, with
/// the base URL that they were given with.
const Parsed = struct {
    allocator: Allocator,
    references: u32 = 1,
    block: css.declarations.DeclarationBlock,

    fn release(self: *Parsed) void {
        self.references -= 1;
        if (self.references != 0) return;
        self.block.deinit();
        self.allocator.destroy(self);
    }
};

/// Where keyframes come from, which the URLs in their values are resolved against (CSS Values 4 4.5.1): the style sheet of a
/// @keyframes rule, or, for those that script gives, the document of `node`.
pub const Origin = struct {
    /// The effect's target, or the document where it has none.
    node: *runtime.Instance,
    sheet: ?*@import("../style/sheet.zig").SheetRecord = null,

    fn context(self: Origin, allocator: Allocator, text: []const u8) Allocator.Error!resource_loading.ParseContext {
        if (self.sheet) |record| return .forSheet(record, self.node, text);
        return resource_loading.inlineParseContext(self.node, allocator, false, text);
    }
};

const resource_loading = @import("../style/resource_loading.zig");

pub const RangePlace = struct {
    name: css.keyframe_values.Range,
    percentage: f64,
    /// The computed offset that it had last on a timeline with an end, which stays when that is inactive. NaN where it had none.
    known: f64 = std.math.nan(f64),

    pub fn eql(a: RangePlace, b: RangePlace) bool {
        return a.name == b.name and a.percentage == b.percentage;
    }
};

pub const Keyframe = struct {
    /// 5.3.1 the keyframe offset; null for one spaced automatically.
    offset: ?f64 = null,
    /// 5.3.3 the computed keyframe offset. NaN for one that a named range says the place of, on a timeline that has not that range: it is no part of the animation there.
    computed_offset: f64 = 0,
    /// The place in a named range of the timeline that the keyframe is at, in percent of the range (Scroll-driven Animations 1, "Named Timeline Range Keyframe Selectors"). `offset`
    /// is null then, and `List.place` computes the other.
    range: ?RangePlace = null,
    /// The keyframe-specific easing function. OWNED.
    easing: easing_mod.Easing = .{},
    /// The keyframe-specific composite operation; `.auto` is unset.
    composite: CompositeOrAuto = .auto,
    /// `properties` stand in the order of their declarations, which says which of two counts: those of a @keyframes rule (CSS Animations 2 3.2 step 2.3.1). Else the
    /// rules of 5.3.3 do (`declarationBlock`).
    in_order: bool = false,
    properties: std.ArrayListUnmanaged(Property) = .empty,
    /// `properties`, parsed: by `List.resolve` where they name a resource, and
    /// else by the first sample (`declarations`).
    parsed: ?*Parsed = null,

    pub fn deinit(self: *Keyframe, allocator: Allocator) void {
        self.changed();
        self.easing.deinit(allocator);
        for (self.properties.items) |property| property.deinit(allocator);
        self.properties.deinit(allocator);
    }

    fn clone(self: *const Keyframe, allocator: Allocator) Allocator.Error!Keyframe {
        var copy: Keyframe = .{ .offset = self.offset, .computed_offset = self.computed_offset, .range = self.range, .composite = self.composite, .in_order = self.in_order };
        errdefer copy.deinit(allocator);
        copy.easing = try self.easing.clone(allocator);
        try copy.properties.ensureTotalCapacity(allocator, self.properties.items.len);
        for (self.properties.items) |property| copy.properties.appendAssumeCapacity(try .of(allocator, property.name, property.value, property.exact));
        if (self.parsed) |parsed| {
            parsed.references += 1;
            copy.parsed = parsed;
        }
        return copy;
    }

    /// The keyframe's values, to cascade above a style. Borrowed: they stand as
    /// long as the keyframe does and is not `changed`.
    pub fn declarations(self: *Keyframe, allocator: Allocator) Allocator.Error!*const css.declarations.DeclarationBlock {
        if (self.parsed == null) try self.parse(allocator, null);
        return &self.parsed.?.block;
    }

    fn parse(self: *Keyframe, allocator: Allocator, origin: ?Origin) Allocator.Error!void {
        const parsed = try allocator.create(Parsed);
        errdefer allocator.destroy(parsed);
        parsed.* = .{ .allocator = allocator, .block = try declarationBlock(allocator, self, origin) };
        self.changed();
        self.parsed = parsed;
    }

    /// `properties` are others: what was parsed of them goes.
    pub fn changed(self: *Keyframe) void {
        if (self.parsed) |parsed| parsed.release();
        self.parsed = null;
    }
};

/// What the values of an effect's keyframes can bring to a style that has it not by itself.
pub const Brings = packed struct(u8) {
    /// An image, or a document that an SVG reference names.
    images: bool = false,
    /// Another face of a web font.
    fonts: bool = false,
    /// A custom property takes numbers or colours. None of them names an image or a font, but what a style makes of one may
    /// change with it (`font-weight: var(--w)`).
    numbers: bool = false,
    /// The element has a box, or has none, by them (`display`).
    boxes: bool = false,
    /// `images` for a var() alone: whether it stands for one is known where the custom properties of an element are.
    images_by_name: bool = false,
    /// Custom properties take values that may name something.
    names: bool = false,
    _: u2 = 0,
};

/// A keyframe effect's keyframes, loosely sorted by offset.
pub const List = struct {
    frames: std.ArrayListUnmanaged(Keyframe) = .empty,
    /// What the values can bring, once it was asked of the finished list
    /// (dom.style animated_resources `broughtBy`).
    brings: ?Brings = null,
    /// They are a style's: those at places in named ranges, which are behind the others, stand in the order of their places (what the three browsers' getKeyframes() says; a script's
    /// stand as it gave them).
    of_style: bool = false,

    /// Computes the offsets of the keyframes whose place a named range says: in relation to the part of the timeline that the animation is attached to, from `attached[0]` to
    /// `attached[1]`, whatever its iterations. `sample`: where the timeline is, null for an inactive one and for one that has no end (`on_progress` false). Whether any is another.
    pub fn place(self: *List, allocator: Allocator, on_progress: bool, sample: ?*const @import("../scroll_timelines.zig").Sample, attached: [2]f64) bool {
        var moved = false;
        for (self.frames.items) |*frame| {
            const range = if (frame.range) |*range| range else continue;
            const length = attached[1] - attached[0];
            const time: ?f64 = if (sample) |now| now.placeIn(allocator, range.name, .percent(range.percentage)) else null;
            const offset = if (time != null and length > 0) (time.? - attached[0]) / length else std.math.nan(f64);
            if (sample != null or !on_progress) range.known = offset;
            if (offset == frame.computed_offset or (std.math.isNan(offset) and std.math.isNan(frame.computed_offset))) continue;
            frame.computed_offset = offset;
            moved = true;
        }
        if (moved and self.of_style) sorting.stable(Keyframe, self.frames.items, {}, struct {
            fn lessThan(_: void, a: Keyframe, b: Keyframe) bool {
                if (a.range == null or b.range == null) return a.range == null and b.range != null;
                return a.computed_offset < b.computed_offset;
            }
        }.lessThan);
        return moved;
    }

    /// The keyframes that take part, in the order of their computed offsets, as places in `frames`: OWNED. Null where that is all of them as they stand, which it is but for named ranges.
    pub fn order(self: *const List, allocator: Allocator) Allocator.Error!?[]usize {
        for (self.frames.items) |*frame| {
            if (frame.range != null) break;
        } else return null;
        var out: std.ArrayListUnmanaged(usize) = try .initCapacity(allocator, self.frames.items.len);
        for (self.frames.items, 0..) |*frame, i| if (!std.math.isNan(frame.computed_offset)) out.appendAssumeCapacity(i);
        sorting.stable(usize, out.items, self, struct {
            fn lessThan(list: *const List, a: usize, b: usize) bool {
                return list.frames.items[a].computed_offset < list.frames.items[b].computed_offset;
            }
        }.lessThan);
        return try out.toOwnedSlice(allocator);
    }

    pub fn deinit(self: *List, allocator: Allocator) void {
        for (self.frames.items) |*frame| frame.deinit(allocator);
        self.frames.deinit(allocator);
        self.* = .{};
    }

    pub fn clone(self: *const List, allocator: Allocator) Allocator.Error!List {
        var copy: List = .{ .of_style = self.of_style };
        errdefer copy.deinit(allocator);
        try copy.frames.ensureTotalCapacity(allocator, self.frames.items.len);
        for (self.frames.items) |*frame| copy.frames.appendAssumeCapacity(try frame.clone(allocator));
        return copy;
    }

    /// The URLs in the values are those of `origin`, as it is now, whatever
    /// becomes of it: each keyframe that names one is parsed here (as Blink parses
    /// every one, StringKeyframe::SetCSSPropertyValue).
    pub fn resolve(self: *List, allocator: Allocator, origin: Origin) Allocator.Error!void {
        for (self.frames.items) |*frame| {
            const names = for (frame.properties.items) |property| {
                if (resource_loading.mayHaveResources(property.value)) break true;
            } else false;
            if (names) try frame.parse(allocator, origin);
        }
    }
};

// ============================================================================
// 6.6.2 Property names and IDL names
// ============================================================================

/// "IDL attribute name to animation property name" (6.6.2), into `out`:
/// null when `attribute` names no animatable property by its IDL name.
fn animationPropertyName(attribute: []const u8, buffer: []u8) ?[]const u8 {
    // 1. A custom property is its own name.
    if (isCustomPropertyName(attribute)) return attribute;
    // 2-3.
    if (std.mem.eql(u8, attribute, "cssFloat")) return "float";
    if (std.mem.eql(u8, attribute, "cssOffset")) return "offset";
    // 4. CSSOM "IDL attribute to CSS property".
    var len: usize = 0;
    if (std.mem.startsWith(u8, attribute, "webkit")) {
        if (len >= buffer.len) return null;
        buffer[len] = '-';
        len += 1;
    }
    for (attribute) |c| {
        if (std.ascii.isUpper(c)) {
            if (len + 2 > buffer.len) return null;
            buffer[len] = '-';
            buffer[len + 1] = std.ascii.toLower(c);
            len += 2;
        } else {
            if (len >= buffer.len) return null;
            buffer[len] = c;
            len += 1;
        }
    }
    const name = buffer[0..len];
    // Only the attribute names CSSOM derives from a property are keys of
    // "animatable properties" (6.6.3 step 3.2): `background-color` and
    // `float` are not, `backgroundColor` and `cssFloat` are.
    var check: [64]u8 = undefined;
    const back = idlAttributeName(name, &check) orelse return null;
    if (!std.mem.eql(u8, back, attribute)) return null;
    const property = css.properties.lookup(name) orelse return null;
    if (!isAnimatable(property)) return null;
    return name;
}

/// "Animation property name to IDL attribute name" (6.6.2).
pub fn idlAttributeName(property: []const u8, buffer: []u8) ?[]const u8 {
    if (isCustomPropertyName(property)) return property;
    if (std.mem.eql(u8, property, "float")) return "cssFloat";
    if (std.mem.eql(u8, property, "offset")) return "cssOffset";
    // CSSOM "CSS property to IDL attribute", with the lowercase first flag
    // for a -webkit- name.
    var source = property;
    if (std.mem.startsWith(u8, property, "-webkit-")) source = property[1..];
    var len: usize = 0;
    var upper = false;
    for (source) |c| {
        if (c == '-') {
            upper = true;
            continue;
        }
        if (len >= buffer.len) return null;
        buffer[len] = if (upper) std.ascii.toUpper(c) else c;
        upper = false;
        len += 1;
    }
    return buffer[0..len];
}

fn isCustomPropertyName(name: []const u8) bool {
    return name.len > 2 and std.mem.startsWith(u8, name, "--");
}

/// Web Animations 5.2: the properties whose Animation type is "not
/// animatable" - the animation and transition parameters, and those that
/// would change what animates (Blink CSSAnimations::
/// IsAnimationAffectingProperty, Gecko's nsCSSProps::IsAnimatable).
fn isAnimatable(property: css.properties.Property) bool {
    const name = switch (property) {
        .longhand => |l| l.name(),
        .shorthand => |s| s.name(),
    };
    if (std.mem.startsWith(u8, name, "animation") or std.mem.startsWith(u8, name, "transition")) return false;
    if (std.mem.startsWith(u8, name, "scroll-timeline") or std.mem.startsWith(u8, name, "view-timeline")) return false;
    // `all` is a shorthand whose longhands animate (CSS Cascade 5 3.2:
    // "Animation type: see individual properties"); its expansion leaves out
    // direction and unicode-bidi, which are not animatable either. Firefox
    // and Safari animate it (web-animations/animation-model/keyframe-effects/
    // computed-keyframes-shorthands.html passes in both; Chrome 157 fails it).
    const not_animatable = [_][]const u8{
        "direction",      "unicode-bidi", "writing-mode", "text-orientation", "text-combine-upright",
        "will-change",    "contain",      "container",    "container-name",   "container-type",
        "timeline-scope",
    };
    for (not_animatable) |n| if (std.mem.eql(u8, name, n)) return false;
    return true;
}

// ============================================================================
// 6.6.3 Processing a keyframes argument
// ============================================================================

pub const Error = engine.Error || error{TypeError};

/// "Process a keyframes argument" for `object` (null: no keyframes).
/// Exceptions script throws while it is read come back as
/// `error.ExceptionPending`; the algorithm's own as `error.TypeError`.
pub fn process(realm: runtime.Context, allocator: Allocator, object: ?JSValue) Error!List {
    // 1.
    const input = object orelse return .{};
    if (isNullish(realm, input)) return .{};
    // 2.
    var room: [256]u8 = undefined;
    var few: std.heap.BufferFirstAllocator = .init(&room, allocator);
    var processed: Builder = .{ .allocator = allocator, .here = few.allocator(), .realm = realm };
    errdefer processed.deinit();
    // 3-5.
    const iterated = try engine.iterate(realm, input, Builder.eachKeyframe, &processed);
    if (!iterated) try processed.propertyIndexed(input);
    var list = processed.finish();
    errdefer list.deinit(allocator);
    // 6. "If processed keyframes is not loosely sorted by offset, throw a
    // TypeError."
    var previous: ?f64 = null;
    for (list.frames.items) |frame| {
        const offset = frame.offset orelse continue;
        if (previous) |p| if (offset < p) return error.TypeError;
        previous = offset;
    }
    // 7.
    for (list.frames.items) |frame| {
        const offset = frame.offset orelse continue;
        if (offset < 0 or offset > 1) return error.TypeError;
    }
    // 8. Values were parsed with their grammar as they were read; the
    // easings are parsed now, after every read.
    for (list.frames.items, processed.easing_texts.items) |*frame, text| {
        frame.easing = (try easing_mod.parse(allocator, text)) orelse return error.TypeError;
    }
    // 9. "unused easings".
    for (processed.unused_easings.items) |text| {
        var parsed = (try easing_mod.parse(allocator, text)) orelse return error.TypeError;
        parsed.deinit(allocator);
    }
    processed.freeTexts();
    computeMissingOffsets(list.frames.items);
    return list;
}

/// 5.3.3 "compute missing keyframe offsets", of all but those at a place in a named range of a timeline, which are no neighbours of the others: `List.place` computes theirs.
pub fn computeMissingOffsets(frames: []Keyframe) void {
    // 1. (NaN stands for null while computing.)
    var first: ?usize = null;
    var last: usize = 0;
    for (frames, 0..) |*frame, i| {
        frame.computed_offset = frame.offset orelse std.math.nan(f64);
        if (frame.range != null) continue;
        if (first == null) first = i;
        last = i;
    }
    // 2.
    const start_at = first orelse return;
    if (last != start_at and std.math.isNan(frames[start_at].computed_offset)) frames[start_at].computed_offset = 0;
    // 3.
    if (std.math.isNan(frames[last].computed_offset)) frames[last].computed_offset = 1;
    // 4.
    var a = start_at;
    while (a < last) {
        var between: usize = 0;
        const b = for (frames[a + 1 .. last + 1], a + 1..) |*frame, i| {
            if (frame.range != null) continue;
            if (!std.math.isNan(frame.computed_offset)) break i;
            between += 1;
        } else invariant.fail(@src(), "the last keyframe has an offset");
        const start = frames[a].computed_offset;
        const end = frames[b].computed_offset;
        const n: f64 = @floatFromInt(between + 1);
        var index: f64 = 1;
        for (frames[a + 1 .. b]) |*frame| if (frame.range == null) {
            frame.computed_offset = start + (end - start) * index / n;
            index += 1;
        };
        a = b;
    }
}

/// The steps' working state: the keyframes, and the easing strings, which
/// 6.6.3 step 8 parses after every property has been read.
const Builder = struct {
    allocator: Allocator,
    /// For what ends with the steps: the easing strings.
    here: Allocator,
    realm: runtime.Context,
    frames: std.ArrayListUnmanaged(Keyframe) = .empty,
    easing_texts: std.ArrayListUnmanaged([]u8) = .empty,
    unused_easings: std.ArrayListUnmanaged([]u8) = .empty,

    fn deinit(self: *Builder) void {
        for (self.frames.items) |*frame| frame.deinit(self.allocator);
        self.frames.deinit(self.allocator);
        self.freeTexts();
    }

    fn freeTexts(self: *Builder) void {
        for (self.easing_texts.items) |text| self.here.free(text);
        self.easing_texts.deinit(self.here);
        for (self.unused_easings.items) |text| self.here.free(text);
        self.unused_easings.deinit(self.here);
        self.easing_texts = .empty;
        self.unused_easings = .empty;
    }

    fn finish(self: *Builder) List {
        const list: List = .{ .frames = self.frames };
        self.frames = .empty;
        return list;
    }

    /// 5.3.6-5.3.7 for one item of an iterable.
    fn eachKeyframe(data: ?*anyopaque, item: JSValue) engine.Error!void {
        const self: *Builder = @ptrCast(@alignCast(data.?));
        // 6. "If Type(nextItem) is not Undefined, Null or Object, throw a
        // TypeError."
        const kind = engine.typeOf(self.realm, item);
        if (kind != .undefined and kind != .null and kind != .object) return error.TypeError;
        // 7.
        try self.keyframeLike(item);
    }

    /// "Process a keyframe-like object" with allow lists false, appended.
    fn keyframeLike(self: *Builder, input: JSValue) engine.Error!void {
        var frame: Keyframe = .{};
        errdefer frame.deinit(self.allocator);
        // 1. Convert input to BaseKeyframe via the binding's dictionary converter
        // (WebIDL 3.2.18: members in lexicographic order composite, easing, offset;
        // restricted double? offset rejects NaN/Infinity; non-nullable composite/easing
        // convert null by their types).
        const held = try self.convert(dictionaries.BaseKeyframe, input);
        defer held.release(self.allocator);
        if (held.value.composite) |c| frame.composite = compositeFromEnum(c);
        const easing_text = try self.here.dupe(u8, if (held.value.easing) |e| e.asSlice() else "linear");
        errdefer self.here.free(easing_text);
        if (held.value.offset) |given| self.placeAt(&frame, try self.placeOf(given));
        // 2-8.
        if (!isNullish(self.realm, input)) try self.readProperties(input, &frame, false);
        try self.easing_texts.ensureUnusedCapacity(self.here, 1);
        // Nearly every animation goes from one keyframe to another.
        if (self.frames.capacity == 0) try self.frames.ensureTotalCapacityPrecise(self.allocator, 2);
        try self.frames.append(self.allocator, frame);
        self.easing_texts.appendAssumeCapacity(easing_text);
    }

    /// The property-indexed form (6.6.3 step 5, "Otherwise").
    fn propertyIndexed(self: *Builder, input: JSValue) engine.Error!void {
        // A non-object is no dictionary (WebIDL dictionary conversion).
        const kind = engine.typeOf(self.realm, input);
        if (kind != .object) return error.TypeError;
        // 1. Convert input to BasePropertyIndexedKeyframe via the binding's
        // dictionary converter (composite, easing, offset in lexicographic order).
        var composites: std.ArrayListUnmanaged(CompositeOrAuto) = .empty;
        defer composites.deinit(self.allocator);
        var easings: std.ArrayListUnmanaged([]u8) = .empty;
        defer {
            for (easings.items) |text| self.allocator.free(text);
            easings.deinit(self.allocator);
        }
        var offsets: std.ArrayListUnmanaged(ranges.Place) = .empty;
        defer offsets.deinit(self.allocator);
        {
            const held = try self.convert(dictionaries.BasePropertyIndexedKeyframe, input);
            defer held.release(self.allocator);
            if (held.value.composite) |c| switch (c) {
                .composite_operation_or_auto => |one| try composites.append(self.allocator, compositeFromEnum(one)),
                .composite_operation_or_auto_sequence => |seq| for (seq) |one| try composites.append(self.allocator, compositeFromEnum(one)),
            };
            if (held.value.easing) |e| switch (e) {
                .domstring => |one| try easings.append(self.allocator, try self.allocator.dupe(u8, one.asSlice())),
                .domstring_sequence => |seq| for (seq) |one| try easings.append(self.allocator, try self.allocator.dupe(u8, one.asSlice())),
            };
            if (held.value.offset.was_passed) {
                // Present `null` is a single null offset; absent `offset` (or
                // undefined) takes the member default `[]`.
                if (held.value.offset.value) |o| switch (o) {
                    .double_or_cssnumeric_value_or_timeline_range_offset_or_domstring_sequence => |seq| for (seq) |one| try offsets.append(self.allocator, if (one) |given| try self.placeOf(given) else .{}),
                    inline else => |_, tag| try offsets.append(self.allocator, try self.placeOf(@unionInit(typedefs.DoubleOrCSSNumericValueOrTimelineRangeOffsetOrDOMString, @tagName(tag), @field(o, @tagName(tag))))),
                } else try offsets.append(self.allocator, .{});
            }
        }
        // The property values, each a list.
        var indexed: Keyframe = .{};
        defer indexed.deinit(self.allocator);
        var lists: std.ArrayListUnmanaged([][]u8) = .empty;
        defer {
            for (lists.items) |list| {
                for (list) |text| self.allocator.free(text);
                self.allocator.free(list);
            }
            lists.deinit(self.allocator);
        }
        try self.readIndexedProperties(input, &indexed, &lists);
        // 2. Each property's own keyframes, offsets computed per property.
        var processed: std.ArrayListUnmanaged(Keyframe) = .empty;
        defer {
            for (processed.items) |*frame| frame.deinit(self.allocator);
            processed.deinit(self.allocator);
        }
        for (indexed.properties.items, lists.items) |property, values| {
            const first = processed.items.len;
            for (values) |value| {
                var frame: Keyframe = .{};
                errdefer frame.deinit(self.allocator);
                if (try parsedProperty(self.allocator, property.name, value)) |parsed| {
                    errdefer parsed.deinit(self.allocator);
                    try frame.properties.append(self.allocator, parsed);
                }
                try processed.append(self.allocator, frame);
            }
            computeMissingOffsets(processed.items[first..]);
        }
        // 3. Sort by computed offset (stable).
        sorting.stable(Keyframe, processed.items, {}, struct {
            fn lessThan(_: void, a: Keyframe, b: Keyframe) bool {
                return a.computed_offset < b.computed_offset;
            }
        }.lessThan);
        // 4. Merge adjacent keyframes with equal computed offsets.
        var merged: std.ArrayListUnmanaged(Keyframe) = .empty;
        errdefer {
            for (merged.items) |*frame| frame.deinit(self.allocator);
            merged.deinit(self.allocator);
        }
        for (processed.items) |*frame| {
            if (merged.items.len != 0 and merged.items[merged.items.len - 1].computed_offset == frame.computed_offset) {
                const into = &merged.items[merged.items.len - 1];
                try into.properties.appendSlice(self.allocator, frame.properties.items);
                frame.properties.clearRetainingCapacity();
                continue;
            }
            try merged.append(self.allocator, .{ .computed_offset = frame.computed_offset, .properties = frame.properties });
            frame.properties = .empty;
        }
        // 5-6. Offsets, by position.
        for (merged.items, 0..) |*frame, i| {
            self.placeAt(frame, if (i < offsets.items.len) offsets.items[i] else .{});
        }
        // 7-11. Easings, repeated; the excess kept as unused.
        if (easings.items.len == 0) try easings.append(self.allocator, try self.allocator.dupe(u8, "linear"));
        try self.easing_texts.ensureUnusedCapacity(self.here, merged.items.len);
        for (merged.items, 0..) |_, i| {
            self.easing_texts.appendAssumeCapacity(try self.here.dupe(u8, easings.items[i % easings.items.len]));
        }
        if (easings.items.len > merged.items.len) {
            for (easings.items[merged.items.len..]) |text| try self.unused_easings.append(self.here, try self.here.dupe(u8, text));
        }
        // 12. Composites, repeated; auto leaves the keyframe's unset.
        if (composites.items.len != 0) {
            for (merged.items, 0..) |*frame, i| frame.composite = composites.items[i % composites.items.len];
        }
        try self.frames.appendSlice(self.allocator, merged.items);
        merged.deinit(self.allocator);
        merged = .empty;
    }

    /// A keyframe's `offset`, which may be a place in a named range of a timeline.
    fn placeOf(self: *Builder, given: typedefs.DoubleOrCSSNumericValueOrTimelineRangeOffsetOrDOMString) engine.Error!ranges.Place {
        return ranges.placeFromScript(self.allocator, given);
    }

    fn placeAt(_: *Builder, frame: *Keyframe, place: ranges.Place) void {
        frame.offset = place.offset;
        frame.range = place.range;
    }

    /// `input` converted to the IDL type `T`: what it throws is left pending.
    fn convert(self: *Builder, comptime T: type, input: JSValue) engine.Error!engine.Converted(T) {
        return engine.convertFromJS(T, self.realm, input, self.allocator);
    }

    /// 6.6.3 "process a keyframe-like object" steps 3-8, allow lists false:
    /// the animation properties, read in code point order, each value parsed
    /// with its property's grammar and discarded when invalid (step 8.1).
    fn readProperties(self: *Builder, input: JSValue, frame: *Keyframe, comptime _: bool) engine.Error!void {
        // The names and the text of a value are here for this call: most
        // keyframes have two or three properties of a word each.
        var room: [512]u8 = undefined;
        var few: std.heap.BufferFirstAllocator = .init(&room, self.allocator);
        const here = few.allocator();
        const names = try self.animationProperties(input, here);
        defer freeNames(names, here);
        for (names) |entry| {
            const raw = try engine.getProperty(self.realm, input, entry.attribute);
            defer raw.release();
            const text = try engine.convertToDOMString(self.realm, raw.borrow(), here);
            defer here.free(text);
            const parsed = (try parsedProperty(self.allocator, entry.property, text)) orelse continue;
            errdefer parsed.deinit(self.allocator);
            try frame.properties.append(self.allocator, parsed);
        }
    }

    /// The same with allow lists true: each value a DOMString or a sequence
    /// of them, kept unparsed until each becomes a keyframe.
    fn readIndexedProperties(self: *Builder, input: JSValue, indexed: *Keyframe, lists: *std.ArrayListUnmanaged([][]u8)) engine.Error!void {
        const names = try self.animationProperties(input, self.allocator);
        defer freeNames(names, self.allocator);
        for (names) |entry| {
            const raw = try engine.getProperty(self.realm, input, entry.attribute);
            defer raw.release();
            var values: std.ArrayListUnmanaged([]u8) = .empty;
            errdefer {
                for (values.items) |text| self.allocator.free(text);
                values.deinit(self.allocator);
            }
            const held = try self.convert(typedefs.DOMStringOrSequenceOfDOMString, raw.borrow());
            defer held.release(self.allocator);
            switch (held.value) {
                .domstring => |one| try values.append(self.allocator, try self.allocator.dupe(u8, one.asSlice())),
                .domstring_sequence => |seq| for (seq) |one| try values.append(self.allocator, try self.allocator.dupe(u8, one.asSlice())),
            }
            const name = try self.allocator.dupe(u8, entry.property);
            errdefer self.allocator.free(name);
            const empty = try self.allocator.alloc(u8, 0);
            errdefer self.allocator.free(empty);
            try lists.ensureUnusedCapacity(self.allocator, 1);
            try indexed.properties.append(self.allocator, .{ .name = name, .value = empty });
            lists.appendAssumeCapacity(try values.toOwnedSlice(self.allocator));
        }
    }

    /// One of the names that a keyframe has: the attribute's, which is read from it, and the property's, behind it in one
    /// block of memory.
    const Name = struct {
        attribute: []u8,
        property: []const u8,

        fn make(allocator: Allocator, attribute: []const u8, property: []const u8) Allocator.Error!Name {
            const both = try allocator.alloc(u8, attribute.len + property.len);
            @memcpy(both[0..attribute.len], attribute);
            @memcpy(both[attribute.len..], property);
            return .{ .attribute = both[0..attribute.len], .property = both[attribute.len..] };
        }

        fn free(self: Name, allocator: Allocator) void {
            allocator.free(self.attribute.ptr[0 .. self.attribute.len + self.property.len]);
        }
    };

    /// Steps 3-6: the input's enumerable own names that are animatable
    /// properties' IDL names or custom property names, sorted by code point.
    /// OWNED by `allocator` (`freeNames`).
    fn animationProperties(self: *Builder, input: JSValue, allocator: Allocator) engine.Error![]Name {
        const keys = try engine.enumerableOwnPropertyKeys(self.realm, input, allocator);
        defer {
            for (keys) |key| allocator.free(key);
            allocator.free(keys);
        }
        var names: std.ArrayListUnmanaged(Name) = try .initCapacity(allocator, keys.len);
        errdefer {
            for (names.items) |name| name.free(allocator);
            names.deinit(allocator);
        }
        for (keys) |key| {
            var buffer: [64]u8 = undefined;
            const property = animationPropertyName(key, &buffer) orelse continue;
            names.appendAssumeCapacity(try .make(allocator, key, property));
        }
        sorting.stable(Name, names.items, {}, struct {
            fn lessThan(_: void, a: Name, b: Name) bool {
                return std.mem.lessThan(u8, a.attribute, b.attribute);
            }
        }.lessThan);
        return names.toOwnedSlice(allocator);
    }

    fn freeNames(names: []const Name, allocator: Allocator) void {
        for (names) |name| name.free(allocator);
        allocator.free(names);
    }
};

fn compositeFromEnum(value: enums.CompositeOperationOrAuto) CompositeOrAuto {
    return switch (value) {
        ._replace_ => .replace,
        ._add_ => .add,
        ._accumulate_ => .accumulate,
        ._auto_ => .auto,
    };
}

fn isNullish(realm: runtime.Context, value: JSValue) bool {
    const kind = engine.typeOf(realm, value);
    return kind == .null or kind == .undefined;
}

/// `property` with `value` parsed with its grammar (6.6.3 step 8.1); null when
/// the grammar rejects it. OWNED.
pub fn parsedProperty(allocator: Allocator, property: []const u8, value: []const u8) Allocator.Error!?Property {
    var memory: css.owned_room.Scratch(256) = .init();
    const scratch = memory.over(allocator);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(scratch);
    // Most are read at one look, as a script's write of a style is, and need no block of declarations.
    if (css.properties.lookup(property)) |known| if (known == .longhand) if (try css.plain_values.readIn(allocator, known.longhand, value)) |plain| {
        defer plain.release();
        try css.properties.serializeAssigned(known.longhand, .{ .value = plain }, &out, scratch);
        return try .of(allocator, property, out.items, .{ .value = plain });
    };
    var block = css.declarations.DeclarationBlock.init(allocator);
    defer block.deinit();
    if (!try block.setProperty(.{ .allocator = allocator }, property, value, "")) return null;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(allocator);
    try block.getPropertyValue(property, &text);
    return try .of(allocator, property, text.items, if (std.mem.eql(u8, text.items, value)) .text else .{ .written = value });
}

// ============================================================================
// 5.3.3 Calculating computed keyframes: a keyframe as a declaration block
// ============================================================================

/// The property-value pairs of `frame` as one declaration block, the input
/// of "compute a property value" (5.3.2) for each of them: the style engine
/// cascades it above every origin on the effect target and reads each
/// longhand's computed value back, so shorthands expand, logical longhands
/// map, var() substitutes and em resolves exactly as a declaration's would.
///
/// 5.3.3 step 2.2's conflict rules decide which pair sets a longhand two of
/// them reach. The block is built in an order where a LATER declaration wins
/// whenever the rules say it should: shorthands by descending longhand
/// count (rule 2), equal counts by IDL name descending (rule 4: the earlier
/// IDL name wins), then logical longhands, then physical ones (rules 1 and
/// 3) - a later declaration of a longhand replaces an earlier one in the
/// block, and between a logical and a physical declaration of one side the
/// cascade's last tie-break is declaration order. (Of a @keyframes rule that order is
/// the one in which the pairs stand: `Keyframe.in_order`; GitHub #2499.)
///
/// Every declaration is normal: a keyframe value never carries !important
/// (6.6.3 step 8.1 parsed it with the property's grammar, which rejects the
/// annotation; CSS Animations 1 4: important declarations in a keyframe are
/// ignored). `origin`: what a url() in a value is resolved against. OWNED by the caller.
fn declarationBlock(allocator: Allocator, frame: *const Keyframe, origin: ?Origin) Allocator.Error!css.declarations.DeclarationBlock {
    var block = css.declarations.DeclarationBlock.init(allocator);
    errdefer block.deinit();
    const order = try allocator.alloc(usize, frame.properties.items.len);
    defer allocator.free(order);
    for (order, 0..) |*slot, i| slot.* = i;
    if (!frame.in_order) sorting.stable(usize, order, frame, conflictOrderLessThan);
    for (order) |index| {
        const property = frame.properties.items[index];
        // (What names a resource is read again, against the URL that it is of.)
        if (property.exact == .value and !resource_loading.mayHaveResources(property.value)) if (css.properties.lookup(property.name)) |known| if (known == .longhand) {
            _ = block.setValidatedProperty(known, &.{.{ .longhand = known.longhand, .value = .{ .value = property.exact.value } }}) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Invalid => invariant.fail(@src(), "a keyframe's value was parsed as one of its property"),
            };
            continue;
        };
        const text = if (property.exact == .written) property.exact.written else property.value;
        var context: resource_loading.ParseContext = if (origin) |known| try known.context(allocator, text) else .{ .parse = .{ .allocator = allocator } };
        defer context.deinit();
        _ = try block.setProperty(context.options(), property.name, text, "");
    }
    return block;
}

/// Lower ranks are declared first, so higher ranks win (see declarationBlock).
fn conflictRank(name: []const u8) struct { group: u2, longhands: usize } {
    if (isCustomPropertyName(name)) return .{ .group = 0, .longhands = 0 };
    const property = css.properties.lookup(name) orelse return .{ .group = 0, .longhands = 0 };
    return switch (property) {
        .shorthand => |s| .{ .group = 1, .longhands = s.longhands().len },
        .longhand => |l| .{ .group = if (l.logical() != null) 2 else 3, .longhands = 1 },
    };
}

fn conflictOrderLessThan(frame: *const Keyframe, a: usize, b: usize) bool {
    const name_a = frame.properties.items[a].name;
    const name_b = frame.properties.items[b].name;
    const rank_a = conflictRank(name_a);
    const rank_b = conflictRank(name_b);
    if (rank_a.group != rank_b.group) return rank_a.group < rank_b.group;
    if (rank_a.group != 1) return false;
    // Rule 2: more longhands first, so the shorthand with fewer wins.
    if (rank_a.longhands != rank_b.longhands) return rank_a.longhands > rank_b.longhands;
    // Rule 4: the IDL name sorting earlier wins, so it goes later.
    var buffer_a: [64]u8 = undefined;
    var buffer_b: [64]u8 = undefined;
    const idl_a = idlAttributeName(name_a, &buffer_a) orelse name_a;
    const idl_b = idlAttributeName(name_b, &buffer_b) orelse name_b;
    return std.mem.order(u8, idl_a, idl_b) == .gt;
}

// ============================================================================
// getKeyframes()
// ============================================================================

/// The objects getKeyframes() returns (6.6, steps 3-4), as a new Array of
/// `realm`. OWNED.
pub fn toObjects(realm: runtime.Context, allocator: Allocator, list: *const List) !engine.Owned {
    var objects: std.ArrayListUnmanaged(engine.Owned) = .empty;
    defer {
        for (objects.items) |object| object.release();
        objects.deinit(allocator);
    }
    var texts: std.ArrayListUnmanaged([]u8) = .empty;
    defer {
        for (texts.items) |text| allocator.free(text);
        texts.deinit(allocator);
    }
    for (list.frames.items) |*frame| {
        var members: std.ArrayListUnmanaged(runtime.DictionaryMember) = .empty;
        defer members.deinit(allocator);
        var easing_text: std.ArrayList(u8) = .empty;
        defer easing_text.deinit(allocator);
        try frame.easing.serialize(&easing_text, allocator);
        const composite_name: []const u8 = switch (frame.composite) {
            .replace => "replace",
            .add => "add",
            .accumulate => "accumulate",
            .auto => "auto",
        };
        // (Web Animations 2 4.10.2: a TimelineRangeOffset for one at a place in a named range.)
        var place: ?engine.Owned = null;
        defer if (place) |object| object.release();
        if (frame.range) |range| {
            const percentage = try interfaces.CSSUnitValue.call_constructor(realm, range.percentage, "percent");
            const held = try engine.retainValue(realm, .fromInstance(percentage));
            defer held.release();
            place = try engine.createDictionaryObject(realm, &.{ .{ .name = "rangeName", .value = JSValue.fromStringRef(range.name.name()) }, .{ .name = "offset", .value = held.borrow() } });
        }
        try members.append(allocator, .{ .name = "offset", .value = if (place) |object| object.borrow() else if (frame.offset) |o| .{ .number = o } else .null });
        try members.append(allocator, .{ .name = "computedOffset", .value = .{ .number = frame.computed_offset } });
        try members.append(allocator, .{ .name = "easing", .value = JSValue.fromStringRef(easing_text.items) });
        try members.append(allocator, .{ .name = "composite", .value = JSValue.fromStringRef(composite_name) });
        for (frame.properties.items) |property| {
            var buffer: [64]u8 = undefined;
            const attribute = idlAttributeName(property.name, &buffer) orelse continue;
            const name = try allocator.dupe(u8, attribute);
            try texts.append(allocator, name);
            try members.append(allocator, .{ .name = name, .value = JSValue.fromStringRef(property.value) });
        }
        const object = try engine.createDictionaryObject(realm, members.items);
        try objects.append(allocator, object);
    }
    const values = try allocator.alloc(JSValue, objects.items.len);
    defer allocator.free(values);
    for (objects.items, values) |object, *value| value.* = object.borrow();
    return engine.createSequenceOfValues(realm, values);
}

test "property names map between IDL attributes and CSS properties (6.6.2)" {
    var buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings("background-color", animationPropertyName("backgroundColor", &buffer).?);
    try std.testing.expect(animationPropertyName("background-color", &buffer) == null);
    try std.testing.expectEqualStrings("float", animationPropertyName("cssFloat", &buffer).?);
    try std.testing.expect(animationPropertyName("float", &buffer) == null);
    try std.testing.expectEqualStrings("--x", animationPropertyName("--x", &buffer).?);
    try std.testing.expect(animationPropertyName("animationName", &buffer) == null);
    try std.testing.expect(animationPropertyName("transitionDuration", &buffer) == null);
    try std.testing.expect(animationPropertyName("display", &buffer) != null);
    try std.testing.expect(animationPropertyName("notAProperty", &buffer) == null);
    try std.testing.expectEqualStrings("marginLeft", idlAttributeName("margin-left", &buffer).?);
    try std.testing.expectEqualStrings("cssOffset", idlAttributeName("offset", &buffer).?);
}

test "missing offsets are spaced between their neighbours (5.3.3)" {
    var frames = [_]Keyframe{ .{}, .{ .offset = 0.5 }, .{}, .{}, .{} };
    computeMissingOffsets(&frames);
    try std.testing.expectEqual(@as(f64, 0), frames[0].computed_offset);
    try std.testing.expectEqual(@as(f64, 0.5), frames[1].computed_offset);
    try std.testing.expectApproxEqAbs(@as(f64, 2.0 / 3.0), frames[2].computed_offset, 1e-12);
    try std.testing.expectEqual(@as(f64, 1), frames[4].computed_offset);
    var single = [_]Keyframe{.{}};
    computeMissingOffsets(&single);
    try std.testing.expectEqual(@as(f64, 1), single[0].computed_offset);
    // Those at a place in a named range are not counted.
    const range: RangePlace = .{ .name = .cover, .percentage = 0 };
    var named = [_]Keyframe{ .{}, .{ .range = range }, .{}, .{ .range = range }, .{} };
    computeMissingOffsets(&named);
    for ([_]usize{ 0, 2, 4 }, [_]f64{ 0, 0.5, 1 }) |i, offset| try std.testing.expectEqual(offset, named[i].computed_offset);
    try std.testing.expect(std.math.isNan(named[1].computed_offset));
}
