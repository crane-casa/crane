//! Filter Effects 1 §5–6: owned typed functions and reference ordering.
const std = @import("std");
const invariant = @import("invariant");
const properties = @import("properties.zig");
const values = @import("style_values.zig");
const resources = @import("resource_values.zig");
const paint = @import("svg_paint.zig");
const tokenizer = @import("tokenizer.zig");
const math = @import("math_values.zig");
const owned_room = @import("owned_room.zig");
const Allocator = std.mem.Allocator;
const Value = values.Value;
const Color = values.Color;

pub const Kind = enum {
    blur,
    brightness,
    contrast,
    drop_shadow,
    grayscale,
    hue_rotate,
    invert,
    opacity,
    sepia,
    saturate,

    fn name(self: Kind) []const u8 {
        return switch (self) {
            .drop_shadow => "drop-shadow",
            .hue_rotate => "hue-rotate",
            inline else => |k| @tagName(k),
        };
    }
    fn parse(t: tokenizer.Token) ?Kind {
        if (t.token_type != .function) return null;
        return names.get(t.value);
    }

    const names = tokenizer.NameTable(Kind, blk: {
        var list: [std.meta.tags(Kind).len]struct { []const u8, Kind } = undefined;
        for (&list, std.meta.tags(Kind)) |*entry, kind| entry.* = .{ kind.name(), kind };
        const kept = list;
        break :blk &kept;
    });

    fn clamps(self: Kind) bool {
        return switch (self) {
            .grayscale, .invert, .opacity, .sepia => true,
            else => false,
        };
    }
};

pub const Angle = @import("image_angle.zig").Angle;
const AngleValue = union(enum) { literal: Angle, value: Value };
pub const Shadow = struct {
    color: ?Color = null,
    lengths: [3]Value,
    count: u2,

    fn eql(self: Shadow, other: Shadow) bool {
        if (self.count != other.count) return false;
        if (self.color) |color| {
            if (!color.eql(other.color orelse return false)) return false;
        } else if (other.color != null) return false;
        for (self.lengths[0..self.count], other.lengths[0..other.count]) |a, b| if (!a.eql(b)) return false;
        return true;
    }
};
pub const Function = struct {
    kind: Kind,
    argument: union(enum) { omitted, scalar: Value, angle: AngleValue, shadow: Shadow },

    fn release(self: Function) void {
        switch (self.argument) {
            .scalar => |v| v.release(),
            .angle => |angle| if (angle == .value) angle.value.release(),
            .shadow => |s| {
                if (s.color) |c| c.release();
                for (s.lengths[0..s.count]) |v| v.release();
            },
            else => {},
        }
    }
    fn retain(self: Function) void {
        switch (self.argument) {
            .scalar => |v| v.retain(),
            .angle => |angle| if (angle == .value) angle.value.retain(),
            .shadow => |s| {
                if (s.color) |c| c.retain();
                for (s.lengths[0..s.count]) |v| v.retain();
            },
            else => {},
        }
    }
    fn eql(self: Function, other: Function) bool {
        if (self.kind != other.kind or std.meta.activeTag(self.argument) != std.meta.activeTag(other.argument)) return false;
        return switch (self.argument) {
            .omitted => true,
            .scalar => |v| v.eql(other.argument.scalar),
            .angle => |angle| std.meta.activeTag(angle) == std.meta.activeTag(other.argument.angle) and switch (angle) {
                .literal => |literal| literal.number == other.argument.angle.literal.number and literal.unit == other.argument.angle.literal.unit,
                .value => |v| v.eql(other.argument.angle.value),
            },
            .shadow => |s| s.eql(other.argument.shadow),
        };
    }
    fn serialize(self: Function, out: *std.ArrayList(u8), allocator: Allocator, computed: bool, current: ?Color) Allocator.Error!void {
        try out.appendSlice(allocator, self.kind.name());
        try out.append(allocator, '(');
        switch (self.argument) {
            .omitted => {},
            .scalar => |v| try properties.serializeValue(.margin_left, v, out, allocator),
            .angle => |angle| switch (angle) {
                .literal => |literal| try literal.serialize(out, allocator),
                .value => |value| try properties.serializeValue(.margin_left, value, out, allocator),
            },
            .shadow => |s| {
                if (s.color) |c| {
                    if (current) |receiver_color| {
                        const resolved = try c.resolveComputed(allocator, .{ .current = receiver_color });
                        defer resolved.release();
                        try resolved.serializeComputed(out, allocator);
                    } else if (computed) try c.serializeComputed(out, allocator) else try c.serializeSpecified(out, allocator);
                    try out.append(allocator, ' ');
                }
                for (s.lengths[0..s.count], 0..) |v, i| {
                    if (i > 0) try out.append(allocator, ' ');
                    try properties.serializeValue(.margin_left, v, out, allocator);
                }
            },
        }
        try out.append(allocator, ')');
    }
};
pub const Item = union(enum) {
    reference: Value,
    function: Function,

    fn release(self: Item) void {
        switch (self) {
            .reference => |v| v.release(),
            .function => |f| f.release(),
        }
    }
    fn retain(self: Item) void {
        switch (self) {
            .reference => |v| v.retain(),
            .function => |f| f.retain(),
        }
    }
    fn eql(self: Item, other: Item) bool {
        if (std.meta.activeTag(self) != std.meta.activeTag(other)) return false;
        return switch (self) {
            .reference => |v| v.eql(other.reference),
            .function => |f| f.eql(other.function),
        };
    }
    fn serialize(self: Item, out: *std.ArrayList(u8), allocator: Allocator, computed: bool) Allocator.Error!void {
        return switch (self) {
            .reference => |v| properties.serializeValue(.list_style_image, v, out, allocator),
            .function => |f| f.serialize(out, allocator, computed, null),
        };
    }
};

