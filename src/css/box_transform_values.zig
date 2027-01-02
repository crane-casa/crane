//! CSS Transforms 1 §§3–5,12 and Transforms 2 §§8–10,16.
//! Shared functions own argument grammar; this owner composes their matrices.
const std = @import("std");
const invariant = @import("invariant");
const properties = @import("properties.zig");
const values = @import("style_values.zig");
const functions = @import("transform_functions.zig");
const math = @import("math_values.zig");
const Position = @import("position_values.zig").Position;
const tokens = @import("tokenizer.zig");
const Number = @import("numeric_values.zig").Number;
const owned_room = @import("owned_room.zig");
const Allocator = std.mem.Allocator;
const Stream = properties.Stream;
const Value = values.Value;
// Physical origin keywords are local to this grammar. The global property
// keyword enum intentionally has no top/bottom entries.
const OriginKeyword = enum {
    left,
    right,
    top,
    bottom,
    center,

    fn name(self: OriginKeyword) []const u8 {
        return @tagName(self);
    }
};

/// A transform's functions, in one block of memory: this, the functions behind
/// it, and all their arguments behind those. An animation writes each frame's
/// numbers over the last one's (`Plain.writeOver`; GitHub #918).
pub const List = struct {
    allocator: Allocator,
    refs: std.atomic.Value(usize) = .init(1),
    /// In this list's own block, as each one's `arguments` are.
    items: []functions.Function,

    comptime {
        for ([_]type{ functions.Function, Number }) |Held| std.debug.assert(@alignOf(Held) <= @alignOf(List));
        std.debug.assert(@sizeOf(List) % @alignOf(functions.Function) == 0 and @sizeOf(functions.Function) % @alignOf(Number) == 0);
    }

    fn bytesFor(count: usize, arguments: usize) usize {
        return @sizeOf(List) + count * @sizeOf(functions.Function) + arguments * @sizeOf(Number);
    }

    /// A list of `count` functions whose arguments are `arguments` in all, for
    /// its caller to write: the functions, and the numbers that they name.
    fn create(allocator: Allocator, count: usize, arguments: usize) Allocator.Error!struct { *List, []Number } {
        // std's `create` and `alloc` fill what they give, in every safe build.
        const memory = allocator.rawAlloc(bytesFor(count, arguments), .of(List), @returnAddress()) orelse return error.OutOfMemory;
        const items: [*]functions.Function = @ptrCast(@alignCast(memory + @sizeOf(List)));
        const numbers: [*]Number = @ptrCast(@alignCast(memory + bytesFor(count, 0)));
        const list: *List = @ptrCast(@alignCast(memory));
        list.* = .{ .allocator = allocator, .items = items[0..count] };
        return .{ list, numbers[0..arguments] };
    }

    /// The memory of a list whose arguments are let go, or were never written.
    fn destroy(self: *List, arguments: usize) void {
        const memory: [*]u8 = @ptrCast(self);
        self.allocator.rawFree(memory[0..bytesFor(self.items.len, arguments)], .of(List), @returnAddress());
    }

    /// The list of `made`, whose functions it takes; on an error they stay the
    /// caller's.
    pub fn of(allocator: Allocator, made: []functions.Function) Allocator.Error!*List {
        var arguments: usize = 0;
        for (made) |function| arguments += function.arguments.len;
        const list, var left = try create(allocator, made.len, arguments);
        for (list.items, made) |*function, *source| {
            const own = left[0..source.arguments.len];
            left = left[own.len..];
            @memcpy(own, source.arguments);
            function.* = .{ .allocator = allocator, .kind = source.kind, .arguments = own, .computed = source.computed };
            source.allocator.free(source.arguments);
        }
        return list;
    }

    pub fn ref(self: *List) void {
        _ = self.refs.fetchAdd(1, .monotonic);
    }
    pub fn unref(self: *List) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        var arguments: usize = 0;
        for (self.items) |function| {
            arguments += function.arguments.len;
            for (function.arguments) |argument| argument.unref();
        }
        self.destroy(arguments);
    }
    pub fn eql(self: *const List, other: *const List) bool {
        if (self.items.len != other.items.len) return false;
        for (self.items, other.items) |a, b| {
            if (a.kind != b.kind or a.computed != b.computed or a.arguments.len != b.arguments.len) return false;
            for (a.arguments, b.arguments) |x, y| if (!x.eql(y)) return false;
        }
        return true;
    }
    pub fn needsUnavailableMetrics(self: *const List, geometry_length: bool) bool {
        for (self.items) |function| for (function.arguments) |number| {
            if (number.needsUnavailableMetrics(geometry_length)) return true;
        };
        return false;
    }
    pub fn needsTreeCounts(self: *const List) bool {
        for (self.items) |function| for (function.arguments) |number| {
            if (number.needsTreeCounts()) return true;
        };
        return false;
    }
    pub fn needsRandomBase(self: *const List) bool {
        for (self.items) |function| for (function.arguments) |number| {
            if (number.needsRandomBase()) return true;
        };
        return false;
    }
    pub fn compute(self: *const List, allocator: Allocator, context: math.Context) Allocator.Error!*List {
        return self.computeIn(allocator, context, null);
    }
    /// `compute`, its percentages of the reference box `box`, across and down,
    /// where one is given (CSS Transforms 1 5).
    fn computeIn(self: *const List, allocator: Allocator, context: math.Context, box: ?[2]f64) Allocator.Error!*List {
        var arguments: usize = 0;
        for (self.items) |function| arguments += function.arguments.len;
        const list, const numbers = try create(allocator, self.items.len, arguments);
        var made: usize = 0;
        errdefer {
            for (numbers[0..made]) |number| number.unref();
            list.destroy(arguments);
        }
        for (self.items, list.items) |function, *destination| {
            const own = numbers[made..][0..function.arguments.len];
            for (function.arguments, own, 0..) |argument, *number, i| {
                number.* = if (box) |size| of_box: {
                    var of_argument = context;
                    of_argument.percentage_basis = if (axisOf(function.kind, i)) |axis| size[axis] else null;
                    break :of_box try argument.compute(allocator, of_argument);
                } else try functions.computeArgument(argument, allocator, context);
                made += 1;
            }
            destination.* = .{ .allocator = allocator, .kind = function.kind, .arguments = own, .computed = true };
        }
        return list;
    }
    /// Whether computing would leave this list as it is, one that was made of computed ones.
    pub fn isSettled(self: *const List) bool {
        for (self.items) |function| {
            if (!function.computed) return false;
            for (function.arguments) |number| if (!number.isSettled()) return false;
        }
        return true;
    }
    pub fn serialize(self: *const List, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
        for (self.items, 0..) |function, i| {
            if (i != 0) try out.append(allocator, ' ');
            try function.serialize(out, allocator);
        }
    }
    pub fn serializeResolved(self: *const List, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
        // Transforms 1 §3.2 steps 1–3 / Transforms 2 §2.1: post-multiply
        // in list order. An unresolved reference-box percentage stays typed.
        return serializeMatrix(matrixOf(self.items) orelse return self.serialize(out, allocator), out, allocator);
    }
    /// Whether its matrix is of the box: it has a percentage.
    pub fn needsBox(self: *const List) bool {
        return matrixOf(self.items) == null;
    }
    /// Its matrix for an element whose reference box is `box`, across and down;
    /// null where a calculation cannot be settled.
    pub fn usedMatrix(self: *const List, allocator: Allocator, box: [2]f64) Allocator.Error!?Matrix {
        if (matrixOf(self.items)) |matrix| return matrix;
        const settled = try self.computeIn(allocator, .{}, box);
        defer settled.unref();
        return matrixOf(settled.items);
    }
    /// `serializeResolved` for an element whose reference box is `box`, across
    /// and down.
    pub fn serializeUsed(self: *const List, box: [2]f64, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
        const used = try self.computeIn(allocator, .{}, box);
        defer used.unref();
        return used.serializeResolved(out, allocator);
    }
    fn serializeMatrix(result: Matrix, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
        const two_dimensional = result[2] == 0 and result[3] == 0 and result[6] == 0 and result[7] == 0 and
            result[8] == 0 and result[9] == 0 and result[10] == 1 and result[11] == 0 and result[14] == 0 and result[15] == 1;
        try out.appendSlice(allocator, if (two_dimensional) "matrix(" else "matrix3d(");
        const flat = [6]f64{ result[0], result[1], result[4], result[5], result[12], result[13] };
        const components: []const f64 = if (two_dimensional) &flat else &result;
        for (components, 0..) |number, i| {
            if (i != 0) try out.appendSlice(allocator, ", ");
            try values.appendNumber(number, out, allocator);
        }
        try out.append(allocator, ')');
    }
};

