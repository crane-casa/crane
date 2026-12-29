//! CSS Animations 1/2 and Transitions 1/2 value lists, plus scroll attachment ranges, and those that name a timeline, say its axis and its inset, and how far its
//! name goes (Scroll-driven Animations 1).
//! Stores declarations and computes their values; it does not run animations.
//! Q69: CSSWG #6946/issuecomment-1233190360 makes timeline/ranges reset-only
//! in animation. Composition is independent of that shorthand.
const std = @import("std");
const invariant = @import("invariant");
const properties = @import("properties.zig");
const values = @import("style_values.zig");
const math = @import("math_values.zig");
const tokens = @import("tokenizer.zig");
const names = @import("keyframe_values.zig");
const Number = @import("numeric_values.zig").Number;
const Easing = @import("easing_values.zig").Easing;
const owned_room = @import("owned_room.zig");
const Allocator = std.mem.Allocator;
const Stream = properties.Stream;
const Longhand = properties.Longhand;
const Value = values.Value;
const Error = Allocator.Error || error{Invalid};
const TreeScopeRef = @FieldType(@import("cascade.zig").Source, "tree_scope");

pub const Range = struct { name: ?names.Range = null, offset: Number };

/// `<'view-timeline-inset'>`: how far from the start and the end of what a scroll container shows a box is in view. Null is `auto`.
pub const Insets = struct {
    sides: [2]?Number = .{ null, null },

    pub fn release(self: Insets) void {
        for (self.sides) |n| if (n) |number| number.unref();
    }
    pub fn ref(self: Insets) void {
        for (self.sides) |n| if (n) |number| number.ref();
    }
    pub fn eql(a: Insets, b: Insets) bool {
        for (a.sides, b.sides) |x, y| if (!sameSide(x, y)) return false;
        return true;
    }
    fn sameSide(a: ?Number, b: ?Number) bool {
        if ((a == null) != (b == null)) return false;
        return if (a) |n| n.eql(b.?) else true;
    }
    fn isAuto(self: Insets) bool {
        return self.sides[0] == null and self.sides[1] == null;
    }
    /// The second one is the first where it is left out. Null where there is none.
    fn consume(options: properties.ParseOptions, stream: *Stream) Error!?Insets {
        var out: Insets = .{};
        errdefer out.release();
        if (!ident(stream, "auto")) out.sides[0] = try consumeLength(options, stream) orelse return null;
        if (ident(stream, "auto")) return out;
        out.sides[1] = try consumeLength(options, stream) orelse {
            out.sides[1] = out.sides[0];
            if (out.sides[1]) |n| n.ref();
            return out;
        };
        return out;
    }
    fn consumeLength(options: properties.ParseOptions, stream: *Stream) Allocator.Error!?Number {
        return Number.consume(options, stream, .{ .kind = .length_percentage }, true);
    }
    pub fn compute(self: Insets, allocator: Allocator, context: math.Context) Allocator.Error!Insets {
        var out: Insets = .{};
        errdefer out.release();
        for (&out.sides, self.sides) |*to, side| if (side) |number| {
            to.* = try number.compute(allocator, context);
        };
        return out;
    }
    fn computesToItself(self: Insets, allocator: Allocator, context: math.Context) bool {
        for (self.sides) |side| if (side) |number| if (!literalComputesToItself(number, allocator, context)) return false;
        return true;
    }
    fn serialize(self: Insets, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
        if (self.sides[0]) |n| try n.serialize(out, allocator) else try out.appendSlice(allocator, "auto");
        if (sameSide(self.sides[0], self.sides[1])) return;
        try out.append(allocator, ' ');
        if (self.sides[1]) |n| try n.serialize(out, allocator) else try out.appendSlice(allocator, "auto");
    }
    /// Whether one of the two is asked something that is not known yet, or changes from one element to another.
    fn asks(self: Insets, comptime what: enum { metrics, tree_counts, random_base }) bool {
        for (self.sides) |side| if (side) |number| if (switch (what) {
            .metrics => number.needsUnavailableMetrics(true),
            .tree_counts => number.needsTreeCounts(),
            .random_base => number.needsRandomBase(),
        }) return true;
        return false;
    }
};

pub const Axis = enum { block, @"inline", x, y };

pub const Timeline = struct {
    kind: enum { scroll, view },
    axis: Axis = .block,
    scroller: enum { nearest, root, self } = .nearest,
    insets: Insets = .{},

    pub fn eql(a: Timeline, b: Timeline) bool {
        return a.kind == b.kind and a.axis == b.axis and a.scroller == b.scroller and a.insets.eql(b.insets);
    }
    fn serialize(self: Timeline, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
        try out.appendSlice(allocator, if (self.kind == .scroll) "scroll(" else "view(");
        var wrote = false;
        if (self.scroller != .nearest) {
            try out.appendSlice(allocator, @tagName(self.scroller));
            wrote = true;
        }
        if (self.axis != .block) {
            if (wrote) try out.append(allocator, ' ');
            try out.appendSlice(allocator, @tagName(self.axis));
            wrote = true;
        }
        if (!self.insets.isAuto()) {
            if (wrote) try out.append(allocator, ' ');
            try self.insets.serialize(out, allocator);
        }
        try out.append(allocator, ')');
    }
};