pub const Filter = struct {
    refs: std.atomic.Value(u32) = .init(1),
    allocator: Allocator,
    items: []const Item,
    computed: bool,
    /// The text of one with a reference in it, for its URL. Null for functions
    /// alone: who reads their text makes it, and a script that writes a filter at
    /// each frame does not (GitHub #918).
    text: ?*values.SharedText,

    pub fn ref(self: *Filter) void {
        _ = self.refs.fetchAdd(1, .monotonic);
    }
    pub fn unref(self: *Filter) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        for (self.items) |item| item.release();
        if (self.text) |text| text.unref();
        Block.destroy(self.allocator, self, self.items.len);
    }

    const Block = owned_room.WithItems(Filter, Item);

    pub fn needsTreeCounts(self: *const Filter) bool {
        for (self.items) |item| switch (item) {
            .reference => {},
            .function => |function| switch (function.argument) {
                .omitted => {},
                .angle => |angle| if (angle == .value and angle.value.needsTreeCounts()) return true,
                .scalar => |value| if (value.needsTreeCounts()) return true,
                .shadow => |shadow| {
                    if (shadow.color) |color| if (color.needsTreeCounts()) return true;
                    for (shadow.lengths[0..shadow.count]) |value| if (value.needsTreeCounts()) return true;
                },
            },
        };
        return false;
    }
    pub fn needsRandomBase(self: *const Filter) bool {
        for (self.items) |item| switch (item) {
            .reference => {},
            .function => |function| switch (function.argument) {
                .omitted => {},
                .angle => |angle| if (angle == .value and angle.value.needsRandomBase()) return true,
                .scalar => |value| if (value.needsRandomBase()) return true,
                .shadow => |shadow| {
                    if (shadow.color) |color| if (color.needsRandomBase()) return true;
                    for (shadow.lengths[0..shadow.count]) |value| if (value.needsRandomBase()) return true;
                },
            },
        };
        return false;
    }
    pub fn needsUnavailableMetrics(self: *const Filter, geometry_length: bool) bool {
        for (self.items) |item| switch (item) {
            .reference => {},
            .function => |function| switch (function.argument) {
                .omitted => {},
                .angle => |angle| if (angle == .value and angle.value.needsUnavailableMetrics(false)) return true,
                .scalar => |value| if (value.needsUnavailableMetrics(geometry_length)) return true,
                .shadow => |shadow| {
                    if (shadow.color) |color| if (color.needsUnavailableMetrics(geometry_length)) return true;
                    for (shadow.lengths[0..shadow.count]) |value| if (value.needsUnavailableMetrics(geometry_length)) return true;
                },
            },
        };
        return false;
    }

    pub fn eql(self: *const Filter, other: *const Filter) bool {
        if (self == other) return true;
        if (self.items.len != other.items.len) return false;
        for (self.items, other.items) |a, b| if (!a.eql(b)) return false;
        return true;
    }

    /// Retains borrowed input components; its text and URL ranges agree.
    pub fn create(allocator: Allocator, items: []const Item) Allocator.Error!*Filter {
        return createInternal(allocator, items, false);
    }

    fn createInternal(allocator: Allocator, items: []const Item, computed: bool) Allocator.Error!*Filter {
        const text = for (items) |item| {
            if (item == .reference) break try textOf(allocator, items, computed);
        } else null;
        errdefer if (text) |made| made.unref();
        const self, const owned = try Block.create(allocator, items.len);
        @memcpy(owned, items);
        self.* = .{ .allocator = allocator, .items = owned, .computed = computed, .text = text };
        for (owned) |item| item.retain();
        return self;
    }

    fn textOf(allocator: Allocator, items: []const Item, computed: bool) Allocator.Error!*values.SharedText {
        var room: owned_room.Scratch(256) = .init();
        const scratch = room.over(allocator);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(scratch);
        var urls = resources.Builder{ .allocator = allocator };
        defer urls.deinit();
        for (items, 0..) |item, i| {
            if (i > 0) try out.append(scratch, ' ');
            if (item == .reference) try urls.append(item.reference.resourceUrls(), out.items.len);
            try item.serialize(&out, scratch, computed);
        }
        const text = try values.SharedText.create(allocator, out.items);
        errdefer text.unref();
        text.resource_urls = try urls.take();
        return text;
    }

    pub fn serialize(self: *const Filter, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
        if (self.text) |text| return out.appendSlice(allocator, text.bytes);
        for (self.items, 0..) |item, i| {
            if (i > 0) try out.append(allocator, ' ');
            try item.serialize(out, allocator, self.computed);
        }
    }

    pub fn resourceUrls(self: *const Filter) []const resources.ResourceUrl {
        return if (self.text) |text| text.resource_urls else &.{};
    }

    /// CSSOM resolves the receiver's currentcolor only when exposing this
    /// computed filter. The immutable value and its URL ranges stay unchanged.
    /// Design: Blink ConvertShadow preserves StyleColor; ValueForShadowData
    /// resolves it against the receiving style (drop-shadow inheritance WPT).
    pub fn serializeResolved(self: *const Filter, current: Color, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
        for (self.items, 0..) |item, index| {
            if (index != 0) try out.append(allocator, ' ');
            switch (item) {
                .reference => |value| try @import("resolved_urls.zig").serialize(.list_style_image, value, out, allocator),
                .function => |function| try function.serialize(out, allocator, true, current),
            }
        }
    }

    /// §6.2: defaults become explicit, lengths absolute, percentages numbers.
    /// Context uses the cascade's component conversion, preserving symbolic
    /// currentcolor for inheritance. It is borrowed and never retained.
    pub fn compute(self: *const Filter, allocator: Allocator, context: anytype) Allocator.Error!*Filter {
        var items: std.ArrayList(Item) = .empty;
        defer {
            for (items.items) |item| item.release();
            items.deinit(allocator);
        }
        for (self.items) |item| {
            const computed = switch (item) {
                .reference => blk: {
                    item.retain();
                    break :blk item;
                },
                .function => |f| Item{ .function = try computeFunction(f, context) },
            };
            errdefer computed.release();
            try items.append(allocator, computed);
        }
        return createInternal(allocator, items.items, true);
    }
};