/// The side of the reference box that a percentage is of, as argument `i` of a
/// function of `kind`: 0 its width, 1 its height.
fn axisOf(kind: functions.Kind, i: usize) ?u1 {
    return switch (kind) {
        .translate, .translate3d => if (i < 2) @intCast(i) else null,
        .translateX => 0,
        .translateY => 1,
        else => null,
    };
}

pub fn consumeList(options: properties.ParseOptions, stream: *Stream, legacy: bool) Allocator.Error!?Value {
    if (stream.peek().isIdent("none")) {
        _ = stream.next();
        return Value.kw(.none);
    }
    var items: std.ArrayList(functions.Function) = .empty;
    defer {
        for (items.items) |*function| function.deinit();
        items.deinit(options.allocator);
    }
    while (!stream.atEnd()) {
        var function = (if (legacy) try functions.consumeWithLegacyPerspective(options, stream) else try functions.consume(options, stream)) orelse return null;
        errdefer function.deinit();
        try items.append(options.allocator, function);
    }
    if (items.items.len == 0) return null;
    const result = try List.of(options.allocator, items.items);
    items.clearRetainingCapacity();
    return .{ .transform_list = result };
}

/// The value `text` gives `transform`, when each of its functions is written as
/// scripts write them: its name, and between the brackets numbers of up to 15
/// digits, in px, % or deg or alone, with commas between them. Null for any other
/// text, which `consumeList` reads: an animation library writes this one at each
/// frame, and the grammar takes six times the work of making it (GitHub #918).
///
/// Blink reads such a transform by itself too (CSSParserFastPaths,
/// core/css/parser/css_parser_fast_paths.cc: ParseSimpleTransform). Here what each
/// argument is comes from the grammar's own table (`functions.Kind`), and Debug
/// builds read every such text both ways (properties.checkPlain).
///
/// `was` is the list that the declaration has now, if it has one.
pub fn readPlain(allocator: Allocator, text: []const u8, was: ?*List) Allocator.Error!?owned_room.Over(List) {
    var plain = owned_room.unfilled(Plain);
    if (!plain.read(text, if (was) |list| list.items else &.{})) return null;
    if (was) |list| if (plain.writeOver(list)) |changed| return if (changed) .written else .same;
    return .{ .new = try plain.make(allocator) };
}

