//! What an XPath expression gives of a tree (specs/w3c/REC-xpath-19991116.md sections 2 to 5; GitHub #883).
//!
//! The tree's own nodes are read (NodeBase, dom.element_data) and nothing is made of them: no wrapper, and no Attr node for an
//! attribute, which is its element and a place in the element's list (`Item`). Blink's and WebKit's Step::nodesInAxis make an Attr for each
//! element that `[@id = "x"]` is asked of. Nothing here runs script or changes a node, so what is read of the tree stays true to the end.
//!
//! - One walk for each step, which keeps what passes: the node test and the predicates are asked of a node as the walk comes to it
//!   (`Taker`). Only a predicate that asks for `last()` has the nodes listed first. Blink merges such predicates into its node test
//!   too (Step::Optimize).
//! - An expression is evaluated to the type that is asked of it (`string`, `number`, `boolean`, `nodes`), so a predicate stops at the first
//!   node that settles it, and `@name`, `.` and `text()` are answered with no list (`Path.Short`).
//! - A caller that wants the first node ends the walk there, where the nodes come in document order (`Want`).
//! - `[@id = "main"]` below a document is answered by its map of IDs (`stepById`): no engine does that, and it is how most tools that
//!   write an XPath begin one.
const std = @import("std");
const builtin = @import("builtin");
const sorting = @import("sorting");
const infra = @import("infra");
const invariant = @import("invariant");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const forms = @import("expression.zig");
const Compiled = @import("parser.zig").Compiled;
const most_counted = @import("parser.zig").most_counted;
const NodeBase = @import("../node_base.zig").NodeBase;
const attribute_names = @import("../attribute_names.zig");
const attribute_values = @import("../attribute_values.zig");
const character_data = @import("../character_data.zig");
const descendant_elements = @import("../descendant_elements.zig");
const element_data = @import("../element_data.zig");
const tree_ordered_map = @import("../tree_ordered_map.zig");
const work_counts = @import("../work_counts.zig");
const ElementName = @import("../element_name.zig").ElementName;
const Allocator = std.mem.Allocator;
const Axis = forms.Axis;
const Comparison = forms.Comparison;
const Expr = forms.Expr;
const NameTest = forms.NameTest;
const Path = forms.Path;
const Predicate = forms.Predicate;
const Step = forms.Step;
const following = descendant_elements.following;
const elementAfter = descendant_elements.elementAfter;

const debug_checks = builtin.mode == .debug;

/// A node of XPath's data model (section 5).
pub const Item = struct {
    /// The node; an attribute's element.
    node: *NodeBase,
    /// The attribute's place in its element's list.
    attribute: u32 = no_attribute,

    const no_attribute = std.math.maxInt(u32);

    pub fn isAttribute(self: Item) bool {
        return self.attribute != no_attribute;
    }

    fn kind(self: Item) u8 {
        return if (self.isAttribute()) NodeBase.ATTRIBUTE_NODE else self.node.node_type;
    }

    /// Section 5.3: "the element is the parent of each of these attribute nodes".
    fn parent(self: Item) ?Item {
        if (self.isAttribute()) return .{ .node = self.node };
        return .{ .node = self.node.parent_node orelse return null };
    }

    fn root(self: Item) *NodeBase {
        var at = self.node;
        while (at.parent_node) |above| at = above;
        return at;
    }

    const Key = struct {
        pub fn hash(_: Key, item: Item) u64 {
            return std.hash.int(@as(u64, @intFromPtr(item.node)) *% 0x9E3779B97F4A7C15 ^ item.attribute);
        }
        pub fn eql(_: Key, a: Item, b: Item) bool {
            return a.node == b.node and a.attribute == b.attribute;
        }
    };
};

/// Where an evaluation puts what it makes. A predicate has one of its own, emptied after each node that it was asked of, so that
/// `//*[following::x]` holds the nodes of one axis and not of all.
pub const Memory = struct {
    arena: std.heap.ArenaAllocator,
    /// Something was made since it was emptied.
    used: bool = false,

    pub fn init(backing: Allocator) Memory {
        return .{ .arena = .init(backing) };
    }

    pub fn deinit(self: *Memory) void {
        self.arena.deinit();
    }

    pub fn allocator(self: *Memory) Allocator {
        self.used = true;
        return self.arena.allocator();
    }

    fn empty(self: *Memory) void {
        if (!self.used) return;
        _ = self.arena.reset(.retain_capacity);
        self.used = false;
    }
};

/// Which of a node-set's nodes are asked for.
pub const Want = struct {
    /// In document order; else as they are found.
    ordered: bool = true,
    /// How many, at most: the first ones.
    most: usize = std.math.maxInt(usize),
};

pub const Answer = union(enum) { number: f64, string: []const u8, boolean: bool, nodes: []const Item };

/// `compiled` at `item`, as `wanted` asks, or as its own type (null). error.TypeError where a node-set is wanted of another type. What
/// is answered is in `memory`, in the expression, or in the tree, which keeps it until it changes.
pub fn evaluate(compiled: *const Compiled, memory: *Memory, item: Item, wanted: ?forms.Type, nodes: Want) anyerror!Answer {
    var few: [8]Kept = @splat(.{});
    const kept: []Kept = if (compiled.steps <= few.len) &few else more: {
        const many = try memory.allocator().alloc(Kept, compiled.steps);
        @memset(many, .{});
        break :more many;
    };
    const document = item.node.getNodeDocument();
    const evaluation: Evaluation = .{
        .memory = memory,
        .kept = kept.ptr,
        .reader = .in(runtime.BrowserScope.ofInstance(item.node.instance())),
        .html = if (document) |node| node.child_facts.of_type.html_document else false,
    };
    const expr = compiled.expression;
    const context: Context = .{ .item = item };
    return switch (wanted orelse expr.type) {
        .number => .{ .number = try evaluation.number(expr, context) },
        .string => .{ .string = try evaluation.string(expr, context) },
        .boolean => .{ .boolean = try evaluation.boolean(expr, context) },
        .nodes => {
            if (expr.type == .nodes) return .{ .nodes = try evaluation.nodes(expr, context, nodes) };
            // What the expression itself fails with comes before the conversion's error.
            _ = try evaluation.string(expr, context);
            return error.TypeError;
        },
    };
}

/// Section 1: the context node, position and size.
const Context = struct { item: Item, position: usize = 1, size: usize = 1 };

/// The last name that passed a step's test and the last that did not. A Browser has one record for all the elements, or attributes, of
/// one name.
const Kept = struct { yes: ?*const anyopaque = null, no: ?*const anyopaque = null };

