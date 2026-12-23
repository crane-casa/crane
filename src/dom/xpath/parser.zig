//! The XPath 1.0 grammar (specs/w3c/REC-xpath-19991116.md sections 2, 3 and 3.7), to the expressions of expression.zig.
//!
//! No node is read here, and no script runs but the namespace resolver's, which a name with a prefix asks for.
const std = @import("std");
const infra = @import("infra");
const forms = @import("expression.zig");
const Allocator = std.mem.Allocator;
const List = infra.List;
const Axis = forms.Axis;
const Expr = forms.Expr;
const Needs = forms.Needs;
const Path = forms.Path;
const Predicate = forms.Predicate;
const Step = forms.Step;
const Test = forms.Test;
const work_counts = @import("../work_counts.zig");

/// Who says which namespace a prefix stands for (an XPathNSResolver). What it answers is `allocator`'s.
pub const Resolver = struct {
    context: *anyopaque,
    lookup: *const fn (context: *anyopaque, prefix: []const u8, allocator: Allocator) anyerror![]const u8,
};

/// An expression and all that it is made of.
pub const Compiled = struct {
    arena: std.heap.ArenaAllocator,
    expression: *const Expr,
    /// The text, its own copy.
    source: []const u8,
    /// How many steps it has, in all its paths (`Step.number`).
    steps: u32,
    /// The resolver was asked what a prefix stands for: the text alone does not say what the expression is.
    asked_resolver: bool,

    /// `source` compiled: error.SyntaxError, error.NamespaceError for a prefix that nobody or nothing is behind, or what the
    /// resolver throws. The text is copied.
    pub fn parse(allocator: Allocator, source: []const u8, resolver: ?Resolver) anyerror!Compiled {
        work_counts.add(.xpath_compiles);
        var arena: std.heap.ArenaAllocator = .init(allocator);
        errdefer arena.deinit();
        const memory = arena.allocator();
        var parser: Parser = .{ .allocator = memory, .source = try memory.dupe(u8, source), .resolver = resolver };
        try parser.advance();
        const whole = try parser.expression(0);
        if (parser.token.kind != .end) return error.SyntaxError;
        // The arena as it is now: the parser's allocations are in it.
        return .{ .arena = arena, .expression = whole, .source = parser.source, .steps = parser.steps, .asked_resolver = parser.asked_resolver };
    }

    pub fn deinit(self: *Compiled) void {
        self.arena.deinit();
    }
};

// Section 3.7: the lexer returns the longest tokens; the parser tells operator names from node tests by where they stand.
const Token = struct {
    kind: enum { end, name, variable, number, string, slash, slash2, dot, dot2, at, axis, lp, rp, lb, rb, comma, star, plus, minus, eq, ne, lt, le, gt, ge, pipe },
    text: []const u8 = "",
};