pub const Item = union(enum) {
    keyword: values.Keyword,
    number: Number,
    name: []const u8,
    easing: *Easing,
    range: Range,
    timeline: Timeline,
    /// No two that are `auto`: that is a keyword.
    insets: Insets,

    /// A native Typed OM list borrows existing items. Strings become owned
    /// copies; immutable numeric/easing subtrees keep their normal references.
    fn clone(self: Item, allocator: Allocator) Allocator.Error!Item {
        var result = self;
        switch (self) {
            .keyword => {},
            .name => |name| result.name = try allocator.dupe(u8, name),
            .number => |number| number.ref(),
            .easing => |easing| easing.ref(),
            .range => |range| range.offset.ref(),
            .timeline => |timeline| timeline.insets.ref(),
            .insets => |insets| insets.ref(),
        }
        return result;
    }

    fn release(self: Item, allocator: Allocator) void {
        switch (self) {
            .keyword => {},
            .number => |n| n.unref(),
            .name => |name| allocator.free(name),
            .easing => |e| e.unref(),
            .range => |r| r.offset.unref(),
            .timeline => |t| t.insets.release(),
            .insets => |insets| insets.release(),
        }
    }
    fn eql(a: Item, b: Item) bool {
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
        return switch (a) {
            .keyword => |k| k == b.keyword,
            .number => |n| n.eql(b.number),
            .name => |n| std.mem.eql(u8, n, b.name),
            .easing => |e| e.eql(b.easing),
            .range => |r| r.name == b.range.name and r.offset.eql(b.range.offset),
            .timeline => |t| t.eql(b.timeline),
            .insets => |insets| insets.eql(b.insets),
        };
    }
    fn compute(self: Item, allocator: Allocator, context: math.Context) Allocator.Error!Item {
        return switch (self) {
            .keyword => self,
            .name => |n| .{ .name = try allocator.dupe(u8, n) },
            .number => |n| .{ .number = try n.compute(allocator, context) },
            .easing => |e| .{ .easing = try e.compute(allocator, context) },
            .range => |r| .{ .range = .{ .name = r.name, .offset = try r.offset.compute(allocator, context) } },
            .timeline => |t| blk: {
                var result = t;
                result.insets = try t.insets.compute(allocator, context);
                break :blk .{ .timeline = result };
            },
            .insets => |insets| .{ .insets = try insets.compute(allocator, context) },
        };
    }
    /// Whether `compute` gives back a value no reader can tell from this
    /// item: a keyword, a name (compute copies the same text), a keyword
    /// easing (Easing.compute returns it itself), and a literal whose
    /// computed number has the same unit and the same bits. A calculation or
    /// any other easing computes to a new object.
    fn computesToItself(self: Item, allocator: Allocator, context: math.Context) bool {
        return switch (self) {
            .keyword, .name => true,
            .number => |n| literalComputesToItself(n, allocator, context),
            .easing => |e| e.kind == .keyword,
            .range => |r| literalComputesToItself(r.offset, allocator, context),
            .timeline => |t| t.insets.computesToItself(allocator, context),
            .insets => |insets| insets.computesToItself(allocator, context),
        };
    }
    pub fn serialize(self: Item, l: Longhand, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
        switch (self) {
            .keyword => |k| try out.appendSlice(allocator, k.name()),
            .number => |n| try n.serialize(out, allocator),
            .name => |name| try names.serializeName(name, out, allocator),
            .easing => |e| try e.serialize(out, allocator),
            .timeline => |t| try t.serialize(out, allocator),
            .insets => |insets| try insets.serialize(out, allocator),
            .range => |r| {
                if (r.name) |name| {
                    try out.appendSlice(allocator, name.name());
                    if (defaultOffset(r.offset, l == .animation_range_end)) return;
                    try out.append(allocator, ' ');
                }
                try r.offset.serialize(out, allocator);
            },
        }
    }
    fn needsUnavailableMetrics(self: Item) bool {
        return switch (self) {
            .number => |n| n.needsUnavailableMetrics(false),
            .range => |r| r.offset.needsUnavailableMetrics(true),
            .easing => |e| e.needsUnavailableMetrics(),
            .timeline => |t| t.insets.asks(.metrics),
            .insets => |insets| insets.asks(.metrics),
            .keyword, .name => false,
        };
    }
    fn needsTreeCounts(self: Item) bool {
        return switch (self) {
            .number => |n| n.needsTreeCounts(),
            .range => |r| r.offset.needsTreeCounts(),
            .easing => |e| e.needsTreeCounts(),
            .timeline => |t| t.insets.asks(.tree_counts),
            .insets => |insets| insets.asks(.tree_counts),
            .keyword, .name => false,
        };
    }

    fn needsRandomBase(self: Item) bool {
        return switch (self) {
            .number => |n| n.needsRandomBase(),
            .range => |r| r.offset.needsRandomBase(),
            .easing => |e| e.needsRandomBase(),
            .timeline => |t| t.insets.asks(.random_base),
            .insets => |insets| insets.asks(.random_base),
            .keyword, .name => false,
        };
    }
    fn isKeyword(self: Item, keyword: values.Keyword) bool {
        return self == .keyword and self.keyword == keyword;
    }
};