const Evaluation = struct {
    memory: *Memory,
    /// One for each step, by its number.
    kept: [*]Kept,
    reader: element_data.NodeReader,
    /// The tree's document is an HTML document.
    html: bool,

    // What an expression is, as the type asked for.

    fn boolean(e: *const Evaluation, expr: *const Expr, context: Context) anyerror!bool {
        switch (expr.what) {
            // Section 3.4: "The right operand is not evaluated if the left operand evaluates to true", and to false.
            .any => |operands| return for (operands) |operand| {
                if (try e.boolean(operand, context)) break true;
            } else false,
            .all => |operands| return for (operands) |operand| {
                if (!try e.boolean(operand, context)) break false;
            } else true,
            .comparison => |chain| {
                var answer = try e.compare(chain.rest[0].op, chain.first, chain.rest[0].right, context);
                for (chain.rest[1..]) |link| answer = try e.compareBoolean(link.op, answer, link.right, context);
                return answer;
            },
            .call => |call| if (expr.type == .boolean) return e.truth(call.function, call.arguments, context),
            else => {},
        }
        return switch (expr.type) {
            // Section 4.3: "a node-set is true if and only if it is non-empty".
            .nodes => (try e.nodes(expr, context, .{ .ordered = false, .most = 1 })).len != 0,
            .string => (try e.string(expr, context)).len != 0,
            .number => {
                const n = try e.number(expr, context);
                return n != 0 and !std.math.isNan(n);
            },
            .boolean => invariant.fail(@src(), "a boolean is an operator's or a function's"),
        };
    }

    fn number(e: *const Evaluation, expr: *const Expr, context: Context) anyerror!f64 {
        switch (expr.what) {
            .number => |n| return n,
            .negative => |operand| return -try e.number(operand, context),
            .arithmetic => |chain| {
                var n = try e.number(chain.first, context);
                for (chain.rest) |link| n = link.op.of(n, try e.number(link.right, context));
                return n;
            },
            .call => |call| if (expr.type == .number) return e.quantity(call.function, call.arguments, context),
            else => {},
        }
        if (expr.type == .boolean) return @floatFromInt(@intFromBool(try e.boolean(expr, context)));
        return numberOf(try e.string(expr, context));
    }

    fn string(e: *const Evaluation, expr: *const Expr, context: Context) anyerror![]const u8 {
        switch (expr.what) {
            .string => |text| return text,
            .call => |call| if (expr.type == .string) return e.words(call.function, call.arguments, context),
            else => {},
        }
        return switch (expr.type) {
            // Section 4.2: "the string-value of the node in the node-set that is first in document order", or "".
            .nodes => e.stringOf(try e.first(expr, context) orelse return ""),
            .boolean => if (try e.boolean(expr, context)) "true" else "false",
            .number => e.written(try e.number(expr, context)),
            .string => invariant.fail(@src(), "a string is a literal's or a function's"),
        };
    }

    /// A number as section 4.2 writes it.
    fn written(e: *const Evaluation, n: f64) error{OutOfMemory}![]const u8 {
        if (std.math.isNan(n)) return "NaN";
        if (std.math.isInf(n)) return if (n < 0) "-Infinity" else "Infinity";
        if (n == 0) return "0";
        return std.fmt.allocPrint(e.memory.allocator(), "{d}", .{n});
    }

    /// The first node of `expr`, a node-set, in document order.
    fn first(e: *const Evaluation, expr: *const Expr, context: Context) anyerror!?Item {
        if (expr.what == .path) switch (expr.what.path.short) {
            .none => {},
            .itself => return context.item,
            .attribute => return e.attributeFrom(&expr.what.path.steps[0], context.item, 0),
            .text => return e.textFrom(context.item, null),
        };
        const found = try e.nodes(expr, context, .{ .most = 1 });
        return if (found.len == 0) null else found[0];
    }

    fn nodes(e: *const Evaluation, expr: *const Expr, context: Context, want: Want) anyerror![]const Item {
        switch (expr.what) {
            .path => |*path| return e.follow(path, context, want),
            .filter => |filter| {
                // `(//a)[3]`: no more than three are asked for.
                const base = try e.nodes(filter.of, context, .{ .most = if (filter.predicates[0] == .nth) filter.predicates[0].nth else std.math.maxInt(usize) });
                var kept = try e.memory.allocator().dupe(Item, base);
                for (filter.predicates) |predicate| kept = try e.keep(predicate, kept);
                return kept[0..@min(kept.len, want.most)];
            },
            .merged => |operands| {
                // Section 3.3. Each operand is in document order, so only a mix of two or more is put in order, once.
                var merged: Set = .{ .repeats = true, .most = if (want.ordered) std.math.maxInt(usize) else want.most };
                var sources: usize = 0;
                for (operands) |operand| {
                    const found = try e.nodes(operand, context, .{ .ordered = want.ordered });
                    if (found.len != 0) sources += 1;
                    for (found) |item| if (!try merged.add(e.memory, item)) return merged.items.items;
                }
                const all = if (want.ordered and sources > 1) try e.inDocumentOrder(merged.items.items) else merged.items.items;
                return all[0..@min(all.len, want.most)];
            },
            .call => |call| if (call.function == .id) return e.byIds(call.arguments[0], context),
            else => {},
        }
        // What is no node-set stands where one is asked for: `count('a')`. Blink and WebKit say so when they evaluate it.
        return error.SyntaxError;
    }

    // Location paths (section 2).

    /// Every node-set VALUE is in document order here (section 5), but the sets between steps need not be: a step's predicates count along
    /// each context node's own axis (section 2.4), never through the merged set. So what is known of the set is carried from step to step
    /// (`Shape`), as WebKit's LocationPath::evaluate carries it, and the set is put in order once, at the end, if it may be out of it.
    fn follow(e: *const Evaluation, path: *const Path, context: Context, want: Want) anyerror![]const Item {
        const start: [1]Item = .{if (path.absolute) .{ .node = context.item.root() } else context.item};
        var shape: Shape = .{ .sorted = true, .disjoint = true };
        var from: []const Item = &start;
        if (path.start) |expr| {
            from = try e.nodes(expr, context, .{});
            shape.disjoint = from.len < 2;
        }
        if (path.steps.len == 0) return e.memory.allocator().dupe(Item, from);
        var found: Set = .{};
        for (path.steps, 1..) |*step, taken| {
            const next = shape.after(step.axis, from.len);
            // The first ones found are the ones asked for, when they come in order or none is asked.
            const cut = taken == path.steps.len and (!want.ordered or (next.sorted and !next.reversed));
            found = .{ .repeats = next.repeats, .most = if (cut) want.most else std.math.maxInt(usize) };
            for (from) |item| if (!try e.take(step, item, &found)) break;
            // One context node on a reverse axis gave reverse document order.
            if (next.reversed and want.ordered) std.mem.reverse(Item, found.items.items);
            from = found.items.items;
            shape = next;
        }
        const all = if (shape.sorted or !want.ordered) found.items.items else try e.inDocumentOrder(found.items.items);
        return all[0..@min(all.len, want.most)];
    }

    /// The nodes that `step` gives from `from`, in the order of its axis, to `found`: false once that has enough.
    ///
    /// Section 2.1: predicates apply to each context node's axis BEFORE the results are merged (//i[1] differs from (//i)[1]).
    fn take(e: *const Evaluation, step: *const Step, from: Item, found: *Set) anyerror!bool {
        if (step.way == .listed) return e.takeListed(step, from, found);
        var memory: Memory = .init(e.memory.arena.child_allocator);
        defer memory.deinit();
        var asked = e.*;
        asked.memory = &memory;
        var taker: Taker = .{ .e = &asked, .step = step, .predicates = step.predicates, .found = found, .into = e.memory };
        return try asked.walk(step, from, &taker) != .enough;
    }

    /// `take` where a predicate asks how many nodes there are: those that pass the test are listed, and then each predicate asked.
    fn takeListed(e: *const Evaluation, step: *const Step, from: Item, found: *Set) anyerror!bool {
        var memory: Memory = .init(e.memory.arena.child_allocator);
        defer memory.deinit();
        var listing = e.*;
        listing.memory = &memory;
        var listed: Set = .{};
        var taker: Taker = .{ .e = &listing, .step = step, .predicates = &.{}, .found = &listed, .into = &memory };
        _ = try listing.walk(step, from, &taker);
        var kept = listed.items.items;
        for (step.predicates) |predicate| kept = try listing.keep(predicate, kept);
        return for (kept) |item| {
            if (!try found.add(e.memory, item)) break false;
        } else true;
    }

    /// The ones of `items` that `predicate` holds of, in place: each at its position among them (sections 2.4 and 3.3).
    fn keep(e: *const Evaluation, predicate: Predicate, items: []Item) anyerror![]Item {
        switch (predicate) {
            .nth => |n| return if (n <= items.len) items[n - 1 ..][0..1] else items[0..0],
            .last => return if (items.len != 0) items[items.len - 1 ..] else items,
            .node, .position, .size => |expr| {
                var memory: Memory = .init(e.memory.arena.child_allocator);
                defer memory.deinit();
                var asked = e.*;
                asked.memory = &memory;
                var kept: usize = 0;
                for (items, 1..) |item, position| {
                    defer memory.empty();
                    if (!try asked.holds(expr, .{ .item = item, .position = position, .size = items.len })) continue;
                    items[kept] = item;
                    kept += 1;
                }
                return items[0..kept];
            },
        }
    }

    /// Section 2.4: "If the result is a number, the result will be converted to true if the number is equal to the context position".
    fn holds(e: *const Evaluation, expr: *const Expr, context: Context) anyerror!bool {
        if (expr.type == .number) return try e.number(expr, context) == @as(f64, @floatFromInt(context.position));
        return e.boolean(expr, context);
    }

    // Axes (section 2.2) and node tests (section 2.3).

    /// Hands `taker` each node of `step`'s axis from `from` that passes its node test, in the axis's order.
    fn walk(e: *const Evaluation, step: *const Step, from: Item, taker: *Taker) anyerror!Next {
        const node = from.node;
        // Every axis but the attributes' has elements for its principal node type.
        const named = step.test_node == .name;
        switch (step.axis) {
            .self => return e.offer(step, from, taker),
            .parent => return if (from.parent()) |above| e.offer(step, above, taker) else .on,
            .ancestor, .ancestor_or_self => {
                var at: ?Item = if (step.axis == .ancestor_or_self) from else from.parent();
                while (at) |item| : (at = item.parent()) switch (try e.offer(step, item, taker)) {
                    .on => {},
                    else => |end| return end,
                };
                return .on;
            },
            .child => {
                if (from.isAttribute()) return .on;
                var at = node.firstChild();
                while (at) |child| : (at = child.next_sibling) {
                    work_counts.add(.xpath_nodes);
                    if (if (named) !e.isNamed(step, child) else !e.passes(step, .{ .node = child })) continue;
                    switch (try taker.take(.{ .node = child })) {
                        .on => {},
                        else => |end| return end,
                    }
                }
                return .on;
            },
            .descendant, .descendant_or_self => {
                if (step.id) |id| if (step.way == .streamed) if (try e.walkById(step, id, from, taker)) |end| return end;
                if (step.axis == .descendant_or_self) switch (try e.offer(step, from, taker)) {
                    .on => {},
                    else => |end| return end,
                };
                if (from.isAttribute()) return .on;
                return if (step.way == .among_siblings) e.walkCounting(step, node, taker) else e.walkBelow(step, node, taker);
            },
            .following_sibling, .preceding_sibling => {
                if (from.isAttribute()) return .on;
                var at = if (step.axis == .following_sibling) node.next_sibling else node.previousSibling();
                while (at) |sibling| {
                    switch (try e.offer(step, .{ .node = sibling }, taker)) {
                        .on => {},
                        else => |end| return end,
                    }
                    at = if (step.axis == .following_sibling) sibling.next_sibling else sibling.previousSibling();
                }
                return .on;
            },
            .following => {
                // Everything after the node but what is below it. An attribute is followed by its element's children (WebKit
                // XPathStep.cpp, FollowingAxis).
                if (from.isAttribute()) switch (try e.walkBelow(step, node, taker)) {
                    .on => {},
                    else => |end| return end,
                };
                const top = from.root();
                var at = past(node, top);
                while (at) |next| : (at = following(next, top)) switch (try e.offer(step, .{ .node = next }, taker)) {
                    .on => {},
                    else => |end| return end,
                };
                return .on;
            },
            .preceding => {
                // Everything before the node but what it is below, the nearest first. An attribute is below its element (section 2.2;
                // WebKit PrecedingAxis).
                var at = node;
                // The next of the nodes it is below.
                var above = node.parent_node;
                while (true) {
                    if (at.previousSibling()) |before| {
                        at = before;
                        while (at.lastChild()) |child| at = child;
                    } else {
                        at = at.parent_node orelse return .on;
                        if (at == above) {
                            above = at.parent_node;
                            continue;
                        }
                    }
                    switch (try e.offer(step, .{ .node = at }, taker)) {
                        .on => {},
                        else => |end| return end,
                    }
                }
            },
            .attribute => {
                if (from.isAttribute() or node.node_type != NodeBase.ELEMENT_NODE) return .on;
                var at: usize = 0;
                while (e.attributeFrom(step, from, at)) |attribute| : (at = attribute.attribute + 1) switch (try taker.take(attribute)) {
                    .on => {},
                    else => |end| return end,
                };
                return .on;
            },
            // The browsers have none (Blink xpath_step.cc kNamespaceAxis, WebKit XPathStep.cpp NamespaceAxis), against section 5.4.
            .namespace => return .on,
        }
    }

    /// The nodes below `top`.
    fn walkBelow(e: *const Evaluation, step: *const Step, top: *NodeBase, taker: *Taker) anyerror!Next {
        if (step.test_node != .name) {
            var at = following(top, top);
            while (at) |node| : (at = following(node, top)) switch (try e.offer(step, .{ .node = node }, taker)) {
                .on => {},
                else => |end| return end,
            };
            return .on;
        }
        const test_name = step.test_node.name;
        var at = elementAfter(top, top);
        if (test_name.wildcard and test_name.namespace == null) {
            while (at) |node| : (at = elementAfter(node, top)) {
                work_counts.add(.xpath_nodes);
                switch (try taker.take(.{ .node = node })) {
                    .on => {},
                    else => |end| return end,
                }
            }
            return .on;
        }
        // Asked once for a name, and not once for an element.
        const filter: NameFilter = .{ .wanted = test_name, .html = e.html };
        var names: descendant_elements.Judged(NameFilter) = .{ .filter = &filter };
        while (at) |node| : (at = elementAfter(node, top)) {
            work_counts.add(.xpath_nodes);
            if (!names.passes(e.reader.viewOf(node).name)) continue;
            switch (try taker.take(.{ .node = node })) {
                .on => {},
                else => |end| return end,
            }
        }
        return .on;
    }

    /// The nodes below `top` where a predicate asks for a position, which is one among the children of the node's parent: a count for
    /// each level of the tree that the walk is in. `last()` is asked of the siblings after a node: those up to the next that passes, so
    /// all of a parent's children are asked twice at most.
    fn walkCounting(e: *const Evaluation, step: *const Step, top: *NodeBase, taker: *Taker) anyerror!Next {
        var levels: std.ArrayListUnmanaged(Reached) = .empty;
        const memory = taker.into;
        var at = top.firstChild() orelse return .on;
        try levels.append(memory.allocator(), @splat(0));
        while (true) {
            work_counts.add(.xpath_nodes);
            if (e.passes(step, .{ .node = at })) {
                taker.reached = levels.items[levels.items.len - 1];
                // The end of one parent's children is not the end of the walk.
                if (try taker.take(.{ .node = at }) == .enough) return .enough;
                levels.items[levels.items.len - 1] = taker.reached;
            }
            if (at.firstChild()) |child| {
                try levels.append(memory.allocator(), @splat(0));
                at = child;
                continue;
            }
            while (at.next_sibling == null) {
                at = at.parent_node.?;
                levels.items.len -= 1;
                if (at == top) return .on;
            }
            at = at.next_sibling.?;
        }
    }

    /// Whether no sibling after `item` passes the test and the predicates of `step` before `last()`, which ask for the node alone.
    fn isLast(e: *const Evaluation, step: *const Step, before: []const Predicate, item: Item) anyerror!bool {
        var at = item.node.next_sibling;
        next: while (at) |sibling| : (at = sibling.next_sibling) {
            work_counts.add(.xpath_nodes);
            if (!e.passes(step, .{ .node = sibling })) continue;
            for (before) |predicate| if (!try e.holds(predicate.node, .{ .item = .{ .node = sibling } })) continue :next;
            return false;
        }
        return true;
    }

    /// `walk` of the nodes below `from` whose ID is `id`, as the first predicate asks: the map of the tree's IDs has them, in document
    /// order. Null where it cannot say: `from` is in no document's tree and no shadow tree, or an attribute that is no ID passes for one.
    fn walkById(e: *const Evaluation, step: *const Step, id: []const u8, from: Item, taker: *Taker) anyerror!?Next {
        if (from.isAttribute()) return null;
        // The test takes an HTML element's attribute whatever its case, and an ID is the value of "id" alone.
        if (e.html) for ([_][]const u8{ "ID", "Id", "iD" }) |name| if (attribute_names.find(e.reader.scope, null, null, name) != null) return null;
        const known = tree_ordered_map.idElements(from.root(), id, true) orelse return null;
        if (known.count == 0) return .on;
        var at: usize = 0;
        while (at < known.count) : (at += 1) {
            const element = (if (known.count == 1) known.first else known.ordered[at].get()) orelse continue;
            const node = @import("../node_base.zig").ofState(element.state);
            const item: Item = .{ .node = node };
            if (node == from.node) {
                if (step.axis != .descendant_or_self) continue;
            } else if (!contains(from.node, node)) continue;
            work_counts.add(.xpath_nodes);
            if (!e.passes(step, item)) continue;
            if (debug_checks) invariant.assert(try e.holds(step.predicates[0].node, .{ .item = item }), @src());
            taker.predicates = step.predicates[1..];
            switch (try taker.take(item)) {
                .on => {},
                else => |end| return end,
            }
        }
        return .on;
    }

    /// Hands `taker` the node, if it passes the step's test.
    fn offer(e: *const Evaluation, step: *const Step, item: Item, taker: *Taker) anyerror!Next {
        work_counts.add(.xpath_nodes);
        return if (e.passes(step, item)) taker.take(item) else .on;
    }

    /// Whether `item`, on an axis of nodes, passes `step`'s test (section 2.3).
    fn passes(e: *const Evaluation, step: *const Step, item: Item) bool {
        const kind = item.kind();
        return switch (step.test_node) {
            // XPath's model has no doctype.
            .any => kind != NodeBase.DOCUMENT_TYPE_NODE,
            .text => isText(kind),
            .comment => kind == NodeBase.COMMENT_NODE,
            .pi => |wanted| kind == NodeBase.PROCESSING_INSTRUCTION_NODE and (wanted == null or wanted.?.len == 0 or targetIs(item.node, wanted.?)),
            .name => !item.isAttribute() and e.isNamed(step, item.node),
        };
    }

    /// Whether `node` is an element whose name passes `step`'s test.
    inline fn isNamed(e: *const Evaluation, step: *const Step, node: *const NodeBase) bool {
        if (node.node_type != NodeBase.ELEMENT_NODE) return false;
        const name = e.reader.viewOf(node).name;
        const kept = &e.kept[step.number];
        if (kept.yes == @as(*const anyopaque, name)) return true;
        if (kept.no == @as(*const anyopaque, name)) return false;
        const answer = elementPasses(step.test_node.name, name, e.html);
        if (answer) kept.yes = name else kept.no = name;
        return answer;
    }

    /// The first attribute of `item` from place `start` on that passes `step`, one on the attribute axis.
    fn attributeFrom(e: *const Evaluation, step: *const Step, item: Item, start: usize) ?Item {
        if (item.isAttribute() or item.node.node_type != NodeBase.ELEMENT_NODE) return null;
        const data = e.reader.viewOf(item.node);
        const stored = data.data.stored();
        const kept = &e.kept[step.number];
        const tables = data.tables();
        for (stored[@min(start, stored.len)..], start..) |entry, place| {
            const name = tables.name(entry.name);
            const passed = passed: {
                if (step.test_node == .any) break :passed !isNamespaceDeclaration(name);
                if (step.test_node != .name) return null;
                // What a name passes for depends on its element too: only a match in no namespace is kept, whichever element has it.
                if (kept.yes == @as(*const anyopaque, name)) break :passed true;
                const answer = attributePasses(step.test_node.name, name, e.html and data.name.namespace == .html);
                if (answer and std.mem.eql(u8, name.local_name, step.test_node.name.local)) kept.yes = name;
                break :passed answer;
            };
            if (passed) return .{ .node = item.node, .attribute = @intCast(place) };
        }
        return null;
    }

    /// The first text among the children of `item`, or the next one after `after`.
    fn textFrom(_: *const Evaluation, item: Item, after: ?*NodeBase) ?Item {
        if (item.isAttribute()) return null;
        var at = if (after) |node| node.next_sibling else item.node.firstChild();
        while (at) |node| : (at = node.next_sibling) if (isText(node.node_type)) return .{ .node = node };
        return null;
    }

    // String-values (section 5).

    /// An element's, a document's and a fragment's string-value is the text below it, in document order; any other node's is its value.
    fn stringOf(e: *const Evaluation, item: Item) anyerror![]const u8 {
        if (item.isAttribute()) return e.valueOf(item);
        const node = item.node;
        return switch (node.node_type) {
            NodeBase.ELEMENT_NODE, NodeBase.DOCUMENT_NODE, NodeBase.DOCUMENT_FRAGMENT_NODE => e.textBelow(node),
            NodeBase.DOCUMENT_TYPE_NODE => "",
            // An Attr that no element has.
            NodeBase.ATTRIBUTE_NODE => {
                var value = try interfaces.Attr.get_value(node.instance());
                defer value.deinit(node.instance().ctx.allocator);
                return e.memory.allocator().dupe(u8, value.asSlice());
            },
            else => character_data.Data.ofLeaf(node).getData(),
        };
    }

    fn valueOf(e: *const Evaluation, item: Item) []const u8 {
        return e.reader.viewOf(item.node).valueAt(item.attribute) orelse "";
    }

    /// The text below `top`: the one node's own that has any, or many nodes' put together.
    fn textBelow(e: *const Evaluation, top: *NodeBase) error{OutOfMemory}![]const u8 {
        var only: []const u8 = "";
        var together: std.ArrayListUnmanaged(u8) = .empty;
        var texts: Texts = .{ .top = top, .at = top };
        while (texts.next()) |text| {
            if (only.len == 0) {
                only = text;
                continue;
            }
            const memory = e.memory.allocator();
            if (together.items.len == 0) try together.appendSlice(memory, only);
            try infra.wtf8.appendJoined(memory, &together, text);
        }
        return if (together.items.len != 0) together.items else only;
    }

    /// Whether the text below `top` has `wanted` in it, which is not empty. It is looked for in each node's text, and across the end of
    /// one and the start of the next, so `//*[contains(., "Save")]` puts no text together, and an element is left where it is found.
    fn textBelowHas(e: *const Evaluation, top: *NodeBase, wanted: []const u8) anyerror!bool {
        var ends: [2 * most_across]u8 = undefined;
        const across = wanted.len - 1;
        if (across > most_across or hasSurrogate(wanted)) return e.has(try e.textBelow(top), wanted);
        // The last of the text before this node's, fewer bytes than are wanted.
        var kept: usize = 0;
        var texts: Texts = .{ .top = top, .at = top };
        while (texts.next()) |text| {
            // Half of a surrogate pair at a seam: the other half may be the next node's.
            if (text.len >= 3 and hasSurrogate(text[text.len - 3 ..])) return e.has(try e.textBelow(top), wanted);
            if (indexOf(text, wanted) != null) return true;
            if (across == 0) continue;
            const begin = text[0..@min(text.len, across)];
            @memcpy(ends[kept..][0..begin.len], begin);
            const both = ends[0 .. kept + begin.len];
            if (kept != 0 and indexOf(both, wanted) != null) return true;
            if (text.len >= across) {
                @memcpy(ends[0..across], text[text.len - across ..]);
                kept = across;
            } else {
                kept = @min(both.len, across);
                std.mem.copyForwards(u8, ends[0..kept], both[both.len - kept ..]);
            }
        }
        return false;
    }

    // Comparisons (section 3.4).

    fn compare(e: *const Evaluation, op: Comparison, left: *const Expr, right: *const Expr, context: Context) anyerror!bool {
        if (left.type == .nodes and right.type == .nodes) return e.compareSets(op, left, right, context);
        if (left.type == .nodes) return e.compareSet(op, left, right, context);
        if (right.type == .nodes) return e.compareSet(op.mirrored(), right, left, context);
        if (op == .eq or op == .ne) {
            if (left.type == .boolean) return e.compareBoolean(op, try e.boolean(left, context), right, context);
            if (right.type == .boolean) return e.compareBoolean(op, try e.boolean(right, context), left, context);
            if (left.type == .string and right.type == .string) return std.mem.eql(u8, try e.string(left, context), try e.string(right, context)) == (op == .eq);
        }
        return op.ofNumbers(try e.number(left, context), try e.number(right, context));
    }

    /// `left`, which a comparison gave, with `right`: as booleans for `=` and `!=`, else as numbers. A node-set is a boolean for each.
    fn compareBoolean(e: *const Evaluation, op: Comparison, left: bool, right: *const Expr, context: Context) anyerror!bool {
        const other: f64 = if (op == .eq or op == .ne or right.type == .nodes) @floatFromInt(@intFromBool(try e.boolean(right, context))) else try e.number(right, context);
        return op.ofNumbers(@floatFromInt(@intFromBool(left)), other);
    }

    /// Whether a node of the node-set `set` stands in `op` to `right`, which is none: "if and only if there is a node in the node-set such
    /// that the result of performing the comparison ... on the string-value of that node ... is true".
    fn compareSet(e: *const Evaluation, op: Comparison, set: *const Expr, right: *const Expr, context: Context) anyerror!bool {
        // Against a boolean a node-set is converted as by boolean() for EVERY operator (WebKit EqTestOp::compare).
        if (right.type == .boolean) return e.compareBoolean(op.mirrored(), try e.boolean(right, context), set, context);
        const wanted: Wanted = if (right.type == .string and (op == .eq or op == .ne)) .{ .text = try e.string(right, context) } else .{ .number = try e.number(right, context) };
        if (set.what == .path) switch (set.what.path.short) {
            .none => {},
            .itself => return wanted.is(op, try e.stringOf(context.item)),
            .attribute => {
                const step = &set.what.path.steps[0];
                var at: usize = 0;
                while (e.attributeFrom(step, context.item, at)) |attribute| : (at = attribute.attribute + 1) if (wanted.is(op, e.valueOf(attribute))) return true;
                return false;
            },
            .text => {
                var at = e.textFrom(context.item, null);
                while (at) |text| : (at = e.textFrom(context.item, text.node)) if (wanted.is(op, character_data.Data.ofLeaf(text.node).getData())) return true;
                return false;
            },
        };
        for (try e.nodes(set, context, .{ .ordered = false })) |item| if (wanted.is(op, try e.stringOf(item))) return true;
        return false;
    }

    const Wanted = union(enum) {
        text: []const u8,
        number: f64,

        fn is(self: Wanted, op: Comparison, value: []const u8) bool {
            return switch (self) {
                .text => |text| std.mem.eql(u8, value, text) == (op == .eq),
                .number => |n| op.ofNumbers(numberOf(value), n),
            };
        }
    };

    /// Section 3.4 for two node-sets: true when SOME pair of nodes compares true on their string-values. Each string-value is made once
    /// and no pair is gone through: `=` looks one side's up in a table of the other's, `!=` fails only when every string of both is the
    /// same one, and `<`, `<=`, `>` and `>=` compare numbers, where some pair holds exactly when the extremes do (NaN compares false with
    /// everything, so it adds nothing).
    fn compareSets(e: *const Evaluation, op: Comparison, left: *const Expr, right: *const Expr, context: Context) anyerror!bool {
        const a = try e.strings(left, context);
        const b = try e.strings(right, context);
        if (a.len == 0 or b.len == 0) return false;
        switch (op) {
            .eq => {
                const small = if (a.len <= b.len) a else b;
                const large = if (a.len <= b.len) b else a;
                var set: std.StringHashMapUnmanaged(void) = .empty;
                for (small) |text| try set.put(e.memory.allocator(), text, {});
                for (large) |text| if (set.contains(text)) return true;
                return false;
            },
            .ne => {
                for (a) |text| if (!std.mem.eql(u8, text, a[0])) return true;
                for (b) |text| if (!std.mem.eql(u8, text, a[0])) return true;
                return false;
            },
            .lt, .le, .gt, .ge => {
                const l = Range.of(a) orelse return false;
                const r = Range.of(b) orelse return false;
                return if (op == .lt or op == .le) op.ofNumbers(l.least, r.most) else op.ofNumbers(l.most, r.least);
            },
        }
    }

    /// Each node's string-value.
    fn strings(e: *const Evaluation, set: *const Expr, context: Context) anyerror![]const []const u8 {
        const items = try e.nodes(set, context, .{ .ordered = false });
        const out = try e.memory.allocator().alloc([]const u8, items.len);
        for (items, out) |item, *text| text.* = try e.stringOf(item);
        return out;
    }

    // The function library (section 4), by what a function gives.

    /// The argument, or the context node (section 4.1: "if the argument is omitted, it defaults to a node-set with the context node as
    /// its only member").
    fn stringArgument(e: *const Evaluation, arguments: []const *const Expr, context: Context) anyerror![]const u8 {
        return if (arguments.len != 0) e.string(arguments[0], context) else e.stringOf(context.item);
    }

    fn quantity(e: *const Evaluation, function: forms.Function, arguments: []const *const Expr, context: Context) anyerror!f64 {
        switch (function) {
            .last => return @floatFromInt(context.size),
            .position => return @floatFromInt(context.position),
            .count => return @floatFromInt((try e.nodes(arguments[0], context, .{ .ordered = false })).len),
            .sum => {
                // Blink's and WebKit's FunSum give 0 for what is no node-set.
                if (arguments[0].type != .nodes) {
                    _ = try e.string(arguments[0], context);
                    return 0;
                }
                var sum: f64 = 0;
                for (try e.nodes(arguments[0], context, .{ .ordered = false })) |item| sum += numberOf(try e.stringOf(item));
                return sum;
            },
            .number => return if (arguments.len != 0) e.number(arguments[0], context) else numberOf(try e.stringOf(context.item)),
            .floor => return @floor(try e.number(arguments[0], context)),
            .ceiling => return @ceil(try e.number(arguments[0], context)),
            .round => return round(try e.number(arguments[0], context)),
            // Section 3.6 speaks of characters, and the browsers count UTF-16 code units (Blink xpath_functions.cc, WebKit XPathFunctions.cpp).
            .string_length => return @floatFromInt(infra.wtf8.codeUnitLength(try e.stringArgument(arguments, context))),
            else => invariant.fail(@src(), "the function gives no number"),
        }
    }

    fn truth(e: *const Evaluation, function: forms.Function, arguments: []const *const Expr, context: Context) anyerror!bool {
        switch (function) {
            .true => return true,
            .false => return false,
            .boolean => return e.boolean(arguments[0], context),
            .not => return !try e.boolean(arguments[0], context),
            .contains => {
                const wanted = try e.string(arguments[1], context);
                const in = arguments[0];
                if (wanted.len != 0 and in.what == .path and in.what.path.short == .itself and !context.item.isAttribute()) switch (context.item.node.node_type) {
                    NodeBase.ELEMENT_NODE, NodeBase.DOCUMENT_NODE, NodeBase.DOCUMENT_FRAGMENT_NODE => return e.textBelowHas(context.item.node, wanted),
                    else => {},
                };
                return e.has(try e.string(in, context), wanted);
            },
            .starts_with => {
                const text = try e.string(arguments[0], context);
                const wanted = try e.string(arguments[1], context);
                if (!hasSurrogate(wanted)) return std.mem.startsWith(u8, text, wanted);
                return std.mem.startsWith(u16, try e.units(text), try e.units(wanted));
            },
            .lang => {
                const wanted = try e.string(arguments[0], context);
                // Blink's and WebKit's FunLang walk DOM parents: an Attr has none, unlike on its XPath parent axis (section 4.3 alone would
                // suggest its element).
                if (context.item.isAttribute()) return false;
                var at: ?*NodeBase = context.item.node;
                while (at) |node| : (at = node.parent_node) {
                    if (node.node_type != NodeBase.ELEMENT_NODE) continue;
                    const code = e.reader.viewOf(node).findValue(infra.namespaces.XML_NAMESPACE, "lang") orelse continue;
                    return code.len >= wanted.len and std.ascii.eqlIgnoreCase(code[0..wanted.len], wanted) and (code.len == wanted.len or code[wanted.len] == '-');
                }
                return false;
            },
            else => invariant.fail(@src(), "the function gives no boolean"),
        }
    }

    fn words(e: *const Evaluation, function: forms.Function, arguments: []const *const Expr, context: Context) anyerror![]const u8 {
        switch (function) {
            .string => return e.stringArgument(arguments, context),
            .local_name, .name, .namespace_uri => {
                const item = if (arguments.len == 0) context.item else item: {
                    // Blink's and WebKit's name functions give "" for what is no node-set.
                    if (arguments[0].type == .nodes) break :item try e.first(arguments[0], context) orelse return "";
                    _ = try e.string(arguments[0], context);
                    return "";
                };
                return e.nameOf(function, item);
            },
            .concat => {
                var text: std.ArrayListUnmanaged(u8) = .empty;
                for (arguments) |argument| try infra.wtf8.appendJoined(e.memory.allocator(), &text, try e.string(argument, context));
                return text.items;
            },
            .normalize_space => return e.normalized(try e.stringArgument(arguments, context)),
            .substring => return e.substring(arguments, context),
            .substring_before, .substring_after => {
                const text = try e.string(arguments[0], context);
                const wanted = try e.string(arguments[1], context);
                if (hasSurrogate(wanted)) {
                    const from = try e.units(text);
                    const sought = try e.units(wanted);
                    const at = std.mem.indexOf(u16, from, sought) orelse return "";
                    return std.unicode.wtf16LeToWtf8Alloc(e.memory.allocator(), if (function == .substring_before) from[0..at] else from[at + sought.len ..]);
                }
                const at = indexOf(text, wanted) orelse return "";
                return if (function == .substring_before) text[0..at] else text[at + wanted.len ..];
            },
            .translate => {
                const text = try e.string(arguments[0], context);
                const from = try e.units(try e.string(arguments[1], context));
                const to = try e.units(try e.string(arguments[2], context));
                var out: std.ArrayListUnmanaged(u16) = .empty;
                for (try e.units(text)) |unit| {
                    const at = std.mem.indexOfScalar(u16, from, unit) orelse {
                        try out.append(e.memory.allocator(), unit);
                        continue;
                    };
                    if (at < to.len) try out.append(e.memory.allocator(), to[at]);
                }
                return std.unicode.wtf16LeToWtf8Alloc(e.memory.allocator(), out.items);
            },
            else => invariant.fail(@src(), "the function gives no string"),
        }
    }

    /// Section 4.1 local-name(), name() and namespace-uri() of a node: "" for one with no expanded-name.
    fn nameOf(e: *const Evaluation, function: forms.Function, item: Item) anyerror![]const u8 {
        if (item.isAttribute()) {
            const name = e.reader.viewOf(item.node).nameAt(item.attribute).?;
            return switch (function) {
                .namespace_uri => name.namespace_uri orelse "",
                .local_name => name.local_name,
                else => if (name.prefix == null or name.prefix.?.len == 0) name.local_name else std.fmt.allocPrint(e.memory.allocator(), "{s}:{s}", .{ name.prefix.?, name.local_name }),
            };
        }
        switch (item.node.node_type) {
            NodeBase.ELEMENT_NODE => {
                const name = e.reader.viewOf(item.node).name;
                return switch (function) {
                    .namespace_uri => name.namespace_uri orelse "",
                    .local_name => name.local_name,
                    else => if (name.prefix == null or name.prefix.?.len == 0) name.local_name else name.qualified_name,
                };
            },
            NodeBase.PROCESSING_INSTRUCTION_NODE, NodeBase.ATTRIBUTE_NODE => {
                const instance = item.node.instance();
                const memory = e.memory.allocator();
                if (item.node.node_type == NodeBase.PROCESSING_INSTRUCTION_NODE) {
                    if (function == .namespace_uri) return "";
                    var target = try interfaces.ProcessingInstruction.get_target(instance);
                    defer target.deinit(instance.ctx.allocator);
                    return memory.dupe(u8, target.asSlice());
                }
                // An Attr that no element has.
                var text = switch (function) {
                    .namespace_uri => try interfaces.Attr.get_namespaceURI(instance) orelse return "",
                    .local_name => try interfaces.Attr.get_localName(instance),
                    else => try interfaces.Attr.get_name(instance),
                };
                defer text.deinit(instance.ctx.allocator);
                return memory.dupe(u8, text.asSlice());
            },
            else => return "",
        }
    }

    /// Section 4.2 normalize-space(): most text of a page has nothing to take out, and is the answer itself.
    fn normalized(e: *const Evaluation, text: []const u8) error{OutOfMemory}![]const u8 {
        const trimmed = std.mem.trim(u8, text, white_space);
        const changes = for (trimmed, 0..) |c, i| {
            // It neither begins nor ends with white space now, so there is a byte after this one.
            if (c <= ' ' and isWhiteSpace(c) and (c != ' ' or isWhiteSpace(trimmed[i + 1]))) break i;
        } else return trimmed;
        const out = try e.memory.allocator().alloc(u8, trimmed.len);
        @memcpy(out[0..changes], trimmed[0..changes]);
        var len = changes;
        var parts = std.mem.tokenizeAny(u8, trimmed[changes..], white_space);
        while (parts.next()) |part| {
            if (len != 0) {
                out[len] = ' ';
                len += 1;
            }
            @memcpy(out[len..][0..part.len], part);
            len += part.len;
        }
        return out[0..len];
    }

    /// Section 4.2 substring(), whose positions are UTF-16 code units in the browsers.
    fn substring(e: *const Evaluation, arguments: []const *const Expr, context: Context) anyerror![]const u8 {
        const text = try e.string(arguments[0], context);
        const begin = round(try e.number(arguments[1], context));
        const end = begin + if (arguments.len == 3) round(try e.number(arguments[2], context)) else std.math.inf(f64);
        const length = infra.wtf8.codeUnitLength(text);
        // The units at the positions p with p >= begin and p < end: a run, none for a NaN.
        var from: usize = 0;
        while (from < length and !(@as(f64, @floatFromInt(from + 1)) >= begin)) from += 1;
        var to = from;
        while (to < length and @as(f64, @floatFromInt(to + 1)) < end) to += 1;
        if (length == text.len) return text[from..to];
        return std.unicode.wtf16LeToWtf8Alloc(e.memory.allocator(), (try e.units(text))[from..to]);
    }

    /// Section 4.1 id(): the elements with the IDs that the argument's text, or each of its nodes', names.
    ///
    /// The browsers ask the tree scope - the document or the shadow root - of a detached context node too, not its detached tree.
    fn byIds(e: *const Evaluation, argument: *const Expr, context: Context) anyerror![]const Item {
        const above = context.item.root();
        const scope = if (above.instance().stateAs(interfaces.ShadowRoot.State) != null) above else above.getNodeDocument() orelse above;
        var found: Set = .{ .repeats = true };
        if (argument.type == .nodes) {
            for (try e.nodes(argument, context, .{ .ordered = false })) |item| try e.elementsNamed(scope, try e.stringOf(item), &found);
        } else try e.elementsNamed(scope, try e.string(argument, context), &found);
        return e.inDocumentOrder(found.items.items);
    }

    fn elementsNamed(e: *const Evaluation, scope: *NodeBase, text: []const u8, found: *Set) anyerror!void {
        if (scope.node_type != NodeBase.DOCUMENT_NODE and scope.node_type != NodeBase.DOCUMENT_FRAGMENT_NODE) return;
        var ids = std.mem.tokenizeAny(u8, text, white_space);
        while (ids.next()) |id| {
            const element = switch (tree_ordered_map.elementById(scope.instance(), id)) {
                .found => |element| if (element) |instance| @import("../node_base.zig").ofState(instance.state) else continue,
                .unindexed => unindexed: {
                    var at = elementAfter(scope, scope);
                    while (at) |node| : (at = elementAfter(node, scope)) if (std.mem.eql(u8, e.reader.viewOf(node).idValue(), id)) break :unindexed node;
                    continue;
                },
            };
            _ = try found.add(e.memory, .{ .node = element });
        }
    }

    // Text in UTF-16 code units: what the browsers search, cut and count in. Where no half of a surrogate pair is asked for, the bytes
    // of WTF-8 give the same answers.

    fn units(e: *const Evaluation, text: []const u8) ![]const u16 {
        return std.unicode.wtf8ToWtf16LeAlloc(e.memory.allocator(), text);
    }

    fn has(e: *const Evaluation, text: []const u8, wanted: []const u8) !bool {
        if (!hasSurrogate(wanted)) return indexOf(text, wanted) != null;
        return std.mem.indexOf(u16, try e.units(text), try e.units(wanted)) != null;
    }

    // Document order (section 5).

    /// Puts `items` in document order, in place and without repeats. No pair is compared: every member's ancestors are marked, then each
    /// tree is walked once, into marked subtrees only, from below the chain of single marked children over the members' nearest common
    /// ancestor. The cost is the members' ancestors and the children of the marked nodes (WebKit's NodeSet::traversalSort walks the
    /// whole tree).
    ///
    /// An element's attributes come after it, in its list's order, and before its children (DOM compareDocumentPosition step 5.2 orders
    /// them so). Separate trees stay together, by the address of their roots: an order as good as another for as long as the trees are
    /// there, which is what DOM asks of disconnected nodes (compareDocumentPosition step 6).
    fn inDocumentOrder(e: *const Evaluation, items: []Item) error{OutOfMemory}![]Item {
        if (items.len < 2) return items;
        const memory = e.memory.allocator();
        const Mark = struct {
            /// The node's place among the members, from 1 on once the walk has come to it.
            place: u32 = 0,
            member: bool = false,
            /// Marked children: how many, how many the walk has been in, one of them.
            children: u32 = 0,
            entered: u32 = 0,
            child: ?*NodeBase = null,
        };
        var marks: infra.address_map.AddressHashMapUnmanaged(*NodeBase, Mark) = .empty;
        var roots: std.ArrayListUnmanaged(*NodeBase) = .empty;
        var attributes = false;
        for (items) |item| {
            attributes = attributes or item.isAttribute();
            const entry = try marks.getOrPut(memory, item.node);
            // Marked as another's ancestor, or a repeat: its own ancestors are marked.
            if (entry.found_existing) {
                entry.value_ptr.member = true;
                continue;
            }
            entry.value_ptr.* = .{ .member = true };
            var below = item.node;
            while (below.parent_node) |above| {
                const mark = try marks.getOrPut(memory, above);
                if (!mark.found_existing) mark.value_ptr.* = .{};
                mark.value_ptr.children += 1;
                mark.value_ptr.child = below;
                if (mark.found_existing) break;
                below = above;
            } else try roots.append(memory, below);
        }
        sorting.stable(*NodeBase, roots.items, {}, struct {
            fn before(_: void, a: *NodeBase, b: *NodeBase) bool {
                return @intFromPtr(a) < @intFromPtr(b);
            }
        }.before);

        var places: u32 = 0;
        for (roots.items) |tree_root| {
            var top = tree_root;
            while (true) {
                const mark = marks.get(top).?;
                if (mark.member or mark.children != 1) break;
                top = mark.child.?;
            }
            var at = top;
            walk: while (true) {
                const mark = marks.getPtr(at).?;
                if (mark.member) {
                    // The marks have every member: the list is not read again.
                    if (!attributes) items[places] = .{ .node = at };
                    places += 1;
                    mark.place = places;
                }
                if (mark.children != 0) {
                    mark.entered = 1;
                    at = marked(&marks, at.firstChild().?);
                    continue;
                }
                while (at != top) {
                    const above = marks.getPtr(at.parent_node.?).?;
                    if (above.entered < above.children) {
                        above.entered += 1;
                        at = marked(&marks, at.next_sibling.?);
                        continue :walk;
                    }
                    at = at.parent_node.?;
                }
                break;
            }
        }
        if (!attributes) return items[0..places];

        // By the node's place, and then the attribute's.
        const Placed = struct { u64, Item };
        const placed = try memory.alloc(Placed, items.len);
        for (items, placed) |item, *out| out.* = .{ @as(u64, marks.get(item.node).?.place) << 32 | (item.attribute +% 1), item };
        sorting.stable(Placed, placed, {}, struct {
            fn before(_: void, a: Placed, b: Placed) bool {
                return a[0] < b[0];
            }
        }.before);
        var count: usize = 0;
        for (placed, 0..) |one, i| {
            if (i != 0 and placed[i - 1][0] == one[0]) continue;
            items[count] = one[1];
            count += 1;
        }
        return items[0..count];
    }

    /// `node`, or the first sibling after it that is marked: there is one.
    fn marked(marks: anytype, node: *NodeBase) *NodeBase {
        var at = node;
        while (!marks.contains(at)) at = at.next_sibling.?;
        return at;
    }
};