const Parser = struct {
    allocator: Allocator,
    source: []const u8,
    offset: usize = 0,
    token: Token = .{ .kind = .end },
    depth: usize = 0,
    steps: u32 = 0,
    resolver: ?Resolver,
    asked_resolver: bool = false,

    fn advance(p: *Parser) anyerror!void {
        while (p.offset < p.source.len and xmlSpace(p.source[p.offset])) p.offset += 1;
        const start = p.offset;
        if (start == p.source.len) {
            p.token = .{ .kind = .end };
            return;
        }
        const c = p.source[start];
        p.offset += 1;
        const pair = p.source[start..@min(start + 2, p.source.len)];
        inline for (.{ .{ "//", .slash2 }, .{ "..", .dot2 }, .{ "::", .axis }, .{ "!=", .ne }, .{ "<=", .le }, .{ ">=", .ge } }) |entry| {
            if (std.mem.eql(u8, pair, entry[0])) {
                p.offset += 1;
                p.token = .{ .kind = entry[1], .text = pair };
                return;
            }
        }
        if (c == '\'' or c == '"') {
            while (p.offset < p.source.len and p.source[p.offset] != c) p.offset += 1;
            if (p.offset == p.source.len) return error.SyntaxError;
            p.token = .{ .kind = .string, .text = p.source[start + 1 .. p.offset] };
            p.offset += 1;
            return;
        }
        if (std.ascii.isDigit(c) or (c == '.' and p.offset < p.source.len and std.ascii.isDigit(p.source[p.offset]))) {
            var dot = c == '.';
            while (p.offset < p.source.len) {
                const next = p.source[p.offset];
                if (std.ascii.isDigit(next)) {
                    p.offset += 1;
                    continue;
                }
                if (next == '.' and !dot) {
                    dot = true;
                    p.offset += 1;
                    continue;
                }
                break;
            }
            p.token = .{ .kind = .number, .text = p.source[start..p.offset] };
            return;
        }
        if (c == '$') {
            // Section 3.7 [36] VariableReference ::= '$' QName, the QName lexed as a node test's is, with nothing between it and
            // '$' (WebKit's and Blink's lexQName after '$'; a space there is an error in all three browsers).
            p.token = .{ .kind = .variable, .text = try p.qname(false) };
            return;
        }
        if (c >= 0x80 or std.ascii.isAlphabetic(c) or c == '_') {
            p.offset = start;
            p.token = .{ .kind = .name, .text = try p.qname(true) };
            return;
        }
        p.token = .{ .kind = switch (c) {
            '/' => .slash,
            '.' => .dot,
            '@' => .at,
            '(' => .lp,
            ')' => .rp,
            '[' => .lb,
            ']' => .rb,
            ',' => .comma,
            '*' => .star,
            '+' => .plus,
            '-' => .minus,
            '=' => .eq,
            '<' => .lt,
            '>' => .gt,
            '|' => .pipe,
            else => return error.SyntaxError,
        }, .text = p.source[start..p.offset] };
    }

    /// The QName at the current offset (section 3.7 [37] and [36]); `*` may be the local part only of a node test's.
    fn qname(p: *Parser, star_local: bool) ![]const u8 {
        const start = p.offset;
        try p.ncname();
        const prefix_end = p.offset;
        // Section 3.7 [37], as the browsers read it: Blink and WebKit skip XML space around a QName's colon, while the axis
        // separator stays "::".
        while (p.offset < p.source.len and xmlSpace(p.source[p.offset])) p.offset += 1;
        if (p.offset < p.source.len and p.source[p.offset] == ':' and !(p.offset + 1 < p.source.len and p.source[p.offset + 1] == ':')) {
            const colon = p.offset;
            p.offset += 1;
            while (p.offset < p.source.len and xmlSpace(p.source[p.offset])) p.offset += 1;
            const local_start = p.offset;
            if (star_local and p.offset < p.source.len and p.source[p.offset] == '*') p.offset += 1 else try p.ncname();
            return if (colon == prefix_end and local_start == colon + 1)
                p.source[start..p.offset]
            else
                try std.fmt.allocPrint(p.allocator, "{s}:{s}", .{ p.source[start..prefix_end], p.source[local_start..p.offset] });
        }
        return p.source[start..prefix_end];
    }

    fn ncname(p: *Parser) !void {
        var first = true;
        while (p.offset < p.source.len) {
            const len = std.unicode.utf8ByteSequenceLength(p.source[p.offset]) catch return error.SyntaxError;
            if (p.offset + len > p.source.len) return error.SyntaxError;
            const cp = std.unicode.utf8Decode(p.source[p.offset..][0..len]) catch return error.SyntaxError;
            const allowed = if (first) nameStart(cp) else nameStart(cp) or cp == '-' or cp == '.' or (cp >= '0' and cp <= '9') or cp == 0xb7 or (cp >= 0x300 and cp <= 0x36f) or (cp >= 0x203f and cp <= 0x2040);
            if (!allowed) break;
            p.offset += len;
            first = false;
        }
        if (first) return error.SyntaxError;
    }

    fn make(p: *Parser, value: Expr) !*const Expr {
        const expr = try p.allocator.create(Expr);
        expr.* = value;
        return expr;
    }

    fn consume(p: *Parser, kind: @TypeOf(p.token.kind)) !void {
        if (p.token.kind != kind) return error.SyntaxError;
        try p.advance();
    }

    /// Sections 3.3 to 3.5, productions [18] and [21] to [27]: operators of `minimum` precedence and more. A union binds closer
    /// than a unary minus.
    ///
    /// `depth` bounds NESTING - parentheses, predicates, arguments, unary minus, an operand of a closer operator - which is all
    /// that this and an evaluation call themselves for: a chain of one precedence is a list, however long it is.
    fn expression(p: *Parser, minimum: u8) anyerror!*const Expr {
        if (p.depth >= 256) return error.SyntaxError;
        p.depth += 1;
        defer p.depth -= 1;
        var left = if (p.token.kind == .minus) negative: {
            try p.advance();
            const operand = try p.expression(6);
            break :negative try p.make(.{ .what = .{ .negative = operand }, .type = .number, .needs = operand.needs });
        } else try p.path();
        while (Operator.of(p.token)) |operator| {
            if (operator.precedence < minimum) break;
            left = switch (operator.what) {
                .any => try p.operands(left, 0, .any, .boolean),
                .all => try p.operands(left, 1, .all, .boolean),
                .merge => try p.operands(left, 7, .merged, .nodes),
                .compare => try p.links(Expr.Comparisons, left, operator.precedence, .comparison, .boolean),
                .compute => try p.links(Expr.Operations, left, operator.precedence, .arithmetic, .number),
            };
        }
        return left;
    }

    /// `first` and the operands of every operator of `precedence` from here on, all of them the same one.
    fn operands(p: *Parser, first: *const Expr, precedence: u8, comptime kind: std.meta.Tag(Expr.What), comptime gives: forms.Type) anyerror!*const Expr {
        var all = List(*const Expr).init(p.allocator);
        defer all.deinit();
        try all.append(first);
        var needs = first.needs;
        while (Operator.of(p.token)) |operator| {
            if (operator.precedence != precedence) break;
            try p.advance();
            const operand = try p.expression(precedence + 1);
            needs = needs.with(operand.needs);
            try all.append(operand);
        }
        return p.make(.{ .what = @unionInit(Expr.What, @tagName(kind), try all.toOwnedSlice()), .type = gives, .needs = needs });
    }

    /// `first` and every operator of `precedence` from here on, each with its right operand.
    fn links(p: *Parser, comptime Chain: type, first: *const Expr, precedence: u8, comptime kind: std.meta.Tag(Expr.What), comptime gives: forms.Type) anyerror!*const Expr {
        var rest = List(Chain.Link).init(p.allocator);
        defer rest.deinit();
        var needs = first.needs;
        while (Operator.of(p.token)) |operator| {
            if (operator.precedence != precedence) break;
            try p.advance();
            const right = try p.expression(precedence + 1);
            needs = needs.with(right.needs);
            try rest.append(.{ .op = if (Chain == Expr.Comparisons) operator.what.compare else operator.what.compute, .right = right });
        }
        return p.make(.{ .what = @unionInit(Expr.What, @tagName(kind), .{ .first = first, .rest = try rest.toOwnedSlice() }), .type = gives, .needs = needs });
    }

    fn path(p: *Parser) anyerror!*const Expr {
        var steps = List(Step).init(p.allocator);
        defer steps.deinit();
        var made: Path = .{ .steps = &.{} };
        if (p.token.kind == .slash or p.token.kind == .slash2) {
            made.absolute = true;
            const descendant_path = p.token.kind == .slash2;
            try p.advance();
            if (descendant_path) try steps.append(p.numbered(.{ .axis = .descendant_or_self, .test_node = .any }));
            if (isStep(p.token)) try appendStep(&steps, try p.step()) else if (descendant_path) return error.SyntaxError;
        } else {
            const saved = p.*;
            var is_primary = p.token.kind == .variable or p.token.kind == .string or p.token.kind == .number or p.token.kind == .lp;
            if (p.token.kind == .name) {
                const name = p.token.text;
                try p.advance();
                is_primary = p.token.kind == .lp and !nodeTypeName(name);
                p.* = saved;
            }
            if (is_primary) {
                var start = try p.primary();
                const filters = try p.predicates();
                if (filters.len != 0) start = try p.make(.{ .what = .{ .filter = .{ .of = start, .predicates = filters } }, .type = .nodes, .needs = start.needs });
                if (p.token.kind != .slash and p.token.kind != .slash2) return start;
                made.start = start;
            } else try steps.append(try p.step());
        }
        while (p.token.kind == .slash or p.token.kind == .slash2) {
            const descendant_path = p.token.kind == .slash2;
            try p.advance();
            if (descendant_path) try steps.append(p.numbered(.{ .axis = .descendant_or_self, .test_node = .any }));
            try appendStep(&steps, try p.step());
        }
        made.steps = try steps.toOwnedSlice();
        made.short = made.shortOf();
        return p.make(.{ .what = .{ .path = made }, .type = .nodes, .needs = if (made.start) |start| start.needs else .node });
    }

    fn numbered(p: *Parser, step_: Step) Step {
        var out = step_;
        out.number = p.steps;
        p.steps += 1;
        return out;
    }

    fn primary(p: *Parser) anyerror!*const Expr {
        const token = p.token;
        try p.advance();
        switch (token.kind) {
            .string => return p.make(.{ .what = .{ .string = token.text }, .type = .string }),
            .variable => return p.make(.{ .what = .{ .string = "" }, .type = .string }),
            .number => return p.make(.{ .what = .{ .number = std.fmt.parseFloat(f64, token.text) catch return error.SyntaxError }, .type = .number }),
            .lp => {
                const result = try p.expression(0);
                try p.consume(.rp);
                return result;
            },
            .name => {
                try p.consume(.lp);
                var arguments = List(*const Expr).init(p.allocator);
                defer arguments.deinit();
                var needs: Needs = .node;
                if (p.token.kind != .rp) {
                    while (true) {
                        const argument = try p.expression(0);
                        needs = needs.with(argument.needs);
                        try arguments.append(argument);
                        if (p.token.kind != .comma) break;
                        try p.advance();
                    }
                }
                try p.consume(.rp);
                const function = forms.Function.named(token.text) orelse return error.SyntaxError;
                const signature = function.signature();
                if (arguments.len < signature.least or arguments.len > signature.most) return error.SyntaxError;
                needs = needs.with(switch (function) {
                    .last => .size,
                    .position => .position,
                    else => .node,
                });
                return p.make(.{ .what = .{ .call = .{ .function = function, .arguments = try arguments.toOwnedSlice() } }, .type = signature.gives, .needs = needs });
            },
            else => return error.SyntaxError,
        }
    }

    fn step(p: *Parser) anyerror!Step {
        if (p.token.kind == .dot or p.token.kind == .dot2) {
            const axis: Axis = if (p.token.kind == .dot) .self else .parent;
            try p.advance();
            return p.numbered(.{ .axis = axis, .test_node = .any });
        }
        var axis: Axis = .child;
        if (p.token.kind == .at) {
            axis = .attribute;
            try p.advance();
        } else if (p.token.kind == .name) {
            const saved = p.*;
            const name = p.token.text;
            try p.advance();
            if (p.token.kind == .axis) {
                axis = forms.axisNamed(name) orelse return error.SyntaxError;
                try p.advance();
            } else p.* = saved;
        }
        var test_node: Test = undefined;
        if (p.token.kind == .star) {
            test_node = .{ .name = .{ .local = "*", .wildcard = true } };
            try p.advance();
        } else if (p.token.kind == .name) {
            const name = p.token.text;
            try p.advance();
            if (p.token.kind == .lp) {
                if (!nodeTypeName(name)) return error.SyntaxError;
                try p.advance();
                if (std.mem.eql(u8, name, "processing-instruction")) {
                    var target: ?[]const u8 = null;
                    if (p.token.kind == .string) {
                        target = p.token.text;
                        try p.advance();
                    }
                    test_node = .{ .pi = target };
                } else test_node = if (std.mem.eql(u8, name, "node")) .any else if (std.mem.eql(u8, name, "text")) .text else .comment;
                try p.consume(.rp);
            } else if (std.mem.indexOfScalar(u8, name, ':')) |colon| {
                const resolver = p.resolver orelse return error.NamespaceError;
                p.asked_resolver = true;
                const uri = try resolver.lookup(resolver.context, name[0..colon], p.allocator);
                const local = name[colon + 1 ..];
                test_node = .{ .name = .{ .local = local, .namespace = uri, .wildcard = std.mem.eql(u8, local, "*") } };
            } else test_node = .{ .name = .{ .local = name } };
        } else return error.SyntaxError;
        const kept = try p.predicates();
        return p.numbered(.{ .axis = axis, .test_node = test_node, .predicates = kept, .way = if (mustList(kept)) .listed else .streamed, .id = idAsked(kept) });
    }

    fn predicates(p: *Parser) anyerror![]const Predicate {
        var list = List(Predicate).init(p.allocator);
        defer list.deinit();
        while (p.token.kind == .lb) {
            try p.advance();
            try list.append(.of(try p.expression(0)));
            try p.consume(.rb);
        }
        return list.toOwnedSlice();
    }
};