pub const List = struct {
    allocator: Allocator,
    refs: std.atomic.Value(usize) = std.atomic.Value(usize).init(1),
    property: Longhand,
    /// The first item stands in place: most lists have one.
    items: std.ArrayList(Item) = .empty,
    first: [1]Item = undefined,
    /// CSS Scoping 1 tree-scoped references: a computed animation-name keeps
    /// the tree scope of the declaration that won the cascade (the cascade's
    /// computeValue sets it), so its @keyframes are looked up from the tree
    /// of the sheet that declared it - Blink's ScopedCSSName, WebKit's
    /// nameStyleScopeOrdinal, font-family's named families here. 0 is the
    /// document scope. Serialization ignores it; equality keeps it.
    tree_scope: TreeScopeRef = .{},
    /// Its one item is a name that is not its own: a property's, one of
    /// `properties.nameOf`, which nobody frees.
    known: bool = false,

    fn create(allocator: Allocator, property: Longhand) Allocator.Error!*List {
        const self = try owned_room.create(List, allocator);
        self.* = .{ .allocator = allocator, .property = property };
        self.items = .initBuffer(&self.first);
        return self;
    }

    /// The list of one property's name, one of `properties.nameOf`.
    fn ofKnown(allocator: Allocator, name: []const u8) Allocator.Error!*List {
        const self = try create(allocator, .transition_property);
        self.items.appendAssumeCapacity(.{ .name = name });
        self.known = true;
        return self;
    }
    pub fn ref(self: *List) void {
        _ = self.refs.fetchAdd(1, .monotonic);
    }
    pub fn unref(self: *List) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        if (!self.known) for (self.items.items) |item| item.release(self.allocator);
        if (!self.inPlace()) self.items.deinit(self.allocator);
        self.allocator.destroy(self);
    }
    fn inPlace(self: *const List) bool {
        return self.items.items.ptr == &self.first;
    }
    fn append(self: *List, item: Item) Allocator.Error!void {
        errdefer item.release(self.allocator);
        if (self.items.items.len == self.items.capacity and self.inPlace()) {
            var more: std.ArrayList(Item) = try .initCapacity(self.allocator, 4);
            more.appendSliceAssumeCapacity(self.items.items);
            self.items = more;
        }
        try self.items.append(self.allocator, item);
    }
    /// Typed OM §3 set/append: concatenate BORROWED, grammar-validated values
    /// for this longhand. This cold entry does not parse or compute anything.
    pub fn concat(allocator: Allocator, longhand: Longhand, inputs: []const Value) Allocator.Error!?*List {
        const result = try create(allocator, longhand);
        var success = false;
        defer if (!success) result.unref();
        for (inputs) |input| {
            if (input == .animation_list and input.animation_list.property != longhand) return null;
            if (input != .animation_list and input != .keyword and input != .number) return null;
            for (0..valueCount(input)) |index| try result.append(try valueItem(longhand, input, index).clone(allocator));
        }
        if (result.items.items.len == 0 or (longhand == .transition_property and !result.validTransitionProperties())) return null;
        success = true;
        return result;
    }

    /// Q70: clone an immutable native component range for a reified value.
    /// Invalid ranges return null; an empty valid range is an empty List.
    /// Only Typed OM calls this entry; existing parser/compute paths do not.
    pub fn slice(self: *const List, allocator: Allocator, begin: usize, end: usize) Allocator.Error!?*List {
        if (begin > end or end > self.items.items.len) return null;
        const result = try create(allocator, self.property);
        errdefer result.unref();
        for (self.items.items[begin..end]) |item| try result.append(try item.clone(allocator));
        return result;
    }

    pub fn eql(a: *const List, b: *const List) bool {
        if (a == b) return true;
        if (a.property != b.property or a.items.items.len != b.items.items.len) return false;
        if (a.tree_scope.serial != b.tree_scope.serial) return false;
        for (a.items.items, b.items.items) |x, y| if (!x.eql(y)) return false;
        return true;
    }
    pub fn needsUnavailableMetrics(self: *const List) bool {
        for (self.items.items) |item| if (item.needsUnavailableMetrics()) return true;
        return false;
    }
    pub fn needsTreeCounts(self: *const List) bool {
        for (self.items.items) |item| if (item.needsTreeCounts()) return true;
        return false;
    }

    pub fn needsRandomBase(self: *const List) bool {
        for (self.items.items) |item| if (item.needsRandomBase()) return true;
        return false;
    }
    pub fn consume(options: properties.ParseOptions, l: Longhand, stream: *Stream) Allocator.Error!?Value {
        const only = try consumeItem(options, l, stream) orelse return null;
        if (stream.peek().token_type != .comma) return try valueOf(options.allocator, l, only);
        const self = create(options.allocator, l) catch |err| {
            only.release(options.allocator);
            return err;
        };
        var success = false;
        defer if (!success) self.unref();
        try self.append(only);
        while (stream.peek().token_type == .comma) {
            _ = stream.next();
            try self.append(try consumeItem(options, l, stream) orelse return null);
        }
        // Transitions 1 §2.1: none is the entire property list; and of the names of a scope, none and all.
        if (l == .transition_property and !self.validTransitionProperties()) return null;
        if (l == .timeline_scope and !self.namesAlone()) return null;
        success = true;
        return .{ .animation_list = self };
    }
    /// The value of a list of one item, which it takes: the item itself, as an
    /// initial value is kept (`valueItem`), when that says all there is to say of
    /// it, and no list.
    fn valueOf(allocator: Allocator, l: Longhand, item: Item) Allocator.Error!Value {
        switch (item) {
            .keyword => |k| return Value.kw(k),
            .number => |n| if (scalarOf(l, n)) |scalar| return .{ .number = scalar },
            else => {},
        }
        const self = create(allocator, l) catch |err| {
            item.release(allocator);
            return err;
        };
        self.items.appendAssumeCapacity(item);
        return .{ .animation_list = self };
    }
    fn validTransitionProperties(self: *const List) bool {
        if (self.items.items.len <= 1) return true;
        for (self.items.items) |item| if (item.isKeyword(.none)) return false;
        return true;
    }
    fn namesAlone(self: *const List) bool {
        for (self.items.items) |item| if (item != .name) return false;
        return true;
    }
    /// The computed list: each item computes on its own (Animations 1 and
    /// Transitions 1 "Computed value: list, each item ..."). `tree_scope`
    /// is the tree scope the computed list carries - animation-name's
    /// declaration's (CSS Scoping 1 tree-scoped references), the document
    /// scope for every other list.
    ///
    /// When every item computes to itself (keywords, names, keyword easings,
    /// literals already in their canonical unit) and the scope is this
    /// list's, the computed list IS this list, one more reference: nothing a
    /// reader can see differs, and siblings matched by one declaration hold
    /// one list (lane style1 b2), as Easing.compute keeps a keyword easing and
    /// grid Line.compute an integer line. (Blink's CSSTransitionData and
    /// WebKit's AnimationList are built per style on a cascade and shared
    /// between elements through their matched-properties caches; Crane's
    /// lists are refcounted values, so an unchanged one is shared at
    /// compute time as well.) A list is never written
    /// after it is made: one declaration block can be matched from two trees
    /// (a constructed sheet adopted by the document and a shadow root), so a
    /// scope other than this list's makes a new list.
    pub fn compute(self: *List, allocator: Allocator, context: math.Context, tree_scope: TreeScopeRef) Allocator.Error!*List {
        if (self.tree_scope.serial == tree_scope.serial and self.computesToItself(allocator, context)) {
            self.ref();
            return self;
        }
        const result = try create(allocator, self.property);
        errdefer result.unref();
        result.tree_scope = tree_scope;
        for (self.items.items) |item| try result.append(try item.compute(allocator, context));
        return result;
    }

    fn computesToItself(self: *const List, allocator: Allocator, context: math.Context) bool {
        for (self.items.items) |item| if (!item.computesToItself(allocator, context)) return false;
        return true;
    }
    pub fn serialize(self: *const List, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
        for (self.items.items, 0..) |item, i| {
            if (i > 0) try out.appendSlice(allocator, ", ");
            try item.serialize(self.property, out, allocator);
        }
    }
};