/// The functions of a plain text.
const Plain = struct {
    numbers: [16]Number,
    heads: [4]struct { kind: functions.Kind, arguments: u8 },
    used: usize,
    count: usize,

    /// False for a text that is none. `like`: functions that it may have again, in
    /// their places, as an animation's next frame has the last one's.
    fn read(self: *Plain, text: []const u8, like: []const functions.Function) bool {
        var used: usize = 0;
        var count: usize = 0;
        var at: usize = 0;
        while (true) {
            at = skipSpaces(text, at);
            if (at == text.len) break;
            if (count == self.heads.len) return false;
            const kind = kind: {
                if (count < like.len) {
                    const known = @tagName(like[count].kind);
                    if (text.len - at > known.len and text[at + known.len] == '(' and std.mem.eql(u8, text[at..][0..known.len], known)) {
                        at += known.len;
                        break :kind like[count].kind;
                    }
                }
                const name = at;
                while (at < text.len and std.ascii.isAlphanumeric(text[at])) at += 1;
                if (at == text.len or text[at] != '(') return false;
                break :kind functions.Kind.parse(text[name..at]) orelse return false;
            };
            const arity = kind.arity();
            const first = used;
            while (true) {
                at = skipSpaces(text, at + 1);
                if (used == self.numbers.len or used - first == arity.max) return false;
                const decimal = tokens.Decimal.at(text[at..]) orelse return false;
                at += decimal.len;
                const unit = at;
                while (at < text.len and (std.ascii.isAlphabetic(text[at]) or text[at] == '%')) at += 1;
                self.numbers[used] = kind.plainArgument(used - first, decimal.value, text[unit..at]) orelse return false;
                used += 1;
                at = skipSpaces(text, at);
                // Open at its end: CSS Syntax closes it.
                if (at == text.len) return false;
                if (text[at] != ',') break;
            }
            if (text[at] != ')' or used - first < arity.min) return false;
            at += 1;
            self.heads[count] = .{ .kind = kind, .arguments = @intCast(used - first) };
            count += 1;
        }
        self.used = used;
        self.count = count;
        return count != 0;
    }

    fn make(self: *const Plain, allocator: Allocator) Allocator.Error!*List {
        const list, var left = try List.create(allocator, self.count, self.used);
        @memcpy(left, self.numbers[0..self.used]);
        for (list.items, self.heads[0..self.count]) |*function, head| {
            function.* = .{ .allocator = allocator, .kind = head.kind, .arguments = left[0..head.arguments] };
            left = left[head.arguments..];
        }
        return list;
    }

    /// Whether `list` says something else now; null, and nothing is done, when
    /// somebody else has it too, or it has other functions than these.
    fn writeOver(self: *const Plain, list: *List) ?bool {
        if (list.refs.load(.acquire) != 1 or list.items.len != self.count) return null;
        for (list.items, self.heads[0..self.count]) |function, head| {
            if (function.kind != head.kind or function.arguments.len != head.arguments or function.computed) return null;
            // A calculation is somebody's to let go.
            for (function.arguments) |number| if (number != .literal) return null;
        }
        // One after another in the list's own block (`List.create`).
        var changed = false;
        var left = self.numbers[0..self.used];
        for (list.items) |function| {
            for (function.arguments, left[0..function.arguments.len]) |*number, new| {
                changed = changed or !number.eql(new);
                number.* = new;
            }
            left = left[function.arguments.len..];
        }
        return changed;
    }
};