/// The text of `[@id = 'text']`, when that is the first of `predicates`.
fn idAsked(predicates: []const Predicate) ?[]const u8 {
    if (predicates.len == 0 or predicates[0] != .node) return null;
    const asked = predicates[0].node;
    if (asked.what != .comparison) return null;
    const comparison = asked.what.comparison;
    if (comparison.rest.len != 1 or comparison.rest[0].op != .eq) return null;
    const one = comparison.first;
    const other = comparison.rest[0].right;
    const text = if (isId(one) and other.what == .string) other.what.string else if (isId(other) and one.what == .string) one.what.string else return null;
    // "The empty string" is no element's ID (DOM 4.9), and an element may have the attribute with it.
    return if (text.len == 0) null else text;
}

/// Whether `expr` is `@id`.
fn isId(expr: *const Expr) bool {
    if (expr.what != .path or expr.what.path.short != .attribute) return false;
    const name = expr.what.path.steps[0].test_node.name;
    return name.namespace == null and std.mem.eql(u8, name.local, "id");
}

/// Puts `step` after `steps`. Section 2.5: `//` is short for /descendant-or-self::node()/, and that before a child step gives the
/// descendants that pass it. One walk yields them in document order, and nothing is kept of the nodes between; WebKit's
/// LocationPath optimizeStepPair and Blink's OptimizeStepPair do the same where no predicate asks for a position.
///
/// A position there is one among the children of one parent (//x[1] is every parent's first x child, not the first x descendant),
/// so such a step counts them apart (`Step.Way.among_siblings`).
fn appendStep(steps: *List(Step), step: Step) !void {
    if (step.axis == .child) if (steps.getPtr(steps.len -% 1)) |previous| {
        if (previous.axis == .descendant_or_self and previous.test_node == .any and previous.predicates.len == 0) {
            const positions = for (step.predicates) |predicate| {
                if (predicate != .node) break true;
            } else false;
            if (!positions or countsAmongSiblings(step.predicates)) {
                previous.* = step;
                previous.axis = .descendant;
                previous.way = if (positions) .among_siblings else .streamed;
                return;
            }
        }
    };
    try steps.append(step);
}