/// What `n` is as a plain number of `l` (`valueItem`): seconds of a time
/// property, a count. Null for one that says more, a unit or a calculation, and
/// for one that computes to another number.
fn scalarOf(l: Longhand, n: Number) ?f64 {
    if (n != .literal or !std.math.isFinite(n.literal.value) or (n.literal.value == 0 and std.math.signbit(n.literal.value))) return null;
    const unit: math.Unit = if (isTimeProperty(l)) .s else if (l == .animation_iteration_count) .number else return null;
    return if (n.literal.unit == unit) n.literal.value else null;
}

/// A literal computes without allocating (Number.compute resolves it
/// against the context, then normalizes NaN, the range and -0); it is
/// unchanged when the result's unit and bits are the literal's.
fn literalComputesToItself(n: Number, allocator: Allocator, context: math.Context) bool {
    if (n != .literal) return false;
    const result = n.compute(allocator, context) catch return false;
    if (result != .literal) return false;
    return result.literal.unit == n.literal.unit and
        @as(u64, @bitCast(result.literal.value)) == @as(u64, @bitCast(n.literal.value));
}

fn defaultOffset(n: Number, end: bool) bool {
    // Calculations remain calculations at specified time, even calc(0%).
    return n == .literal and n.literal.unit == .percent and n.literal.value == (if (end) @as(f64, 100) else 0);
}
fn ident(stream: *Stream, text: []const u8) bool {
    const t = stream.peek();
    if (t.token_type != .ident or !tokens.nameEql(t.value, text)) return false;
    _ = stream.next();
    return true;
}
fn consumeNumber(options: properties.ParseOptions, stream: *Stream, grammar: math.Grammar, zero: bool) Allocator.Error!?Item {
    return .{ .number = try Number.consume(options, stream, grammar, zero) orelse return null };
}
fn consumeItem(options: properties.ParseOptions, l: Longhand, stream: *Stream) Allocator.Error!?Item {
    const start = stream.*;
    const result = try parseItem(options, l, stream);
    if (result == null) stream.* = start;
    return result;
}
fn parseItem(options: properties.ParseOptions, l: Longhand, stream: *Stream) Allocator.Error!?Item {
    const keywords: []const values.Keyword = switch (l) {
        .animation_duration, .animation_timeline => &.{.auto},
        .animation_name, .animation_fill_mode => &.{.none},
        .animation_iteration_count => &.{.infinite},
        .animation_range_start, .animation_range_end => &.{.normal},
        .transition_property => &.{ .all, .none },
        .transition_behavior => &.{ .normal, .allow_discrete },
        .animation_direction => &.{ .normal, .reverse, .alternate, .alternate_reverse },
        .animation_play_state => &.{ .running, .paused },
        .animation_composition => &.{ .replace, .add, .accumulate },
        .scroll_timeline_name, .view_timeline_name => &.{.none},
        .timeline_scope => &.{ .none, .all },
        .scroll_timeline_axis, .view_timeline_axis => &.{ .block, .@"inline", .x, .y },
        else => &.{},
    };
    for (keywords) |keyword| if (ident(stream, keyword.name())) return .{ .keyword = keyword };
    switch (l) {
        .animation_duration, .transition_duration => return consumeNumber(options, stream, .{ .kind = .time, .minimum = 0 }, false),
        .animation_delay, .transition_delay => return consumeNumber(options, stream, .{ .kind = .time }, false),
        .animation_iteration_count => return consumeNumber(options, stream, .{ .kind = .number, .minimum = 0 }, false),
        .animation_timing_function, .transition_timing_function => {
            // The initial value, as `initialItem` gives it.
            if (ident(stream, "ease")) return .{ .keyword = .ease };
            return .{ .easing = try Easing.consume(options, stream) orelse return null };
        },
        .transition_property => {
            if (stream.peek().token_type != .ident) return null;
            const name = try names.consumeName(options.allocator, stream) orelse return null;
            // Transitions 1 §2.1 / Blink ConsumeTransitionProperty: known
            // property names are ASCII-insensitive; unknown identifiers keep
            // their case. Preserve a recognized legacy alias's own spelling.
            if (properties.lookup(name) != null) for (name) |*c| {
                c.* = std.ascii.toLower(c.*);
            };
            return .{ .name = name };
        },
        .animation_name => return .{ .name = try names.consumeName(options.allocator, stream) orelse return null },
        .animation_fill_mode => {
            for ([_]values.Keyword{ .forwards, .backwards, .both }) |k| if (ident(stream, k.name())) return .{ .keyword = k };
            return null;
        },
        .animation_range_start, .animation_range_end => {
            const range = names.Range.parse(stream.peek());
            if (range != null) _ = stream.next();
            const offset = try Number.consume(options, stream, .{ .kind = .length_percentage }, true) orelse
                if (range != null) Number.percent(if (l == .animation_range_end) 100 else 0) else return null;
            return .{ .range = .{ .name = range, .offset = offset } };
        },
        .animation_timeline => {
            if (ident(stream, "none")) return .{ .keyword = .none };
            if (stream.peek().token_type == .ident) return consumeDashedName(options.allocator, stream);
            return parseTimeline(options, stream) catch |err| switch (err) {
                error.Invalid => null,
                error.OutOfMemory => error.OutOfMemory,
            };
        },
        .scroll_timeline_name, .view_timeline_name, .timeline_scope => return consumeDashedName(options.allocator, stream),
        .view_timeline_inset => {
            const insets = Insets.consume(options, stream) catch |err| switch (err) {
                error.Invalid => return null,
                error.OutOfMemory => return error.OutOfMemory,
            } orelse return null;
            return if (insets.isAuto()) .{ .keyword = .auto } else .{ .insets = insets };
        },
        else => return null,
    }
}