/// Whether a walk goes on.
const Next = enum {
    on,
    /// No node after this one on this axis can pass.
    end,
    /// Nothing more is asked for.
    enough,
};

/// How many nodes of one axis came to each predicate that asks for a position.
const Reached = [most_counted]u32;

/// Takes the nodes that pass a step's test, as a walk comes to them: those that its predicates hold of go to `found`.
const Taker = struct {
    /// What the predicates are asked in; its memory is emptied after each node.
    e: *const Evaluation,
    step: *const Step,
    predicates: []const Predicate,
    found: *Set,
    into: *Memory,
    reached: Reached = @splat(0),

    inline fn take(self: *Taker, item: Item) anyerror!Next {
        if (self.predicates.len != 0) return self.ask(item);
        return if (try self.found.add(self.into, item)) .on else .enough;
    }

    fn ask(self: *Taker, item: Item) anyerror!Next {
        defer self.e.memory.empty();
        var counted: usize = 0;
        var end = false;
        for (self.predicates, 0..) |predicate, i| switch (predicate) {
            .node => |expr| if (!try self.e.boolean(expr, .{ .item = item })) return if (end) .end else .on,
            .nth => |n| {
                const position = self.reach(&counted);
                if (position < n) return .on;
                if (position > n) return .end;
                end = true;
            },
            .position => |expr| if (!try self.e.holds(expr, .{ .item = item, .position = self.reach(&counted) })) return if (end) .end else .on,
            // Only a step that counts among siblings asks it here (parser.zig).
            .last => if (!try self.e.isLast(self.step, self.predicates[0..i], item)) return .on,
            .size => invariant.fail(@src(), "a step that asks for the size lists its nodes"),
        };
        if (!try self.found.add(self.into, item)) return .enough;
        return if (end) .end else .on;
    }

    /// One more node came to the predicate: its position.
    fn reach(self: *Taker, counted: *usize) u32 {
        const count = &self.reached[counted.*];
        counted.* += 1;
        count.* += 1;
        return count.*;
    }
};