/// The most predicates of a step that ask for a position and are asked as the walk goes.
pub const most_counted = 2;

/// Whether the nodes of a step with `predicates` are listed before they are asked (`Step.Way.listed`).
fn mustList(predicates: []const Predicate) bool {
    var counted: usize = 0;
    for (predicates) |predicate| switch (predicate) {
        .node => {},
        .nth, .position => counted += 1,
        .last, .size => return true,
    };
    return counted > most_counted;
}

/// Whether each of `predicates` can be asked of a node when a walk of the whole tree comes to it. `last()` is one that can where
/// the predicates around it ask for the node alone: the node is the last if none of its next siblings passes.
fn countsAmongSiblings(predicates: []const Predicate) bool {
    var counted: usize = 0;
    var last = false;
    for (predicates) |predicate| switch (predicate) {
        .node => {},
        .nth, .position => {
            counted += 1;
            if (last or counted > most_counted) return false;
        },
        .last => {
            if (last or counted != 0) return false;
            last = true;
        },
        .size => return false,
    };
    return true;
}

fn nameStart(cp: u21) bool {
    return (cp >= 'a' and cp <= 'z') or (cp >= 'A' and cp <= 'Z') or cp == '_' or
        (cp >= 0xc0 and cp <= 0xd6) or (cp >= 0xd8 and cp <= 0xf6) or (cp >= 0xf8 and cp <= 0x2ff) or
        (cp >= 0x370 and cp <= 0x37d) or (cp >= 0x37f and cp <= 0x1fff) or (cp >= 0x200c and cp <= 0x200d) or
        (cp >= 0x2070 and cp <= 0x218f) or (cp >= 0x2c00 and cp <= 0x2fef) or (cp >= 0x3001 and cp <= 0xd7ff) or
        (cp >= 0xf900 and cp <= 0xfdcf) or (cp >= 0xfdf0 and cp <= 0xfffd) or (cp >= 0x10000 and cp <= 0xeffff);
}

