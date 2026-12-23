//! What an XPath 1.0 expression is once it is parsed (specs/w3c/REC-xpath-19991116.md; GitHub #883).
//!
//! XPath's types are the grammar's and the function library's to say (sections 3 and 4; a variable has no binding here), so each
//! expression says its own. It says too what it asks of the context beside the context node (section 1: the context position and
//! the context size), because that decides how a step's predicate is asked: one that asks for the node alone, or for its position,
//! is asked of each node as the walk comes to it, and only `last()` needs the nodes counted first.
//!
//! The parser (parser.zig) makes these in one arena, and nothing changes them. A chain of operators of one precedence is a list and
//! no tree: `1 + 1 + ...` may be as long as a page likes, and nothing here calls itself for each of its terms.
const std = @import("std");

/// Section 2.2, by the names it gives them with `_` for `-` (`axisNamed`).
pub const Axis = enum { child, descendant, parent, ancestor, following_sibling, preceding_sibling, following, preceding, attribute, namespace, self, descendant_or_self, ancestor_or_self };

pub const Type = enum { number, string, boolean, nodes };

/// What an expression needs of the context, the least first.
pub const Needs = enum(u8) {
    node,
    position,
    size,

    pub fn with(self: Needs, other: Needs) Needs {
        return if (@backingInt(self) >= @backingInt(other)) self else other;
    }
};

pub const Comparison = enum {
    eq,
    ne,
    lt,
    le,
    gt,
    ge,

    /// The comparison that holds of (b, a) where this one holds of (a, b).
    pub fn mirrored(self: Comparison) Comparison {
        return switch (self) {
            .eq, .ne => self,
            .lt => .gt,
            .le => .ge,
            .gt => .lt,
            .ge => .le,
        };
    }

    pub fn ofNumbers(self: Comparison, a: f64, b: f64) bool {
        return switch (self) {
            .eq => a == b,
            .ne => a != b,
            .lt => a < b,
            .le => a <= b,
            .gt => a > b,
            .ge => a >= b,
        };
    }
};

pub const Arithmetic = enum {
    add,
    sub,
    mul,
    div,
    mod,

    pub fn of(self: Arithmetic, a: f64, b: f64) f64 {
        return switch (self) {
            .add => a + b,
            .sub => a - b,
            .mul => a * b,
            .div => a / b,
            // Section 3.5: the remainder of a TRUNCATING division.
            .mod => if (b == 0 or std.math.isInf(a)) std.math.nan(f64) else if (std.math.isInf(b)) a else @rem(a, b),
        };
    }
};

/// The core function library (section 4).
pub const Function = enum {
    last,
    position,
    count,
    id,
    local_name,
    namespace_uri,
    name,
    string,
    concat,
    starts_with,
    contains,
    substring_before,
    substring_after,
    substring,
    string_length,
    normalize_space,
    translate,
    boolean,
    not,
    true,
    false,
    lang,
    number,
    sum,
    floor,
    ceiling,
    round,

    /// How many arguments it takes, and what it gives.
    pub const Signature = struct { least: usize, most: usize = 0, gives: Type };

    pub fn signature(self: Function) Signature {
        return switch (self) {
            .last, .position => .{ .least = 0, .most = 0, .gives = .number },
            .count, .sum, .floor, .ceiling, .round => .{ .least = 1, .most = 1, .gives = .number },
            .number, .string_length => .{ .least = 0, .most = 1, .gives = .number },
            .id => .{ .least = 1, .most = 1, .gives = .nodes },
            .local_name, .namespace_uri, .name, .string, .normalize_space => .{ .least = 0, .most = 1, .gives = .string },
            .concat => .{ .least = 2, .most = std.math.maxInt(usize), .gives = .string },
            .substring_before, .substring_after => .{ .least = 2, .most = 2, .gives = .string },
            .substring => .{ .least = 2, .most = 3, .gives = .string },
            .translate => .{ .least = 3, .most = 3, .gives = .string },
            .starts_with, .contains => .{ .least = 2, .most = 2, .gives = .boolean },
            .boolean, .not, .lang => .{ .least = 1, .most = 1, .gives = .boolean },
            .true, .false => .{ .least = 0, .most = 0, .gives = .boolean },
        };
    }

    /// The function called `text`; null for a name the library does not have.
    pub fn named(text: []const u8) ?Function {
        inline for (comptime std.enums.values(Function)) |function| if (std.mem.eql(u8, text, comptime dashed(@tagName(function)))) return function;
        return null;
    }
};