inline fn skipSpaces(text: []const u8, start: usize) usize {
    var at = start;
    while (at < text.len and (text[at] == ' ' or text[at] == '\t')) at += 1;
    return at;
}

/// Both legacy callers share the conversion in the function grammar owner.
pub fn consumeLegacyPerspective(options: properties.ParseOptions, stream: *Stream) Allocator.Error!?Value {
    if (stream.peek().isIdent("none")) {
        _ = stream.next();
        return Value.kw(.none);
    }
    const number = try functions.consumeLegacyPerspectiveLength(options, stream) orelse return null;
    return switch (number) {
        .calculation => |expression| .{ .calculation = expression },
        // Number.consume keeps only absolute lengths as literals; relative
        // lengths already use the shared expression and its capability checks.
        .literal => |literal| .{ .length = values.Length.init(literal.value, values.LengthUnit.fromString(literal.unit.name()).?) },
    };
}

const Part = union(enum) {
    keyword: OriginKeyword,
    number: Number,

    fn unref(self: Part) void {
        if (self == .number) self.number.unref();
    }
    fn eql(self: Part, other: Part) bool {
        if (std.meta.activeTag(self) != std.meta.activeTag(other)) return false;
        return switch (self) {
            .keyword => |keyword| keyword == other.keyword,
            .number => |number| number.eql(other.number),
        };
    }
    fn compute(self: Part, allocator: Allocator, context: math.Context) Allocator.Error!Part {
        return .{ .number = if (self == .number) try self.number.compute(allocator, context) else Number.percent(switch (self.keyword) {
            .left, .top => 0,
            .right, .bottom => 100,
            .center => 50,
        }) };
    }
    fn serialize(self: Part, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
        return switch (self) {
            .keyword => |keyword| out.appendSlice(allocator, keyword.name()),
            .number => |number| number.serialize(out, allocator),
        };
    }
    fn permitsAxis(self: Part, horizontal: bool) bool {
        if (self == .number or self.keyword == .center) return true;
        return if (horizontal) self.keyword == .left or self.keyword == .right else self.keyword == .top or self.keyword == .bottom;
    }
};