/// A node-set being made: its nodes as they come and, where one may come twice, a table of them, so that a node costs one look-up and not
/// a scan of the others (WebKit's LocationPath::evaluate and Union::evaluate keep a HashSet beside the vector).
const Set = struct {
    items: std.ArrayListUnmanaged(Item) = .empty,
    seen: std.HashMapUnmanaged(Item, void, Item.Key, 80) = .empty,
    repeats: bool = false,
    most: usize = std.math.maxInt(usize),

    /// False: it has as many as are asked for.
    fn add(self: *Set, memory: *Memory, item: Item) error{OutOfMemory}!bool {
        const allocator = memory.allocator();
        if (self.repeats and (try self.seen.getOrPut(allocator, item)).found_existing) return true;
        try self.items.append(allocator, item);
        return self.items.items.len < self.most;
    }
};

/// What is known of a node-set between location steps (WebKit tracks the same as NodeSet::isSorted and subtreesAreDisjoint).
const Shape = struct {
    /// In document order.
    sorted: bool,
    /// No member is an ancestor of another; an attribute's parent is its element.
    disjoint: bool,
    /// The step can come to one node from two context nodes.
    repeats: bool = false,
    /// One context node on a reverse axis: the step gives reverse document order.
    reversed: bool = false,

    /// The shape of what a step along `axis` makes of `count` nodes of `set`'s shape.
    fn after(set: Shape, axis: Axis, count: usize) Shape {
        if (count <= 1) return .{
            .sorted = true,
            .reversed = switch (axis) {
                .ancestor, .ancestor_or_self, .preceding, .preceding_sibling => true,
                else => false,
            },
            .disjoint = switch (axis) {
                .self, .parent, .child, .attribute, .namespace, .following_sibling, .preceding_sibling => true,
                else => false,
            },
        };
        return switch (axis) {
            // One node has one parent and one element: these never repeat a node.
            .self => .{ .sorted = set.sorted, .disjoint = set.disjoint },
            .child => .{ .sorted = set.sorted and set.disjoint, .disjoint = set.disjoint },
            // An element's attributes come right after it (section 5), so they keep the order of their elements, nested or not.
            .attribute => .{ .sorted = set.sorted, .disjoint = true },
            .descendant, .descendant_or_self => .{ .sorted = set.sorted and set.disjoint, .disjoint = false, .repeats = !set.disjoint },
            else => .{ .sorted = false, .disjoint = false, .repeats = true },
        };
    }
};