/// `name` as XPath writes it.
fn dashed(comptime name: []const u8) *const [name.len]u8 {
    comptime {
        var out: [name.len]u8 = undefined;
        for (name, 0..) |c, i| out[i] = if (c == '_') '-' else c;
        const final = out;
        return &final;
    }
}

/// The axis called `text` (section 2.2).
pub fn axisNamed(text: []const u8) ?Axis {
    inline for (comptime std.enums.values(Axis)) |axis| if (std.mem.eql(u8, text, comptime dashed(@tagName(axis)))) return axis;
    return null;
}

/// Section 2.3 node tests.
pub const Test = union(enum) {
    any,
    text,
    comment,
    /// Blink's and WebKit's Step take an empty target for none.
    pi: ?[]const u8,
    name: NameTest,
};

pub const NameTest = struct {
    local: []const u8,
    /// What the prefix stands for, from the resolver; null: there is none.
    namespace: ?[]const u8 = null,
    /// `*`, or `prefix:*`.
    wildcard: bool = false,
};

/// One predicate of a step or of a filter, by what is needed to say whether it holds (section 2.4).
pub const Predicate = union(enum) {
    /// It holds of a node or not, wherever the node stands.
    node: *const Expr,
    /// A number written down, from 1 up: the node at that position.
    nth: usize,
    /// It asks for the position, or is a number, which is compared with it.
    position: *const Expr,
    /// `last()` itself.
    last,
    /// It asks for the size: every node of the axis that the predicates before it keep is counted first.
    size: *const Expr,

    pub fn of(expr: *const Expr) Predicate {
        if (expr.what == .number) {
            const n = expr.what.number;
            if (n >= 1 and n <= std.math.maxInt(u32) and n == @floor(n)) return .{ .nth = @intFromFloat(n) };
        }
        if (expr.what == .call and expr.what.call.function == .last) return .last;
        if (expr.needs == .size) return .{ .size = expr };
        // "If the result is a number, the result will be converted to true if the number is equal to the context position".
        if (expr.needs == .position or expr.type == .number) return .{ .position = expr };
        return .{ .node = expr };
    }

    pub fn countsAll(self: Predicate) bool {
        return self == .last or self == .size;
    }
};

pub const Step = struct {
    axis: Axis,
    test_node: Test,
    predicates: []const Predicate = &.{},
    way: Way = .streamed,
    /// The step's own place in what an evaluation keeps for each step (evaluation.Kept).
    number: u32 = 0,
    /// The text that the first predicate asks an attribute `id` to be, when it does: `*[@id = 'main']`.
    id: ?[]const u8 = null,

    /// How its predicates are asked.
    pub const Way = enum {
        /// Of each node as the walk comes to it.
        streamed,
        /// Of a list of the nodes: one of them asks how many there are, or more ask for a position than a walk counts for.
        listed,
        /// As the walk comes to each, and the axis is `descendant` while a node's position is among its parent's children:
        /// `//x[2]` is each parent's second `x` (section 2.5), found in one walk of the tree.
        among_siblings,
    };
};