/// A <dashed-ident>, which every name of a timeline is.
fn consumeDashedName(allocator: Allocator, stream: *Stream) Allocator.Error!?Item {
    const t = stream.next();
    if (t.token_type != .ident) return null;
    const name = try tokens.decode(allocator, t.value);
    if (name.len <= 2 or !std.mem.startsWith(u8, name, "--")) {
        allocator.free(name);
        return null;
    }
    return .{ .name = name };
}

/// Scroll Animations 1 §§2.2.1,3.3.1,3.4.3: unordered components,
/// with an inseparable one/two-value inset group and per-grammar order.
fn parseTimeline(options: properties.ParseOptions, stream: *Stream) Error!Item {
    const function = stream.next();
    if (function.token_type != .function) return error.Invalid;
    var result = Timeline{ .kind = if (tokens.nameEql(function.value, "scroll")) .scroll else if (tokens.nameEql(function.value, "view")) .view else return error.Invalid };
    errdefer result.insets.release();
    if (stream.next().token_type != .left_paren) return error.Invalid;
    var axis = false;
    var scroller = false;
    var inset = false;
    while (stream.peek().token_type != .right_paren and !stream.atEnd()) {
        const t = stream.peek();
        var matched = false;
        if (!axis and t.token_type == .ident) {
            inline for (@typeInfo(@TypeOf(result.axis)).@"enum".field_names, @typeInfo(@TypeOf(result.axis)).@"enum".field_values) |field_name, field_value| {
                if (tokens.nameEql(t.value, field_name)) {
                    result.axis = @fromBackingInt(@intCast(field_value));
                    axis = true;
                    matched = true;
                }
            }
        }
        if (matched) {
            _ = stream.next();
            continue;
        }
        if (result.kind == .scroll and !scroller and t.token_type == .ident) {
            inline for (@typeInfo(@TypeOf(result.scroller)).@"enum".field_names, @typeInfo(@TypeOf(result.scroller)).@"enum".field_values) |field_name, field_value| {
                if (tokens.nameEql(t.value, field_name)) {
                    result.scroller = @fromBackingInt(@intCast(field_value));
                    scroller = true;
                    matched = true;
                }
            }
        }
        if (matched) {
            _ = stream.next();
            continue;
        }
        if (result.kind != .view or inset) return error.Invalid;
        inset = true;
        result.insets = try Insets.consume(options, stream) orelse return error.Invalid;
    }
    _ = stream.next();
    return .{ .timeline = result };
}

fn isTimeProperty(l: Longhand) bool {
    return l == .animation_delay or l == .transition_duration or l == .transition_delay;
}
fn initialItem(l: Longhand) Item {
    const v = l.info().initial;
    return switch (v) {
        .keyword => |k| .{ .keyword = k },
        .number => |n| .{ .number = if (isTimeProperty(l)) .{ .literal = .{ .value = n, .unit = .s } } else Number.scalar(n) },
        else => invariant.fail(@src(), "an animation longhand's initial value is a keyword or a number"),
    };
}
fn valueCount(v: Value) usize {
    return if (v == .animation_list) v.animation_list.items.items.len else 1;
}
fn valueItem(l: Longhand, v: Value, index: usize) Item {
    return switch (v) {
        .animation_list => |list| list.items.items[index],
        .keyword => |k| .{ .keyword = k },
        .number => |n| .{ .number = if (isTimeProperty(l)) .{ .literal = .{ .value = n, .unit = .s } } else Number.scalar(n) },
        else => invariant.fail(@src(), "an animation longhand's value is a list, a keyword or a number"),
    };
}
/// What a value list of `l` has for the animation, or the timeline, `index` of its list: shorter ones begin again (CSS Values 4, "coordinating list-valued properties"). Null for a value that is
/// no list.
pub fn itemAt(l: Longhand, v: Value, index: usize) ?Item {
    return switch (v) {
        .animation_list => |list| if (list.items.items.len == 0) null else list.items.items[index % list.items.items.len],
        .keyword, .number => valueItem(l, v, 0),
        else => null,
    };
}
fn omittedEnd(start: Item) Item {
    if (start == .range and start.range.name != null) return .{ .range = .{ .name = start.range.name, .offset = Number.percent(100) } };
    return .{ .keyword = .normal };
}