pub const Origin = struct {
    allocator: Allocator,
    refs: std.atomic.Value(usize) = .init(1),
    xy: [2]Part = .{ .{ .keyword = .center }, .{ .keyword = .center } },
    z: ?Number = null,

    pub fn ref(self: *Origin) void {
        _ = self.refs.fetchAdd(1, .monotonic);
    }
    pub fn unref(self: *Origin) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        for (self.xy) |part| part.unref();
        if (self.z) |number| number.unref();
        self.allocator.destroy(self);
    }
    pub fn eql(self: *const Origin, other: *const Origin) bool {
        for (self.xy, other.xy) |a, b| if (!a.eql(b)) return false;
        if (self.z) |number| return other.z != null and number.eql(other.z.?);
        return other.z == null;
    }
    pub fn needsUnavailableMetrics(self: *const Origin, geometry_length: bool) bool {
        for (self.xy) |part| if (part == .number and part.number.needsUnavailableMetrics(geometry_length)) return true;
        return if (self.z) |number| number.needsUnavailableMetrics(geometry_length) else false;
    }
    pub fn needsTreeCounts(self: *const Origin) bool {
        for (self.xy) |part| if (part == .number and part.number.needsTreeCounts()) return true;
        return if (self.z) |number| number.needsTreeCounts() else false;
    }
    pub fn needsRandomBase(self: *const Origin) bool {
        for (self.xy) |part| if (part == .number and part.number.needsRandomBase()) return true;
        return if (self.z) |number| number.needsRandomBase() else false;
    }
    pub fn compute(self: *const Origin, allocator: Allocator, context: math.Context) Allocator.Error!*Origin {
        const result = try allocator.create(Origin);
        result.* = .{ .allocator = allocator };
        errdefer result.unref();
        var component_context = context;
        component_context.percentage_basis = null;
        for (self.xy, &result.xy) |part, *destination| destination.* = try part.compute(allocator, component_context);
        if (self.z) |number| result.z = try number.compute(allocator, component_context);
        return result;
    }
    pub fn serialize(self: *const Origin, resolved: bool, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
        return self.serializeComponents(resolved, false, out, allocator);
    }
    pub fn serializeResolved(self: *const Origin, has_box: bool, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
        return self.serializeComponents(true, has_box, out, allocator);
    }
    /// Whether its resolved value is of the box: a part of it is no length.
    pub fn needsBox(self: *const Origin) bool {
        for (self.xy) |part| if (part != .number or part.number != .literal or part.number.literal.unit != .px) return true;
        return false;
    }
    /// `serializeResolved` for an element whose reference box is `box`, across
    /// and down.
    pub fn serializeUsed(self: *const Origin, box: [2]f64, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
        for (self.xy, box, 0..) |part, size, i| {
            if (i != 0) try out.append(allocator, ' ');
            const used = try part.compute(allocator, .{ .percentage_basis = size });
            defer used.unref();
            try used.serialize(out, allocator);
        }
        try self.serializeDepth(true, out, allocator);
    }
    /// Its three lengths in px, for an element whose reference box is `box`,
    /// across and down.
    pub fn usedLengths(self: *const Origin, allocator: Allocator, box: [2]f64) Allocator.Error![3]f64 {
        var out: [3]f64 = .{ 0, 0, if (self.z) |z| if (z == .literal) z.literal.value else 0 else 0 };
        for (self.xy, box, out[0..2]) |part, size, *length| {
            const settled = try part.compute(allocator, .{ .percentage_basis = size });
            defer settled.unref();
            if (settled == .number and settled.number == .literal) length.* = settled.number.literal.value;
        }
        return out;
    }
    fn serializeComponents(self: *const Origin, resolved: bool, has_box: bool, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
        for (self.xy, 0..) |part, i| {
            if (i != 0) try out.append(allocator, ' ');
            if (has_box and part == .number) {
                const number = part.number;
                if (number == .literal and number.literal.unit == .percent and number.literal.value == 0) {
                    try out.appendSlice(allocator, "0px");
                    continue;
                }
                if (number == .calculation and try serializeZeroPercentMath(number.calculation, out, allocator)) continue;
            }
            try part.serialize(out, allocator);
        }
        try self.serializeDepth(resolved, out, allocator);
    }
    fn serializeDepth(self: *const Origin, resolved: bool, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
        if (self.z) |number| {
            // Q14 / Transforms 1 §4: authored zero Z is retained; the
            // resolved value omits a computed zero length.
            if (resolved and number == .literal and number.literal.unit == .px and number.literal.value == 0) return;
            try out.append(allocator, ' ');
            try number.serialize(out, allocator);
        }
    }
};

// Q38 / CSSOM §9, Transforms 1 §5: a zero percentage needs no box size,
// but only generated boxes use this resolved-value path. Inspect the existing
// computed tree before giving the shared evaluator a basis: no missing font,
// viewport, anchor, symbol, random or tree input may acquire a default here.
fn hasOnlyAbsoluteAndZeroPercentLeaves(node: anytype) bool {
    switch (node.tag) {
        .numeric => return switch (node.numeric.unit) {
            .percent => node.numeric.value == 0,
            .number, .px, .cm, .mm, .q, .in, .pt, .pc, .deg, .grad, .rad, .turn, .s, .ms, .hz, .khz, .dpi, .dpcm, .dppx, .x, .fr => true,
            else => false,
        },
        .sum, .product, .negate, .invert, .min, .max, .clamp, .function => {
            for (node.children) |child| if (!hasOnlyAbsoluteAndZeroPercentLeaves(child)) return false;
            return true;
        },
        else => return false,
    }
}