/// The value of `text` when each of its functions is written as scripts write
/// them: `blur(4px) brightness(1.2)`, one number of up to 15 digits between the
/// brackets, in px, % or deg or alone. Null for any other text, which `parse`
/// reads. (Debug builds read each text both ways: properties.checkPlain.)
pub fn readPlain(allocator: Allocator, text: []const u8) Allocator.Error!?*Filter {
    var found: [4]Item = undefined;
    var count: usize = 0;
    var at: usize = 0;
    while (true) {
        while (at < text.len and text[at] == ' ') at += 1;
        if (at == text.len) break;
        if (count == found.len) return null;
        const open = std.mem.indexOfScalarPos(u8, text, at, '(') orelse return null;
        const kind = Kind.names.get(text[at..open]) orelse return null;
        const decimal = tokenizer.Decimal.at(text[open + 1 ..]) orelse return null;
        const unit = open + 1 + decimal.len;
        const close = std.mem.indexOfScalarPos(u8, text, unit, ')') orelse return null;
        found[count] = .{ .function = .{ .kind = kind, .argument = plainArgument(kind, decimal.value, text[unit..close]) orelse return null } };
        count += 1;
        at = close + 1;
    }
    if (count == 0) return null;
    return try Filter.create(allocator, found[0..count]);
}