/// Animations 1 §4.9: take each token as another component before name.
/// Both time positions are ordered; other components are unordered.
pub fn consumeShorthand(options: properties.ParseOptions, shorthand: properties.Shorthand, stream: *Stream, out: *std.ArrayList(properties.Assignment)) Allocator.Error!bool {
    if (shorthand == .transition) return consumeTransition(options, stream, out);
    if (shorthand == .scroll_timeline or shorthand == .view_timeline) return consumeNamed(options, shorthand.longhands(), stream, out);
    const longhands = shorthand.longhands();
    const count: usize = if (shorthand == .animation) 8 else 2;
    var fields: Fields(8) = .{ .longhands = longhands[0..count] };
    defer fields.deinit();
    while (true) {
        var items: [8]?Item = @splat(null);
        defer for (items) |item| if (item) |owned| owned.release(options.allocator);
        if (shorthand == .animation_range) {
            items[0] = try consumeItem(options, longhands[0], stream) orelse return false;
            items[1] = try consumeItem(options, longhands[1], stream) orelse omittedEnd(items[0].?);
        } else {
            var consumed: usize = 0;
            while (!stream.atEnd() and stream.peek().token_type != .comma) {
                var found = false;
                const word = stream.peek().token_type == .ident;
                for (longhands[0..count], 0..) |l, i| {
                    if (items[i] != null or (i == 2 and items[0] == null)) continue;
                    // No word is a time (a duration's `auto` is).
                    if (word and i == 2) continue;
                    if (try consumeItem(options, l, stream)) |item| {
                        items[i] = item;
                        found = true;
                        consumed += 1;
                        break;
                    }
                }
                if (!found) return false;
            }
            if (consumed == 0) return false;
        }
        const last = stream.atEnd();
        try fields.append(options.allocator, items[0..count], last);
        if (last) break;
        if (stream.next().token_type != .comma) return false;
    }
    try out.ensureUnusedCapacity(options.allocator, longhands.len);
    fields.give(out);
    // Q69: reset each field once, independent of the number of animations.
    for (longhands[count..]) |l| out.appendAssumeCapacity(.{ .longhand = l, .value = .{ .value = l.info().initial } });
    return true;
}

pub fn serializeDurationResolved(duration: Value, timeline: Value, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
    const automatic = valueCount(timeline) == 1 and valueItem(.animation_timeline, timeline, 0).isKeyword(.auto);
    for (0..valueCount(duration)) |i| {
        if (i > 0) try out.appendSlice(allocator, ", ");
        const item = valueItem(.animation_duration, duration, i);
        if (automatic and item.isKeyword(.auto)) try out.appendSlice(allocator, "0s") else try item.serialize(.animation_duration, out, allocator);
    }
}