fn xmlSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\r' or c == '\n';
}

fn nodeTypeName(name: []const u8) bool {
    return std.mem.eql(u8, name, "node") or std.mem.eql(u8, name, "text") or std.mem.eql(u8, name, "comment") or std.mem.eql(u8, name, "processing-instruction");
}

fn isStep(token: Token) bool {
    return switch (token.kind) {
        .name, .star, .dot, .dot2, .at => true,
        else => false,
    };
}

const Operator = struct {
    precedence: u8,
    what: union(enum) { any, all, merge, compare: forms.Comparison, compute: forms.Arithmetic },

    fn of(token: Token) ?Operator {
        return switch (token.kind) {
            .pipe => .{ .precedence = 7, .what = .merge },
            .star => .{ .precedence = 5, .what = .{ .compute = .mul } },
            .plus => .{ .precedence = 4, .what = .{ .compute = .add } },
            .minus => .{ .precedence = 4, .what = .{ .compute = .sub } },
            .lt => .{ .precedence = 3, .what = .{ .compare = .lt } },
            .le => .{ .precedence = 3, .what = .{ .compare = .le } },
            .gt => .{ .precedence = 3, .what = .{ .compare = .gt } },
            .ge => .{ .precedence = 3, .what = .{ .compare = .ge } },
            .eq => .{ .precedence = 2, .what = .{ .compare = .eq } },
            .ne => .{ .precedence = 2, .what = .{ .compare = .ne } },
            .name => if (std.mem.eql(u8, token.text, "or"))
                .{ .precedence = 0, .what = .any }
            else if (std.mem.eql(u8, token.text, "and"))
                .{ .precedence = 1, .what = .all }
            else if (std.mem.eql(u8, token.text, "div"))
                .{ .precedence = 5, .what = .{ .compute = .div } }
            else if (std.mem.eql(u8, token.text, "mod"))
                .{ .precedence = 5, .what = .{ .compute = .mod } }
            else
                null,
            else => null,
        };
    }
};