/// What `parseFunction` makes of the number `n` with the unit `unit` as the
/// argument of `kind`; null where that is the grammar's to say.
fn plainArgument(kind: Kind, n: f64, unit: []const u8) ?@FieldType(Function, "argument") {
    switch (kind) {
        .blur => {
            if (n < 0 or !(std.mem.eql(u8, unit, "px") or (unit.len == 0 and n == 0))) return null;
            return .{ .scalar = Value.px(n) };
        },
        .hue_rotate => return if (std.mem.eql(u8, unit, "deg")) .{ .angle = .{ .literal = .{ .number = n, .unit = .deg } } } else null,
        .drop_shadow => return null,
        else => {
            const percent = std.mem.eql(u8, unit, "%");
            if (n < 0 or !(percent or unit.len == 0)) return null;
            const number = if (kind.clamps()) @min(n, @as(f64, if (percent) 100 else 1)) else n;
            return .{ .scalar = if (percent) .{ .length = .percent(number) } else .{ .number = number } };
        },
    }
}

pub fn parse(options: properties.ParseOptions, stream: *properties.Stream) Allocator.Error!?Value {
    // Filter components do not inherit color/margin parser quirks.
    var strict = options;
    strict.quirks = false;
    if (stream.peek().token_type == .ident and tokenizer.nameEql(stream.peek().value, "none")) {
        _ = stream.next();
        return Value.kw(.none);
    }
    var room: owned_room.Scratch(4 * @sizeOf(Item)) = .init();
    const scratch = room.over(options.allocator);
    var items: std.ArrayList(Item) = .empty;
    defer {
        for (items.items) |item| item.release();
        items.deinit(scratch);
    }
    while (true) {
        const item: Item = if (paint.isUrl(stream.peek())) blk: {
            break :blk .{ .reference = (try paint.parseReference(strict, stream)) orelse return null };
        } else if (Kind.parse(stream.peek())) |kind| blk: {
            _ = stream.next();
            if (stream.next().token_type != .left_paren) return null;
            const f = (try parseFunction(strict, stream, kind)) orelse return null;
            if (stream.next().token_type != .right_paren) {
                f.release();
                return null;
            }
            break :blk .{ .function = f };
        } else break;
        errdefer item.release();
        try items.append(scratch, item);
    }
    if (items.items.len == 0) return null;
    return .{ .filter = try Filter.create(options.allocator, items.items) };
}

fn parseFunction(options: properties.ParseOptions, stream: *properties.Stream, kind: Kind) Allocator.Error!?Function {
    if (stream.peek().token_type == .right_paren) return if (kind == .drop_shadow) null else .{ .kind = kind, .argument = .omitted };
    if (kind == .drop_shadow) return parseShadow(options, stream);
    if (kind == .hue_rotate) {
        const angle: AngleValue = if (stream.peek().token_type == .function)
            .{ .value = (try properties.mathValue(options, stream, .{ .kind = .angle })) orelse return null }
        else
            .{ .literal = @import("image_angle.zig").parse(stream, true) orelse return null };
        return .{ .kind = kind, .argument = .{ .angle = angle } };
    }
    if (kind == .blur) return .{ .kind = kind, .argument = .{ .scalar = (try parseLength(options, stream, false)) orelse return null } };
    // Filter Effects §6.1 / Values §10.12: percentages become fractions and
    // only the computed outer result is clamped to the function's range.
    if (stream.peek().token_type == .function) {
        const value = (try properties.mathValue(options, stream, .{
            .kind = .number_percentage,
            .minimum = 0,
            .maximum = if (kind.clamps()) 1 else std.math.floatMax(f64),
            .maximum_kind = if (kind.clamps()) .computation else .grammar,
        })) orelse return null;
        return .{ .kind = kind, .argument = .{ .scalar = value } };
    }
    const t = stream.next();
    if (t.token_type != .number and t.token_type != .percentage) return null;
    const n = t.numeric_value orelse return null;
    if (n < 0) return null;
    const number = if (kind.clamps()) @min(n, if (t.token_type == .percentage) @as(f64, 100) else 1) else n;
    return .{ .kind = kind, .argument = .{ .scalar = if (t.token_type == .percentage) .{ .length = .percent(number) } else .{ .number = number } } };
}