pub fn serializeShorthand(shorthand: properties.Shorthand, assigned: []const properties.Assigned, mode: properties.ShorthandMode, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!bool {
    if (shorthand == .transition) return serializeTransition(assigned, mode, out, allocator);
    if (shorthand == .scroll_timeline or shorthand == .view_timeline) return serializeNamed(shorthand.longhands(), assigned, out, allocator);
    const longhands = shorthand.longhands();
    const count: usize = if (shorthand == .animation) 8 else 2;
    const length = valueCount(assigned[0].value);
    for (assigned[1..count]) |v| if (valueCount(v.value) != length) return false;
    for (longhands[count..], assigned[count..]) |l, v| {
        if (valueCount(v.value) != 1 or !valueItem(l, v.value, 0).eql(initialItem(l))) return false;
    }
    for (0..length) |index| {
        if (index > 0) try out.appendSlice(allocator, ", ");
        if (shorthand == .animation_range) {
            const start = valueItem(longhands[0], assigned[0].value, index);
            const end = valueItem(longhands[1], assigned[1].value, index);
            try start.serialize(longhands[0], out, allocator);
            const omit = end.eql(omittedEnd(start)) or (start == .range and start.range.name == null and end == .range and end.range.name == null and defaultOffset(end.range.offset, true));
            if (!omit) {
                try out.append(allocator, ' ');
                try end.serialize(longhands[1], out, allocator);
            }
            continue;
        }
        var items: [8]Item = undefined;
        var include: [8]bool = undefined;
        for (longhands[0..count], 0..) |l, i| {
            items[i] = valueItem(l, assigned[i].value, index);
            include[i] = !isInitial(items[i], l);
        }
        // A name also accepted by another component must be disambiguated
        // by serializing that component, even when it has its initial value.
        if (items[7] == .name) {
            for (longhands[0..7], 0..) |l, i| {
                var stream = Stream.init(items[7].name);
                if (try consumeItem(.{ .allocator = allocator }, l, &stream)) |parsed| {
                    defer parsed.release(allocator);
                    if (stream.atEnd()) include[i] = true;
                }
            }
        }
        if (include[2]) include[0] = true;
        var wrote = false;
        for (longhands[0..count], 0..) |l, i| {
            if (!include[i]) continue;
            if (wrote) try out.append(allocator, ' ');
            if (mode == .computed and i == 0 and items[i].isKeyword(.auto)) {
                try out.appendSlice(allocator, "0s");
            } else try items[i].serialize(l, out, allocator);
            wrote = true;
        }
        if (!wrote) try out.appendSlice(allocator, "none");
    }
    return true;
}

fn isInitial(item: Item, l: Longhand) bool {
    if (item.eql(initialItem(l))) return true;
    // The shorthand's omitted duration has the legacy 0s serialization;
    // the longhand's computed auto is kept until resolved-value access.
    if (l == .animation_duration and item == .number and item.number == .literal and item.number.literal.value == 0) return true;
    if ((l == .animation_timing_function or l == .transition_timing_function) and item == .easing and item.easing.kind == .keyword and std.mem.eql(u8, item.easing.keyword, "ease")) return true;
    return false;
}

/// The longhands of a shorthand whose text is a list of animations or
/// transitions, one item of each at a time: values with no list while there is
/// one, lists from the second on.
fn Fields(comptime most: usize) type {
    return struct {
        longhands: []const Longhand,
        /// Each longhand's, once the first of the list was read.
        made: [most]?Value = @splat(null),

        const Self = @This();

        fn deinit(self: *Self) void {
            for (self.made) |value| if (value) |owned| owned.release();
        }

        /// One more of the list, `items` of its longhands, which it takes, the
        /// initial value's for one that has none. `last`: none follows.
        fn append(self: *Self, allocator: Allocator, items: []?Item, last: bool) Allocator.Error!void {
            for (self.longhands, self.made[0..self.longhands.len], items) |l, *made, *given| {
                const item = given.* orelse initialItem(l);
                given.* = null;
                if (made.*) |value| {
                    try value.animation_list.append(item);
                } else if (last) {
                    made.* = try List.valueOf(allocator, l, item);
                } else {
                    const list = List.create(allocator, l) catch |err| {
                        item.release(allocator);
                        return err;
                    };
                    list.items.appendAssumeCapacity(item);
                    made.* = .{ .animation_list = list };
                }
            }
        }

        /// The values, which are `out`'s from here on; it has room for them.
        fn give(self: *Self, out: *std.ArrayList(properties.Assignment)) void {
            for (self.longhands, self.made[0..self.longhands.len]) |l, *made| {
                out.appendAssumeCapacity(.{ .longhand = l, .value = .{ .value = made.*.? } });
                made.* = null;
            }
        }
    };
}

/// What `text` gives the longhands of `transition` when one look at it tells: one
/// transition, its parts between spaces - the name of a property that Crane has, `all`
/// or `none`, a duration and then a delay, an easing's word, `normal` or
/// `allow-discrete`, every word in lower case. One reference to each value, the
/// caller's. Null: `consumeTransition`'s to read.
pub fn readPlain(allocator: Allocator, text: []const u8) Allocator.Error!?[5]Value {
    var name: ?[]const u8 = null;
    var times: [2]?math.Numeric = .{ null, null };
    var easing: ?[]const u8 = null;
    var behavior: ?values.Keyword = null;
    var at: usize = 0;
    while (true) {
        while (at < text.len and text[at] == ' ') at += 1;
        if (at == text.len) break;
        const start = at;
        while (at < text.len and text[at] != ' ') at += 1;
        const part = text[start..at];
        switch (part[0]) {
            '0'...'9', '.', '-' => |c| {
                const decimal = tokens.Decimal.at(part) orelse {
                    // A prefixed name begins so too.
                    if (c != '-' or name != null) return null;
                    name = properties.nameOf(part) orelse return null;
                    continue;
                };
                const unit: math.Unit = if (std.mem.eql(u8, part[decimal.len..], "s")) .s else if (std.mem.eql(u8, part[decimal.len..], "ms")) .ms else return null;
                // The first is the duration, which is no less than 0.
                const index: usize = if (times[0] == null) 0 else if (times[1] == null) 1 else return null;
                if (c == '-' and (index == 0 or decimal.value == 0)) return null;
                times[index] = .{ .value = decimal.value, .unit = unit };
            },
            'a'...'z' => {
                // Its property's name comes after the words that are another part's.
                if (easing == null) if (Easing.word(part)) |word| {
                    easing = word;
                    continue;
                };
                if (behavior == null) {
                    if (std.mem.eql(u8, part, "normal")) {
                        behavior = .normal;
                        continue;
                    } else if (std.mem.eql(u8, part, "allow-discrete")) {
                        behavior = .allow_discrete;
                        continue;
                    }
                }
                if (name != null) return null;
                name = if (std.mem.eql(u8, part, "none")) "none" else properties.nameOf(part) orelse return null;
            },
            else => return null,
        }
    }
    if (at == 0 or (name == null and times[0] == null and easing == null and behavior == null)) return null;

    var out: [5]Value = .{ Value.kw(.all), .{ .number = 0 }, Value.kw(.ease), .{ .number = 0 }, Value.kw(behavior orelse .normal) };
    errdefer for (out) |value| value.release();
    // Each is made before its place is written, which an error would leave half so.
    if (name) |known| if (std.mem.eql(u8, known, "none")) {
        out[0] = Value.kw(.none);
    } else if (!std.mem.eql(u8, known, "all")) {
        const list = try List.ofKnown(allocator, known);
        out[0] = .{ .animation_list = list };
    };
    const longhands = properties.Shorthand.transition.longhands();
    for ([_]usize{ 1, 3 }, times) |i, time| if (time) |literal| {
        const value = try List.valueOf(allocator, longhands[i], .{ .number = .{ .literal = literal } });
        out[i] = value;
    };
    if (easing) |word| if (!std.mem.eql(u8, word, "ease")) {
        const own = try Easing.ofWord(allocator, word);
        const value = try List.valueOf(allocator, longhands[2], .{ .easing = own });
        out[2] = value;
    };
    return out;
}

/// Transitions 1 §2.5 / Transitions 2 §2.6: duration precedes delay;
/// consume all the other grammar components before the property identifier.
fn consumeTransition(options: properties.ParseOptions, stream: *Stream, out: *std.ArrayList(properties.Assignment)) Allocator.Error!bool {
    const longhands = properties.Shorthand.transition.longhands();
    var fields: Fields(5) = .{ .longhands = longhands };
    defer fields.deinit();
    while (true) {
        var items: [5]?Item = @splat(null);
        defer for (items) |item| if (item) |owned| owned.release(options.allocator);
        var consumed: usize = 0;
        while (!stream.atEnd() and stream.peek().token_type != .comma) {
            var found = false;
            // Canonical output order is property, duration, easing, delay,
            // behavior. Parsing reserves property-like keywords for the other
            // components first, and a first negative time is never a delay.
            const word = stream.peek().token_type == .ident;
            for ([_]usize{ 1, 2, 3, 4, 0 }) |index| {
                if (items[index] != null or (index == 3 and items[1] == null)) continue;
                // No word is a time, and nothing else a name or a behavior.
                if (if (word) index == 1 or index == 3 else index == 0 or index == 4) continue;
                if (try consumeItem(options, longhands[index], stream)) |item| {
                    items[index] = item;
                    found = true;
                    consumed += 1;
                    break;
                }
            }
            if (!found) return false;
        }
        if (consumed == 0) return false;
        const last = stream.atEnd();
        try fields.append(options.allocator, &items, last);
        if (last) break;
        if (stream.next().token_type != .comma) return false;
    }
    if (fields.made[0].? == .animation_list and !fields.made[0].?.animation_list.validTransitionProperties()) return false;
    try out.ensureUnusedCapacity(options.allocator, longhands.len);
    fields.give(out);
    return true;
}

/// Scroll-driven Animations 1 2.3.3 and 3.4.4, `scroll-timeline` and `view-timeline`: a name, and behind it, in any order, what `longhands` has besides.
fn consumeNamed(options: properties.ParseOptions, longhands: []const Longhand, stream: *Stream, out: *std.ArrayList(properties.Assignment)) Allocator.Error!bool {
    var fields: Fields(3) = .{ .longhands = longhands };
    defer fields.deinit();
    while (true) {
        var items: [3]?Item = @splat(null);
        defer for (items) |item| if (item) |owned| owned.release(options.allocator);
        items[0] = try consumeItem(options, longhands[0], stream) orelse return false;
        while (!stream.atEnd() and stream.peek().token_type != .comma) {
            for (longhands[1..], items[1..longhands.len]) |l, *item| {
                if (item.* != null) continue;
                item.* = try consumeItem(options, l, stream) orelse continue;
                break;
            } else return false;
        }
        const last = stream.atEnd();
        try fields.append(options.allocator, items[0..longhands.len], last);
        if (last) break;
        if (stream.next().token_type != .comma) return false;
    }
    try out.ensureUnusedCapacity(options.allocator, longhands.len);
    fields.give(out);
    return true;
}

/// Each timeline's name, and what it has that is not initial. Lists of other lengths are no value of the shorthand's
/// (https://github.com/w3c/csswg-drafts/issues/13500).
fn serializeNamed(longhands: []const Longhand, assigned: []const properties.Assigned, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!bool {
    const length = valueCount(assigned[0].value);
    for (assigned[1..]) |v| if (valueCount(v.value) != length) return false;
    for (0..length) |index| {
        if (index > 0) try out.appendSlice(allocator, ", ");
        try valueItem(longhands[0], assigned[0].value, index).serialize(longhands[0], out, allocator);
        for (longhands[1..], assigned[1..]) |l, v| {
            const item = valueItem(l, v.value, index);
            if (isInitial(item, l)) continue;
            try out.append(allocator, ' ');
            try item.serialize(l, out, allocator);
        }
    }
    return true;
}

fn serializeTransition(assigned: []const properties.Assigned, mode: properties.ShorthandMode, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!bool {
    const longhands = properties.Shorthand.transition.longhands();
    var length = valueCount(assigned[0].value);
    if (mode != .computed) {
        // Q85: all five declared longhands must be present (the caller's
        // contract); unequal lists serialize their existing entries only.
        for (assigned[1..]) |value| length = @max(length, valueCount(value.value));
    }
    for (0..length) |index| {
        if (index != 0) try out.appendSlice(allocator, ", ");
        var items: [5]Item = undefined;
        var include: [5]bool = undefined;
        for (longhands, 0..) |longhand, component| {
            const count = valueCount(assigned[component].value);
            // Transitions1 §2, Q89: computed serialization follows the
            // property-list length, repeating shorter ancillary lists and
            // ignoring their excess entries. Declared lists retain omissions.
            const present = mode == .computed or index < count;
            items[component] = if (present) valueItem(longhand, assigned[component].value, if (mode == .computed) index % count else index) else initialItem(longhand);
            include[component] = present and !isInitial(items[component], longhand);
        }
        if (length > 1 and items[0].isKeyword(.none)) return false;
        // Q85: the three-browser majority omits initial components even
        // for keyword-like property names, despite reparse-role changes.
        // Q86: computed serialization keeps 0s before a nonzero delay;
        // declared serialization omits it (Chrome/Safari majority).
        if (mode == .computed and include[3]) include[1] = true;
        var wrote = false;
        for (longhands, 0..) |longhand, component| {
            if (!include[component]) continue;
            if (wrote) try out.append(allocator, ' ');
            try items[component].serialize(longhand, out, allocator);
            wrote = true;
        }
        if (!wrote) try out.appendSlice(allocator, "all");
    }
    return true;
}

// Q61: the native concatenation entry is not a parser/computation shortcut:
// properties.zig, cascade.zig and computed_style.zig never call List.concat(
// or List.slice( - `zig build lint-css` (tools/lint_css_boundaries.zig, part
// of `zig build test`) checks it, outside the compiler (lane compiletime1).