/// The texts below a node, those that have any.
const Texts = struct {
    top: *NodeBase,
    at: *NodeBase,

    fn next(self: *Texts) ?[]const u8 {
        while (following(self.at, self.top)) |node| {
            self.at = node;
            if (!isText(node.node_type)) continue;
            const text = character_data.Data.ofLeaf(node).getData();
            if (text.len != 0) return text;
        }
        return null;
    }
};

const Range = struct {
    least: f64,
    most: f64,

    /// The least and the greatest of the numbers that `texts` are, NaN aside; null when each is NaN.
    fn of(texts: []const []const u8) ?Range {
        var range: ?Range = null;
        for (texts) |text| {
            const n = numberOf(text);
            if (std.math.isNan(n)) continue;
            range = if (range) |r| .{ .least = @min(r.least, n), .most = @max(r.most, n) } else .{ .least = n, .most = n };
        }
        return range;
    }
};

/// A name test as descendant_elements.Judged asks it.
const NameFilter = struct {
    wanted: NameTest,
    html: bool,

    pub fn matches(self: *const NameFilter, name: *const ElementName) bool {
        return elementPasses(self.wanted, name, self.html);
    }
};

/// Whether an element called `name`, in an HTML document or not, passes `wanted` (section 2.3).
///
/// The browsers' own part (Blink xpath_step.cc and WebKit XPathStep.cpp, nodeMatchesBasicTest): in an HTML document a name with no prefix
/// is an HTML element's, whatever its case, and no other element's. HTML 3.4 (DOM trees, "Interactions with XPath and XSLT") has it so.
fn elementPasses(wanted: NameTest, name: *const ElementName, html: bool) bool {
    const uri = name.namespace_uri orelse "";
    // An empty namespace beside `*`, one that a resolver answered, restricts nothing.
    if (wanted.wildcard) return wanted.namespace == null or wanted.namespace.?.len == 0 or std.mem.eql(u8, wanted.namespace.?, uri);
    if (!html) return std.mem.eql(u8, wanted.namespace orelse "", uri) and std.mem.eql(u8, name.local_name, wanted.local);
    if (name.namespace == .html) return std.ascii.eqlIgnoreCase(name.local_name, wanted.local) and (wanted.namespace == null or std.mem.eql(u8, wanted.namespace.?, uri));
    return wanted.namespace != null and std.mem.eql(u8, wanted.namespace.?, uri) and std.mem.eql(u8, name.local_name, wanted.local);
}