pub const Path = struct {
    /// What gives the nodes it starts from; null: the context node, or the root of its tree when the path is absolute.
    start: ?*const Expr = null,
    absolute: bool = false,
    steps: []const Step,
    short: Short = .none,

    /// Paths of one step with no predicate, which most predicates are made of. They are answered with no list.
    pub const Short = enum {
        none,
        /// `.`
        itself,
        /// `@name`
        attribute,
        /// `text()`
        text,
    };

    pub fn shortOf(path: *const Path) Short {
        if (path.start != null or path.absolute or path.steps.len != 1) return .none;
        const step = &path.steps[0];
        if (step.predicates.len != 0) return .none;
        return switch (step.axis) {
            .self => if (step.test_node == .any) .itself else .none,
            .attribute => if (step.test_node == .name and !step.test_node.name.wildcard) .attribute else .none,
            .child => if (step.test_node == .text) .text else .none,
            else => .none,
        };
    }
};

pub const Expr = struct {
    what: What,
    type: Type,
    needs: Needs = .node,

    pub const What = union(enum) {
        number: f64,
        /// A literal; and a variable reference, which has no binding here. Section 3.1 makes that an error. Blink and WebKit
        /// (VariableReference::evaluate) give "" for one, and Gecko throws.
        string: []const u8,
        /// Unary minus.
        negative: *const Expr,
        /// `or`.
        any: []const *const Expr,
        /// `and`.
        all: []const *const Expr,
        comparison: Comparisons,
        arithmetic: Operations,
        /// `|`.
        merged: []const *const Expr,
        call: Call,
        path: Path,
        /// A primary expression with predicates (section 3.3).
        filter: Filter,
    };

    /// `first`, and each comparison of what came out before with the next operand.
    pub const Comparisons = struct {
        first: *const Expr,
        rest: []const Link,

        pub const Link = struct { op: Comparison, right: *const Expr };
    };

    pub const Operations = struct {
        first: *const Expr,
        rest: []const Link,

        pub const Link = struct { op: Arithmetic, right: *const Expr };
    };

    pub const Call = struct { function: Function, arguments: []const *const Expr };
    pub const Filter = struct { of: *const Expr, predicates: []const Predicate };
};

const testing = std.testing;

test "a function and an axis are found by the names XPath gives them" {
    try testing.expectEqual(Function.normalize_space, Function.named("normalize-space").?);
    try testing.expectEqual(Function.last, Function.named("last").?);
    try testing.expect(Function.named("normalize_space") == null);
    try testing.expect(Function.named("") == null);
    try testing.expectEqual(Axis.descendant_or_self, axisNamed("descendant-or-self").?);
    try testing.expect(axisNamed("descendant_or_self") == null);
}

test "a predicate is of the kind that its expression asks for" {
    const nth: Expr = .{ .what = .{ .number = 3 }, .type = .number };
    try testing.expectEqual(Predicate{ .nth = 3 }, Predicate.of(&nth));
    for ([_]f64{ 0, -1, 1.5, std.math.nan(f64), std.math.inf(f64) }) |n| {
        const never: Expr = .{ .what = .{ .number = n }, .type = .number };
        try testing.expectEqual(Predicate{ .position = &never }, Predicate.of(&never));
    }
    const last: Expr = .{ .what = .{ .call = .{ .function = .last, .arguments = &.{} } }, .type = .number, .needs = .size };
    try testing.expectEqual(Predicate.last, Predicate.of(&last));
    const less: Expr = .{ .what = .{ .negative = &last }, .type = .number, .needs = .size };
    try testing.expectEqual(Predicate{ .size = &less }, Predicate.of(&less));
    // A number that is worked out is a position still.
    const counted: Expr = .{ .what = .{ .call = .{ .function = .string_length, .arguments = &.{} } }, .type = .number };
    try testing.expectEqual(Predicate{ .position = &counted }, Predicate.of(&counted));
    const text: Expr = .{ .what = .{ .string = "a" }, .type = .string };
    try testing.expectEqual(Predicate{ .node = &text }, Predicate.of(&text));
}