fn parseLength(options: properties.ParseOptions, stream: *properties.Stream, negative: bool) Allocator.Error!?Value {
    // §6.1: blur radii are nonnegative; drop-shadow's first two offsets are
    // signed. A percentage or unitless math number is never a length here.
    const grammar = math.Grammar{
        .kind = .length,
        .minimum = if (negative) -std.math.floatMax(f64) else 0,
    };
    const token = stream.peek();
    if (token.token_type == .function) return properties.mathValue(options, stream, grammar);
    if (token.token_type == .dimension) {
        const raw_unit = token.unit orelse return null;
        if (values.LengthUnit.fromString(raw_unit) == null) {
            // Q152: extended literal units use main's typed dimension factory,
            // preserving ordinary spelling and literal range checks (§6.1).
            const unit = math.Unit.parse(raw_unit) orelse return null;
            const expression = (try math.dimension(options.allocator, .{ .value = token.numeric_value orelse return null, .unit = unit }, grammar)) orelse return null;
            _ = stream.next();
            return .{ .calculation = expression };
        }
    }
    const v = (try properties.parseLonghand(options, .margin_left, stream)) orelse return null;
    if (v != .length or v.length.unit == .percent or (!negative and v.length.value < 0)) {
        v.release();
        return null;
    }
    return v;
}

fn parseShadow(options: properties.ParseOptions, stream: *properties.Stream) Allocator.Error!?Function {
    var s = Shadow{ .lengths = undefined, .count = 0 };
    var moved = false;
    defer if (!moved) {
        if (s.color) |c| c.release();
        for (s.lengths[0..s.count]) |v| v.release();
    };
    const start = stream.*;
    s.color = try parseShadowColor(options, stream);
    if (s.color == null) stream.* = start;
    while (s.count < 3) {
        const mark = stream.*;
        const v = try parseLength(options, stream, s.count < 2) orelse {
            stream.* = mark;
            break;
        };
        s.lengths[s.count] = v;
        s.count += 1;
    }
    if (s.count < 2) return null;
    if (s.color == null) s.color = try parseShadowColor(options, stream);
    moved = true;
    return .{ .kind = .drop_shadow, .argument = .{ .shadow = s } };
}

fn parseShadowColor(options: properties.ParseOptions, stream: *properties.Stream) Allocator.Error!?Color {
    const value = (try properties.parseLonghand(options, .color, stream)) orelse return null;
    defer value.release();
    invariant.assert(value == .color, @src());
    value.color.retain();
    return value.color;
}

fn computeFunction(f: Function, context: anytype) Allocator.Error!Function {
    const argument: @FieldType(Function, "argument") = switch (f.argument) {
        .omitted => switch (f.kind) {
            .blur => .{ .scalar = Value.px(0) },
            .hue_rotate => .{ .angle = .{ .literal = .{ .number = 0, .unit = .deg } } },
            else => .{ .scalar = .{ .number = 1 } },
        },
        .angle => |angle| blk: {
            const degrees = switch (angle) {
                .literal => |literal| literal.degrees(),
                .value => |value| angle_value: {
                    const result = try context.length(value);
                    defer result.release();
                    invariant.assert(result == .calculation, @src());
                    const number = result.calculation.computedNumber().?;
                    invariant.assert(number.unit == .deg, @src());
                    break :angle_value number.value;
                },
            };
            break :blk .{ .angle = .{ .literal = .{ .number = degrees, .unit = .deg } } };
        },
        .scalar => |v| blk: {
            if (f.kind == .blur) break :blk .{ .scalar = try context.length(v) };
            if (v == .calculation) {
                const result = try context.length(v);
                invariant.assert(result == .number, @src());
                break :blk .{ .scalar = result };
            }
            const n = if (v == .number) v.number else v.length.value / 100;
            break :blk .{ .scalar = .{ .number = if (f.kind.clamps()) @min(n, 1) else n } };
        },
        .shadow => |s| blk: {
            var result = Shadow{ .lengths = undefined, .count = 0 };
            errdefer {
                if (result.color) |c| c.release();
                for (result.lengths[0..result.count]) |v| v.release();
            }
            result.color = try context.color(s.color orelse .current);
            while (result.count < 3) : (result.count += 1) result.lengths[result.count] = try context.length(if (result.count < s.count) s.lengths[result.count] else Value.px(0));
            break :blk .{ .shadow = result };
        },
    };
    return .{ .kind = f.kind, .argument = argument };
}