/// Whether an attribute called `name` passes `wanted`; `html`: its element is an HTML element of an HTML document. What declares a
/// namespace is on no axis (section 5.3).
fn attributePasses(wanted: NameTest, name: *const attribute_names.QualifiedName, html: bool) bool {
    if (isNamespaceDeclaration(name)) return false;
    const uri = name.namespace_uri orelse "";
    if (wanted.wildcard) return wanted.namespace == null or wanted.namespace.?.len == 0 or std.mem.eql(u8, wanted.namespace.?, uri);
    if (!std.mem.eql(u8, wanted.namespace orelse "", uri)) return false;
    return if (html and wanted.namespace == null) std.ascii.eqlIgnoreCase(name.local_name, wanted.local) else std.mem.eql(u8, name.local_name, wanted.local);
}

fn isNamespaceDeclaration(name: *const attribute_names.QualifiedName) bool {
    return std.mem.eql(u8, name.namespace_uri orelse return false, infra.namespaces.XMLNS_NAMESPACE);
}

fn targetIs(node: *NodeBase, wanted: []const u8) bool {
    const instance = node.instance();
    var target = interfaces.ProcessingInstruction.get_target(instance) catch return false;
    defer target.deinit(instance.ctx.allocator);
    return std.mem.eql(u8, target.asSlice(), wanted);
}