const testing = std.testing;

/// The steps of `source`, one path, as they were put together.
fn expectSteps(source: []const u8, wanted: []const struct { Axis, bool, usize }) !void {
    errdefer std.debug.print("{s}\n", .{source});
    var compiled = try Compiled.parse(testing.allocator, source, null);
    defer compiled.deinit();
    const steps = compiled.expression.what.path.steps;
    try testing.expectEqual(wanted.len, steps.len);
    for (wanted, steps) |want, step| {
        try testing.expectEqual(want[0], step.axis);
        try testing.expectEqual(want[1], step.way == .among_siblings);
        try testing.expectEqual(want[2], step.predicates.len);
    }
}

test "`//` and the child step after it are one walk, where a node is asked as it comes" {
    try expectSteps("//x", &.{.{ .descendant, false, 0 }});
    try expectSteps("//x[@a = 'b'][c]", &.{.{ .descendant, false, 2 }});
    try expectSteps("//x[2]", &.{.{ .descendant, true, 1 }});
    try expectSteps("//x[@a][2]/y", &.{ .{ .descendant, true, 2 }, .{ .child, false, 0 } });
    try expectSteps("//x[last()]", &.{.{ .descendant, true, 1 }});
    try expectSteps("//x[@a][last()][b]", &.{.{ .descendant, true, 3 }});
    try expectSteps("//x[position() > 2][1]", &.{.{ .descendant, true, 2 }});
    // The size is asked for in another way, or after a position: the nodes are listed first.
    try expectSteps("//x[last() - 1]", &.{ .{ .descendant_or_self, false, 0 }, .{ .child, false, 1 } });
    try expectSteps("//x[2][last()]", &.{ .{ .descendant_or_self, false, 0 }, .{ .child, false, 2 } });
    try expectSteps("//x[1][1][1]", &.{ .{ .descendant_or_self, false, 0 }, .{ .child, false, 3 } });
    // Only a child step, and only after `//` itself.
    try expectSteps("//@x", &.{ .{ .descendant_or_self, false, 0 }, .{ .attribute, false, 0 } });
    try expectSteps("//.", &.{ .{ .descendant_or_self, false, 0 }, .{ .self, false, 0 } });
    try expectSteps("a//b/c", &.{ .{ .child, false, 0 }, .{ .descendant, false, 0 }, .{ .child, false, 0 } });
    try expectSteps("descendant-or-self::node()[1]/x", &.{ .{ .descendant_or_self, false, 1 }, .{ .child, false, 0 } });
}