fn serializeZeroPercentMath(expression: *const math.Expression, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!bool {
    if (!expression.computed or !hasOnlyAbsoluteAndZeroPercentLeaves(expression.root)) return false;
    const resolved = try expression.compute(allocator, .{ .percentage_basis = 0 });
    defer resolved.unref();
    try resolved.serialize(out, allocator);
    return true;
}

pub fn serializePerspectiveOrigin(position: *const Position, has_box: bool, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
    if (!has_box or position.data != .computed) return position.serialize(out, allocator);
    for (position.data.computed, 0..) |offset, i| {
        if (i != 0) try out.append(allocator, ' ');
        if (offset.value == .length and offset.value.length.unit == .percent) {
            const percent = if (offset.complement) 100 - offset.value.length.value else offset.value.length.value;
            if (percent == 0) {
                try out.appendSlice(allocator, "0px");
                continue;
            }
        }
        // Position.compute has already expressed calculation complements
        // from the start edge. Literal end-edge offsets retain their flag.
        if (!offset.complement and offset.value == .calculation and
            try serializeZeroPercentMath(offset.value.calculation, out, allocator)) continue;
        try offset.serialize(out, allocator);
    }
}

/// Whether the resolved perspective origin is of the box: an offset of it is no
/// length from the start.
pub fn perspectiveNeedsBox(position: *const Position) bool {
    if (position.data != .computed) return false;
    for (position.data.computed) |offset| if (offset.complement or offset.value != .length or offset.value.length.unit != .px) return true;
    return false;
}

/// The used `perspective-origin` of an element whose reference box is `box`, from its corner across and down; null for one that is no computed
/// position.
pub fn usedPerspectiveOrigin(position: *const Position, allocator: Allocator, box: [2]f64) Allocator.Error!?[2]f64 {
    if (position.data != .computed) return null;
    var out: [2]f64 = undefined;
    for (position.data.computed, box, &out) |offset, size, *used| {
        const from_edge = switch (offset.value) {
            .length => |length| if (length.unit == .percent) length.value * size / 100 else length.value,
            .calculation => |expression| calculated: {
                const computed = try expression.compute(allocator, .{ .percentage_basis = size });
                defer computed.unref();
                break :calculated (computed.computedNumber() orelse return null).value;
            },
            else => return null,
        };
        used.* = if (offset.complement) size - from_edge else from_edge;
    }
    return out;
}

/// `serializePerspectiveOrigin` for an element whose reference box is `box`,
/// across and down.
pub fn serializePerspectiveUsed(position: *const Position, box: [2]f64, out: *std.ArrayList(u8), allocator: Allocator) Allocator.Error!void {
    for (position.data.computed, box, 0..) |offset, size, i| {
        if (i != 0) try out.append(allocator, ' ');
        const from_edge = switch (offset.value) {
            .length => |length| if (length.unit == .percent) length.value * size / 100 else length.value,
            .calculation => |expression| used: {
                const used = try expression.compute(allocator, .{ .percentage_basis = size });
                defer used.unref();
                const number = used.computedNumber() orelse {
                    try offset.serialize(out, allocator);
                    continue;
                };
                break :used number.value;
            },
            else => {
                try offset.serialize(out, allocator);
                continue;
            },
        };
        try values.appendNumber(if (offset.complement) size - from_edge else from_edge, out, allocator);
        try out.appendSlice(allocator, "px");
    }
}

fn consumePart(options: properties.ParseOptions, stream: *Stream) Allocator.Error!?Part {
    const token = stream.peek();
    if (token.token_type == .ident) {
        for ([_]OriginKeyword{ .left, .right, .top, .bottom, .center }) |keyword| {
            if (tokens.nameEql(token.value, keyword.name())) {
                _ = stream.next();
                return .{ .keyword = keyword };
            }
        }
    }
    return .{ .number = try Number.consume(options, stream, .{ .kind = .length_percentage }, true) orelse return null };
}

pub fn consumeOrigin(options: properties.ParseOptions, stream: *Stream) Allocator.Error!?Value {
    // Transforms 1 §4: one/two XY parts, then an optional length Z. A
    // numerical part fixes XY order; only two keywords can be reordered.
    var parts: [2]Part = undefined;
    var count: usize = 0;
    defer for (parts[0..count]) |part| part.unref();
    while (count < 2) {
        parts[count] = try consumePart(options, stream) orelse break;
        count += 1;
    }
    if (count == 0) return null;
    var xy = [2]Part{ .{ .keyword = .center }, .{ .keyword = .center } };
    if (count == 1) {
        xy[if (parts[0].permitsAxis(true)) 0 else 1] = parts[0];
    } else if (parts[0].permitsAxis(true) and parts[1].permitsAxis(false)) {
        xy = parts;
    } else if (parts[0] == .keyword and parts[1] == .keyword and parts[1].permitsAxis(true) and parts[0].permitsAxis(false)) {
        xy = .{ parts[1], parts[0] };
    } else return null;
    var z: ?Number = null;
    defer if (z) |number| number.unref();
    if (count == 2 and !stream.atEnd()) z = try Number.consume(options, stream, .{ .kind = .length }, true) orelse return null;
    const result = try options.allocator.create(Origin);
    result.* = .{ .allocator = options.allocator, .xy = xy, .z = z };
    count = 0;
    z = null; // All references move into the origin.
    return .{ .transform_origin = result };
}

/// Column-major: the element in column c, row r is at c * 4 + r.
pub const Matrix = [16]f64;

/// The current transformation matrix of `items` (Transforms 1 §3.2 steps
/// 1–3 / Transforms 2 §2.1: post-multiplied in list order, each operation
/// composed on its affected terms); null when a function needs the reference
/// box (a translate percentage). The one composition getComputedStyle and
/// matrix interpolation (transform_interpolation.zig) both use.
pub fn matrixOf(items: []const functions.Function) ?Matrix {
    var result = identity();
    for (items) |function| {
        const next = matrixFor(function) orelse return null;
        compose(&result, function, next);
    }
    return result;
}

fn identity() Matrix {
    return .{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 };
}
pub fn multiply(left: Matrix, right: Matrix) Matrix {
    var result: Matrix = @splat(0);
    for (0..4) |column| for (0..4) |row| {
        for (0..4) |k| result[column * 4 + row] += left[k * 4 + row] * right[column * 4 + k];
    };
    return result;
}

/// Q55–57: compose each operation on its affected terms. Design references:
/// Chromium ui/gfx/geometry/{transform.cc,matrix44.cc}. Generic matrix
/// concatenation deliberately keeps zero products, including infinity * 0.
fn compose(result: *Matrix, function: functions.Function, next: Matrix) void {
    switch (function.kind) {
        .scale, .scaleX, .scaleY, .scaleZ, .scale3d => {
            const columns: []const usize = switch (function.kind) {
                .scale => &.{ 0, 1 },
                .scaleX => &.{0},
                .scaleY => &.{1},
                .scaleZ => &.{2},
                .scale3d => &.{ 0, 1, 2 },
                else => invariant.fail(@src(), "only the scale kinds reach this prong"),
            };
            for (columns) |column| for (0..4) |row| {
                result[column * 4 + row] *= next[column * 4 + column];
            };
        },
        .translate, .translateX, .translateY, .translateZ, .translate3d => {
            for (0..4) |row| {
                var offset = result[row] * next[12] + result[4 + row] * next[13];
                if (next[14] != 0) offset += result[8 + row] * next[14];
                result[12 + row] = offset + result[12 + row];
            }
        },
        .rotate, .rotateX, .rotateY, .rotateZ => {
            const pair: [2]usize = switch (function.kind) {
                .rotate, .rotateZ => .{ 0, 1 },
                .rotateX => .{ 1, 2 },
                .rotateY => .{ 0, 2 },
                else => invariant.fail(@src(), "only the rotate kinds reach this prong"),
            };
            const p = pair[0];
            const q = pair[1];
            if (next[p * 4 + p] == 1 and next[p * 4 + q] == 0) return;
            const left = result.*;
            for (0..4) |row| {
                result[p * 4 + row] = left[p * 4 + row] * next[p * 4 + p] + left[q * 4 + row] * next[p * 4 + q];
                result[q * 4 + row] = left[p * 4 + row] * next[q * 4 + p] + left[q * 4 + row] * next[q * 4 + q];
            }
        },
        .skew, .skewX, .skewY => {
            var nonzero_angle = false;
            for (function.arguments) |number| nonzero_angle = nonzero_angle or number.literal.value != 0;
            if (!nonzero_angle) return;
            const left = result.*;
            for (0..4) |row| {
                result[row] = left[row] + left[4 + row] * next[1];
                result[4 + row] = left[row] * next[4] + left[4 + row];
            }
        },
        .perspective => if (function.arguments.len != 0) {
            for (0..4) |row| result[8 + row] += result[12 + row] * next[11];
        },
        .rotate3d => {
            // Transforms 2 §12.2 / Q68: an axis that cannot be normalized
            // applies no operation, including no generic zero products.
            if (function.arguments[0].literal.value == 0 and function.arguments[1].literal.value == 0 and function.arguments[2].literal.value == 0) return;
            result.* = multiply(result.*, next);
        },
        .matrix, .matrix3d => result.* = multiply(result.*, next),
    }
}

/// Design reference: Chromium Matrix44 and SinCosDegrees. Exact quadrants
/// avoid inventing tiny rotations; skew intentionally uses the raw tangent.
/// Q68/Q69: rotate3d instead follows WebKit's TransformationMatrix::rotate3d,
/// Source/WebCore/platform/graphics/transforms/TransformationMatrix.cpp at
/// f9a95765137320ced3ec8b9586bf7abfaaae9abf (design, not copied code).
/// About x, y or z it is rotateX(), rotateY() or rotateZ(), with their exact
/// quadrants: whole turns that an animation adds up change nothing.
/// Keep raw angles, epsilon snapping and positive-principal construction;
/// generic multiplication and Crane's shared number precision then apply.
fn rotation(x_raw: f64, y_raw: f64, z_raw: f64, degrees_raw: f64, arbitrary_axis: bool) Matrix {
    const scale = @max(@abs(x_raw), @abs(y_raw), @abs(z_raw));
    if (scale == 0) return identity();
    var x = x_raw / scale;
    var y = y_raw / scale;
    var z = z_raw / scale;
    const norm = @sqrt(x * x + y * y + z * z);
    x /= norm;
    y /= norm;
    z /= norm;
    if (arbitrary_axis and (x == 1 or y == 1 or z == 1)) {
        const axis: usize = if (x == 1) 0 else if (y == 1) 1 else 2;
        const sine, const cosine = turnOf(degrees_raw);
        return principalRotation(axis, if (@abs(sine) < std.math.floatEps(f64)) 0 else sine, if (@abs(cosine) < std.math.floatEps(f64)) 0 else cosine);
    }
    const degrees = if (arbitrary_axis) degrees_raw else @mod(degrees_raw, 360);
    const radians = degrees * (std.math.pi / 180.0);
    var sine = if (arbitrary_axis) @sin(radians) else if (degrees == 0 or degrees == 180) 0 else if (degrees == 90) 1 else if (degrees == 270) -1 else @sin(radians);
    var cosine = if (arbitrary_axis) @cos(radians) else if (degrees == 90 or degrees == 270) 0 else if (degrees == 0) 1 else if (degrees == 180) -1 else @cos(radians);
    if (arbitrary_axis) {
        if (@abs(sine) < std.math.floatEps(f64)) sine = 0;
        if (@abs(cosine) < std.math.floatEps(f64)) cosine = 0;
    }
    const complement = 1 - cosine;
    return .{
        cosine + x * x * complement,   y * x * complement + z * sine, z * x * complement - y * sine, 0,
        x * y * complement - z * sine, cosine + y * y * complement,   z * y * complement + x * sine, 0,
        x * z * complement + y * sine, y * z * complement - x * sine, cosine + z * z * complement,   0,
        0,                             0,                             0,                             1,
    };
}

/// The sine and the cosine of `degrees`, exact at each quarter of a turn.
fn turnOf(degrees: f64) struct { f64, f64 } {
    const turn = @mod(degrees, 360);
    if (turn == 0) return .{ 0, 1 };
    if (turn == 90) return .{ 1, 0 };
    if (turn == 180) return .{ 0, -1 };
    if (turn == 270) return .{ -1, 0 };
    const radians = degrees * (std.math.pi / 180.0);
    return .{ @sin(radians), @cos(radians) };
}

fn principalRotation(axis: usize, sine: f64, cosine: f64) Matrix {
    const pairs = [3][2]usize{ .{ 1, 2 }, .{ 0, 2 }, .{ 0, 1 } };
    const p = pairs[axis][0];
    const q = pairs[axis][1];
    const oriented_sine = if (axis == 1) -sine else sine;
    var result = identity();
    result[p * 4 + p] = cosine;
    result[q * 4 + q] = cosine;
    result[p * 4 + q] = oriented_sine;
    result[q * 4 + p] = -oriented_sine;
    return result;
}

fn matrixFor(function: functions.Function) ?Matrix {
    var arguments: [16]f64 = undefined;
    for (function.arguments, 0..) |number, i| {
        if (number != .literal) return null;
        const literal = number.literal;
        arguments[i] = switch (literal.unit) {
            .number, .px, .deg => literal.value,
            .percent => if (literal.value == 0) 0 else return null,
            else => return null,
        };
    }
    const a = arguments[0..function.arguments.len];
    var result = identity();
    // Transforms 1 §12 / Transforms 2 §16, column-major coordinates.
    switch (function.kind) {
        .matrix => for ([_]usize{ 0, 1, 4, 5, 12, 13 }, a) |index, number| {
            result[index] = number;
        },
        .matrix3d => @memcpy(&result, a),
        .translate => {
            result[12] = a[0];
            if (a.len == 2) result[13] = a[1];
        },
        .translateX => result[12] = a[0],
        .translateY => result[13] = a[0],
        .translateZ => result[14] = a[0],
        .translate3d => @memcpy(result[12..15], a),
        .scale => {
            result[0] = a[0];
            result[5] = if (a.len == 2) a[1] else a[0];
        },
        .scaleX => result[0] = a[0],
        .scaleY => result[5] = a[0],
        .scaleZ => result[10] = a[0],
        .scale3d => {
            result[0] = a[0];
            result[5] = a[1];
            result[10] = a[2];
        },
        .rotate, .rotateZ => return rotation(0, 0, 1, a[0], false),
        .rotateX => return rotation(1, 0, 0, a[0], false),
        .rotateY => return rotation(0, 1, 0, a[0], false),
        .rotate3d => return rotation(a[0], a[1], a[2], a[3], true),
        .skew => {
            result[4] = @tan(a[0] * (std.math.pi / 180.0));
            if (a.len == 2) result[1] = @tan(a[1] * (std.math.pi / 180.0));
        },
        .skewX => result[4] = @tan(a[0] * (std.math.pi / 180.0)),
        .skewY => result[1] = @tan(a[0] * (std.math.pi / 180.0)),
        // Transforms 2 §12.3: the used depth is at least 1px. none is
        // infinity and therefore leaves the identity matrix unchanged.
        .perspective => if (a.len != 0) {
            result[11] = -1 / @max(a[0], 1);
        },
    }
    return result;
}