fn isText(kind: u8) bool {
    return kind == NodeBase.TEXT_NODE or kind == NodeBase.CDATA_SECTION_NODE;
}

/// Whether `node` is below `top`.
fn contains(top: *const NodeBase, node: *const NodeBase) bool {
    var at = node.parent_node;
    while (at) |above| : (at = above.parent_node) if (above == top) return true;
    return false;
}

/// The node after `node` and all that is below it, in `top`'s tree.
fn past(node: *NodeBase, top: *NodeBase) ?*NodeBase {
    var at = node;
    while (at != top) : (at = at.parent_node orelse return null) if (at.next_sibling) |sibling| return sibling;
    return null;
}

const white_space = " \t\r\n";

fn isWhiteSpace(c: u8) bool {
    return std.mem.indexOfScalar(u8, white_space, c) != null;
}

/// The most bytes that `textBelowHas` keeps of the text before a node's.
const most_across = 64;

/// Whether `text` may have half of a surrogate pair in it, which WTF-8 writes from 0xED on; so do a few characters below them.
fn hasSurrogate(text: []const u8) bool {
    return std.mem.indexOfScalar(u8, text, 0xED) != null;
}

/// Where `wanted` first is in `text`.
fn indexOf(text: []const u8, wanted: []const u8) ?usize {
    if (wanted.len == 0) return 0;
    if (wanted.len > text.len) return null;
    const starts = text[0 .. text.len - wanted.len + 1];
    var from: usize = 0;
    while (std.mem.indexOfScalarPos(u8, starts, from, wanted[0])) |at| : (from = at + 1) {
        if (std.mem.eql(u8, text[at + 1 ..][0 .. wanted.len - 1], wanted[1..])) return at;
    }
    return null;
}

/// Section 4.4 number() of a string: optional white space, an optional minus sign, a Number, white space; anything else is NaN.
fn numberOf(input: []const u8) f64 {
    const text = std.mem.trim(u8, input, white_space);
    if (text.len == 0) return std.math.nan(f64);
    var i: usize = if (text[0] == '-') 1 else 0;
    var digits: usize = 0;
    while (i < text.len and std.ascii.isDigit(text[i])) : (i += 1) digits += 1;
    if (i < text.len and text[i] == '.') {
        i += 1;
        while (i < text.len and std.ascii.isDigit(text[i])) : (i += 1) digits += 1;
    }
    if (digits == 0 or i != text.len) return std.math.nan(f64);
    return std.fmt.parseFloat(f64, text) catch std.math.nan(f64);
}

/// Section 4.4 round(): to the nearest integer, the greater of two as near.
fn round(n: f64) f64 {
    if (!std.math.isFinite(n) or n == 0) return n;
    if (n < 0 and n >= -0.5) return -0.0;
    const below = @floor(n);
    return if (n - below < 0.5) below else below + 1;
}