test "a chain of operators is one list, and what it needs is what its operands need" {
    var compiled = try Compiled.parse(testing.allocator, "1 + 2 * 3 - 4 = last() and a or b or @c != 'd'", null);
    defer compiled.deinit();
    const any = compiled.expression;
    try testing.expectEqual(Needs.size, any.needs);
    try testing.expectEqual(3, any.what.any.len);
    const all = any.what.any[0];
    try testing.expectEqual(2, all.what.all.len);
    const equal = all.what.all[0].what.comparison;
    try testing.expectEqual(1, equal.rest.len);
    const sum = equal.first.what.arithmetic;
    try testing.expectEqual(1, sum.first.what.number);
    try testing.expectEqual(2, sum.rest.len);
    try testing.expectEqual(forms.Arithmetic.add, sum.rest[0].op);
    try testing.expectEqual(1, sum.rest[0].right.what.arithmetic.rest.len);
    try testing.expectEqual(forms.Arithmetic.sub, sum.rest[1].op);
    try testing.expectEqual(Needs.node, any.what.any[2].needs);
}

test "the ID that a first predicate asks for is known, whichever side it stands on" {
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ "//*[@id = 'main']", "main" },
        .{ "//*[\"main\" = @id][2]", "main" },
        .{ "//*[@id = '']", null },
        .{ "//*[@id != 'main']", null },
        .{ "//*[@id = 'main' or @id = 'b']", null },
        .{ "//*[@name = 'main']", null },
        .{ "//*[1][@id = 'main']", null },
    }) |case| {
        var compiled = try Compiled.parse(testing.allocator, case[0], null);
        defer compiled.deinit();
        const id = compiled.expression.what.path.steps[compiled.expression.what.path.steps.len - 1].id;
        if (case[1]) |wanted| try testing.expectEqualStrings(wanted, id orelse return error.NoId) else try testing.expect(id == null);
    }
}
