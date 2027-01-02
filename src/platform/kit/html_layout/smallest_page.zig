//! The smallest page that shows a fault: for the tests that change random pages, whose page is fifty elements with a dozen properties each when a layout that heard of the changes differs from one of
//! the same page made anew.
//!
//! What the page was at each read is kept (`Pages.add`), with what the layout was told in between. `smallest` goes through the last of these again and again, without a step, an element, a report or a
//! property, and leaves out what the fault does not need; `print` writes what is left. In a round of incremental_test.zig: `.shrinks = true`.
const std = @import("std");
const platform = @import("platform");
const test_tree = @import("test_tree.zig");

const Allocator = std.mem.Allocator;
const LayoutStyle = platform.LayoutStyle;
const Node = test_tree.Node;
const TestTree = test_tree.TestTree;

/// What a layout keeps of what it was told (`DocumentLayout.reports`; 0 is no child), and each transform that is another one (`Layout.invalidate`), of which it keeps none. What it makes of a report can hang
/// on where the node was just then, and a step knows only where all of them are in the end.
pub const Report = struct { node: u64, reason: platform.InvalidationReason, child: u64 };

/// How much a layout has done: two that were told the same of the same pages have done the same.
pub const Work = struct {
    passes: u64 = 0,
    whole_passes: u64 = 0,
    read: u64 = 0,
    skipped: u64 = 0,
    visits: u64 = 0,
    boxes: u64 = 0,
    styles: u64 = 0,
};

/// The page at one read, and what the layout was told since the one before.
pub const Step = struct {
    /// By their ids less 1, as a TestTree has them.
    nodes: []Node,
    top_layer: []const u64 = &.{},
    reports: []const Report = &.{},
    /// There were more than it keeps: it lays the whole page out.
    is_overflow: bool = false,
    /// The node whose box was read, or 0; and one that was only asked about, whether anything of it is seen.
    read: u64 = 0,
    asked: u64 = 0,
    /// The nodes that are others than before and that nobody told of, since the layout had said that it reads them again, or for they have no box: who goes through the steps does not tell of them either.
    /// (Of a page that was made smaller since any other is told, for which the reports say too little.)
    unsaid: []const u64 = &.{},
    /// Whether the revision of the tree moved (`TestTree.touch`): not for a style alone.
    moves: bool = true,
    /// The top layer while the page was read, which is another one behind that: `top_layer`.
    top_layer_read: ?[]const u64 = null,
    /// Where both layouts were asked what is there.
    points: [3]platform.Point = @splat(.{ .x = -1, .y = -1 }),
    /// A frame came before it (`Layout.noteFallbacks`), and how many reports the layout took.
    has_frame: bool = false,
    report_limit: ?usize = null,
    /// It was painted behind the read, with these numbers.
    paints: ?std.Random.DefaultPrng = null,
    /// What the layout had done by then (`Work`): who goes through the steps of a round finds the same at each.
    work: Work = .{},

    fn at(self: *const Step, id: u64) ?*Node {
        return if (id != 0 and id <= self.nodes.len) &self.nodes[id - 1] else null;
    }

    /// What was done with the page besides reading it.
    fn besides(self: *const Step) usize {
        return @as(usize, @intFromBool(self.paints != null)) + @intFromBool(self.has_frame) + @intFromBool(self.report_limit != null) + @intFromBool(self.asked != 0) + @intFromBool(self.points[0].x >= 0);
    }

    fn copy(self: *const Step, allocator: Allocator) Allocator.Error!Step {
        var out = self.*;
        out.nodes = try copyNodes(allocator, self.nodes);
        return out;
    }
};

/// Nodes as no layout has read them yet. Their lists and their texts are `allocator`'s, an arena's.
pub fn copyNodes(allocator: Allocator, nodes: []const Node) Allocator.Error![]Node {
    const out = try allocator.dupe(Node, nodes);
    for (out) |*node| {
        node.children = try node.children.clone(allocator);
        node.attributes = try node.attributes.clone(allocator);
        node.text = try allocator.dupe(u8, node.text);
        node.answered, node.resolved, node.styled = .{ null, null, false };
        node.widths_given, node.width_given = .{ 0, null };
    }
    return out;
}

/// Whether a layout that read `old` has to be told of `new`, for what of it: of a page that was made smaller the reports do not say all.
pub fn changeOf(old: *const Node, new: *const Node) ?platform.InvalidationReason {
    if (!std.mem.eql(u64, old.children.items, new.children.items)) return .tree;
    if (!std.mem.eql(u8, old.text, new.text)) return if (new.kind == .text) .text else .style;
    if (!sameStyle(&old.style, &new.style) or !same(old.of_container, new.of_container)) return .style;
    return if (!std.meta.eql(old.natural, new.natural)) .attribute else null;
}

/// Whether one of `reports` tells that node `id`, which is `node` now, may be another one: for a pseudo-element its element's does.
pub fn isTold(reports: []const Report, node: *const Node, id: u64) bool {
    const of_element = switch (node.kind) {
        .element, .text, .document, .none => false,
        else => true,
    };
    return for (reports) |report| {
        if (report.reason != .transform and (report.node == id or of_element and report.node == node.parent)) break true;
    } else false;
}

pub const Pages = struct {
    kept: std.heap.ArenaAllocator,
    /// For one try.
    brief: std.heap.ArenaAllocator,
    steps: []Step = &.{},
    /// How often the fault was looked for.
    tries: usize = 0,
    /// The tree's, at the last of them.
    revision: u64 = 0,

    pub fn init(allocator: Allocator) Pages {
        return .{ .kept = .init(allocator), .brief = .init(allocator) };
    }

    pub fn deinit(self: *Pages) void {
        self.kept.deinit();
        self.brief.deinit();
    }

    pub fn add(self: *Pages, tree: *const TestTree, reports: []const Report) Allocator.Error!void {
        const allocator = self.kept.allocator();
        var unsaid: std.ArrayList(u64) = .empty;
        if (self.steps.len != 0) for (self.steps[self.steps.len - 1].nodes, 1..) |*old, id| {
            const new = &tree.nodes.items[id - 1];
            if (!old.freed and changeOf(old, new) != null and !isTold(reports, new, id)) try unsaid.append(allocator, id);
        };
        const top_layer = try allocator.dupe(u64, tree.top_layer.items);
        const step: Step = .{ .nodes = try copyNodes(allocator, tree.nodes.items), .top_layer = top_layer, .top_layer_read = top_layer, .reports = try allocator.dupe(Report, reports), .unsaid = unsaid.items, .moves = tree.revision_value != self.revision };
        self.revision = tree.revision_value;
        self.steps = try std.mem.concat(allocator, Step, &.{ self.steps, &.{step} });
    }

    /// Takes away from the steps what `hasFault(context, steps)` does not need to be true, until there is nothing more; false where it is not true of all of them.
    pub fn smallest(self: *Pages, context: anytype, comptime hasFault: fn (@TypeOf(context), []const Step) anyerror!bool) !bool {
        const Try = struct {
            pages: *Pages,
            context: @TypeOf(context),

            /// The steps as they are now, to take something from.
            fn begin(own: @This()) Allocator.Error![]Step {
                _ = own.pages.brief.reset(.{ .retain_with_limit = 64 << 20 });
                const out = try own.pages.brief.allocator().dupe(Step, own.pages.steps);
                for (out) |*step| step.* = try step.copy(own.pages.brief.allocator());
                return out;
            }

            fn holds(own: @This(), steps: []const Step) !bool {
                own.pages.tries += 1;
                if (!try hasFault(own.context, steps)) return false;
                const allocator = own.pages.kept.allocator();
                const out = try allocator.dupe(Step, steps);
                for (out) |*step| {
                    step.* = try step.copy(allocator);
                    step.reports = try allocator.dupe(Report, step.reports);
                }
                own.pages.steps = out;
                return true;
            }
        };
        const one: Try = .{ .pages = self, .context = context };
        if (!try one.holds(self.steps)) return false;
        // (Most often what was there last, and what it is now.)
        for (2..self.steps.len) |count| if (try one.holds((try one.begin())[self.steps.len - count ..])) break;
        // (Each round takes something away.)
        while (true) {
            const before = self.size();
            try self.fewerBesides(one);
            try self.fewerSteps(one);
            try self.fewerNodes(one);
            try self.fewerReports(one);
            try self.fewerChanges(one);
            try self.plainerStyles(one);
            if (self.size() == before) return true;
        }
    }

    /// Of how much the steps are: less with each thing that is taken away.
    fn size(self: *const Pages) usize {
        const plain: LayoutStyle = .{};
        var out: usize = self.steps.len;
        for (self.steps, 0..) |*step, n| {
            out += step.reports.len + step.besides();
            for (step.nodes, 1..) |*node, id| {
                out += node.children.items.len + @intFromBool(node.of_container != null);
                inline for (@typeInfo(LayoutStyle).@"struct".field_names) |name| {
                    out += @intFromBool(!same(@field(node.style, name), @field(plain, name)));
                    if (n + 1 < self.steps.len) if (self.steps[n + 1].at(id)) |next| {
                        out += @intFromBool(!same(@field(node.style, name), @field(next.style, name)));
                    };
                }
            }
        }
        return out;
    }

    /// At all steps, or at each.
    fn fewerBesides(self: *Pages, one: anytype) !void {
        const plain: Step = .{ .nodes = &.{} };
        inline for (.{ "paints", "has_frame", "report_limit", "asked", "points" }) |name| {
            const count = for (self.steps, 0..) |*step, n| {
                if (step.besides() != 0) break self.steps.len - n;
            } else 0;
            if (count != 0) {
                const steps = try one.begin();
                for (steps) |*step| @field(step, name) = @field(plain, name);
                if (!try one.holds(steps)) for (0..self.steps.len) |n| {
                    if (std.meta.eql(@field(self.steps[n], name), @field(plain, name))) continue;
                    const less = try one.begin();
                    @field(less[n], name) = @field(plain, name);
                    _ = try one.holds(less);
                };
            }
        }
    }

    fn fewerSteps(self: *Pages, one: anytype) !void {
        var n: usize = 0;
        while (self.steps.len > 2 and n + 1 < self.steps.len) {
            const steps = try one.begin();
            // What it was told is told with the next one.
            steps[n + 1].reports = try std.mem.concat(self.brief.allocator(), Report, &.{ steps[n].reports, steps[n + 1].reports });
            steps[n + 1].moves = steps[n].moves or steps[n + 1].moves;
            steps[n + 1].is_overflow = steps[n].is_overflow or steps[n + 1].is_overflow;
            std.mem.copyForwards(Step, steps[n..], steps[n + 1 ..]);
            if (!try one.holds(steps[0 .. steps.len - 1])) n += 1;
        }
    }

    /// (The html element and its body stay.)
    fn fewerNodes(self: *Pages, one: anytype) !void {
        var id: u64 = 0;
        for (self.steps) |*step| id = @max(id, step.nodes.len);
        while (id > 3) : (id -= 1) {
            for ([_]bool{ false, true }) |keeps_children| {
                const steps = try one.begin();
                var was_there = false;
                for (steps) |*step| for (step.nodes, 1..) |*parent, parent_id| {
                    const place = std.mem.indexOfScalar(u64, parent.children.items, id) orelse continue;
                    was_there = true;
                    _ = parent.children.orderedRemove(place);
                    const node = step.at(id).?;
                    node.parent = 0;
                    if (!keeps_children) break;
                    try parent.children.insertSlice(self.brief.allocator(), place, node.children.items);
                    for (node.children.items) |child| step.at(child).?.parent = parent_id;
                    node.children = .empty;
                    break;
                };
                if (!was_there or try one.holds(steps)) break;
            }
        }
    }

    /// Those of a node that is what it was: a change that nobody tells of would be another fault.
    fn fewerReports(self: *Pages, one: anytype) !void {
        for (0..self.steps.len) |n| {
            var place: usize = 0;
            while (place < self.steps[n].reports.len) {
                const id = self.steps[n].reports[place].node;
                if (n != 0) if (self.steps[n - 1].at(id)) |old| if (self.steps[n].at(id)) |new| if (changeOf(old, new) != null) {
                    place += 1;
                    continue;
                };
                const steps = try one.begin();
                steps[n].reports = try std.mem.concat(self.brief.allocator(), Report, &.{ steps[n].reports[0..place], steps[n].reports[place + 1 ..] });
                if (!try one.holds(steps)) place += 1;
            }
        }
    }

    /// A style that is what it will be at the next step already, whole or in one property.
    fn fewerChanges(self: *Pages, one: anytype) !void {
        for (0..self.steps.len - 1) |n| for (1..self.steps[n].nodes.len + 1) |id| {
            const next = self.steps[n + 1].at(id) orelse continue;
            if (sameStyle(&self.steps[n].at(id).?.style, &next.style)) continue;
            const steps = try one.begin();
            steps[n].at(id).?.style = steps[n + 1].at(id).?.style;
            if (try one.holds(steps)) continue;
            // (A length that is a calculation has its steps in its own style.)
            if (next.style.step_count != 0 or self.steps[n].at(id).?.style.step_count != 0) continue;
            inline for (@typeInfo(LayoutStyle).@"struct".field_names) |name| if (!same(@field(self.steps[n].at(id).?.style, name), @field(self.steps[n + 1].at(id).?.style, name))) {
                const less = try one.begin();
                @field(less[n].at(id).?.style, name) = @field(less[n + 1].at(id).?.style, name);
                _ = try one.holds(less);
            };
        };
    }

    /// A style without one of its properties, at all steps.
    fn plainerStyles(self: *Pages, one: anytype) !void {
        @setEvalBranchQuota(100_000);
        const plain: LayoutStyle = .{};
        var most: usize = 0;
        for (self.steps) |*step| most = @max(most, step.nodes.len);
        for (1..most + 1) |id| {
            inline for (@typeInfo(LayoutStyle).@"struct".field_names) |name| {
                const is_said = for (self.steps) |*step| {
                    if (step.at(id)) |node| if (!same(@field(node.style, name), @field(plain, name))) break true;
                } else false;
                if (is_said and comptime !isOfOthers(name)) {
                    const steps = try one.begin();
                    for (steps) |*step| if (step.at(id)) |node| {
                        @field(node.style, name) = @field(plain, name);
                    };
                    _ = try one.holds(steps);
                }
            }
            try self.without(one, id, .pictures);
            try self.without(one, id, .steps);
            const is_part = for (self.steps) |*step| {
                if (step.at(id)) |node| if (node.of_container != null) break true;
            } else false;
            if (!is_part) continue;
            const steps = try one.begin();
            for (steps) |*step| if (step.at(id)) |node| {
                node.of_container = null;
            };
            _ = try one.holds(steps);
        }
    }

    /// A list goes with how long it is, and the steps of calculations once no length has any.
    fn without(self: *Pages, one: anytype, id: u64, list: enum { pictures, steps }) !void {
        const is_said = for (self.steps) |*step| {
            const node = step.at(id) orelse continue;
            if (list == .steps and hasCalculations(&node.style)) return;
            if ((if (list == .steps) node.style.step_count else node.style.picture_count) != 0) break true;
        } else false;
        if (!is_said) return;
        const steps = try one.begin();
        for (steps) |*step| if (step.at(id)) |node| switch (list) {
            .steps => {
                node.style.steps = null;
                node.style.step_count = 0;
            },
            .pictures => {
                node.style.pictures = null;
                node.style.picture_count = 0;
            },
        };
        _ = try one.holds(steps);
    }

    /// Each step as it is now: what the layout was told, and the page, a line for each node with what its style says.
    pub fn print(self: *const Pages) void {
        std.debug.print("THE SMALLEST PAGE, after {d} tries\n", .{self.tries});
        for (self.steps, 0..) |*step, n| {
            std.debug.print("-- step {d}, top layer {any}, read {d}, nobody told of {any}, told of:", .{ n, step.top_layer, step.read, step.unsaid });
            for (step.reports) |report| std.debug.print(" {t} {d} {d};", .{ report.reason, report.node, report.child });
            std.debug.print("\n", .{});
            printNode(step, 1, 0);
        }
    }
};

/// Whether the property is one that others go by (`Pages.without`).
fn isOfOthers(comptime name: []const u8) bool {
    @setEvalBranchQuota(100_000);
    return for ([_][]const u8{ "steps", "step_count", "pictures", "picture_count" }) |one| {
        if (std.mem.eql(u8, name, one)) break true;
    } else false;
}

fn hasCalculations(style: *const LayoutStyle) bool {
    // (A track, and a place in a grid, may have some.)
    if (style.grid != null or style.placement != null or style.anchors != null) return true;
    inline for (@typeInfo(LayoutStyle).@"struct".field_names) |name| {
        const value = @field(style, name);
        switch (@TypeOf(value)) {
            platform.LayoutLength => if (value.step_count != 0) return true,
            [4]platform.LayoutLength => for (value) |one| if (one.step_count != 0) return true,
            else => {},
        }
    }
    return false;
}

fn printNode(step: *const Step, id: u64, depth: usize) void {
    const node = step.at(id).?;
    for (0..depth) |_| std.debug.print("  ", .{});
    std.debug.print("{d} {t} {s}", .{ id, node.kind, node.name });
    if (node.text.len != 0) std.debug.print(" \"{s}\"", .{node.text});
    const plain: LayoutStyle = .{};
    if (node.has_style) inline for (@typeInfo(LayoutStyle).@"struct".field_names) |name| {
        const value = @field(node.style, name);
        if (!same(value, @field(plain, name)) and comptime !isOfOthers(name)) printValue(&node.style, name, value, @field(plain, name));
    };
    if (node.of_container) |percent| std.debug.print(" ({d}% of its container)", .{percent});
    if (!std.meta.eql(node.natural, platform.NaturalSize{})) std.debug.print(" natural={any}", .{node.natural});
    if (!std.meta.eql(node.moves, platform.BoxTransforms{})) std.debug.print(" moves={any}", .{node.moves});
    std.debug.print("{s}{s}\n", .{ if (node.half_turn) " half_turn" else "", if (node.on_path) " on_path" else "" });
    for (node.children.items) |child| printNode(step, child, depth + 1);
}

fn printValue(style: *const LayoutStyle, comptime name: []const u8, value: anytype, plain: @TypeOf(value)) void {
    const T = @TypeOf(value);
    if (T == platform.LayoutLength) return printLength(style, name, &value);
    if (T == platform.LayoutDisplay) return std.debug.print(" {s}={t}/{t}/{t}/{t}", .{ name, value.box, value.outer, value.inner, value.internal });
    if (T == ?*const platform.LayoutGrid) return if (value) |grid| printGrid(style, grid);
    if (T == ?*const platform.LayoutAnchors) return if (value) |anchors| printAnchors(anchors);
    switch (@typeInfo(T)) {
        .@"enum" => std.debug.print(" {s}={t}", .{ name, value }),
        .optional => if (value) |own| std.debug.print(" {s}={any}", .{ name, if (@typeInfo(@TypeOf(own)) == .pointer and @typeInfo(@TypeOf(own)).pointer.size == .one) own.* else own }),
        .array => inline for (value, plain, 0..) |own, other, n| if (!same(own, other)) printValue(style, std.fmt.comptimePrint("{s}[{d}]", .{ name, n }), own, other),
        else => std.debug.print(" {s}={any}", .{ name, value }),
    }
}

/// (A calculation as its steps, the last of which takes the ones before.)
fn printLength(style: *const LayoutStyle, name: []const u8, length: *const platform.LayoutLength) void {
    std.debug.print(" {s}={t}:{d}+{d}%", .{ name, length.kind, length.px, length.percent });
    if (length.step_count != 0) if (style.steps) |steps| for (steps[length.first_step..][0..length.step_count]) |*step| std.debug.print("[{t} {d}+{d}%]", .{ step.kind, step.px, step.percent });
}

fn printGrid(style: *const LayoutStyle, grid: *const platform.LayoutGrid) void {
    for ([_]*const @TypeOf(grid.columns){ &grid.columns, &grid.rows }, [_][]const u8{ "columns", "rows" }) |tracks, name| {
        std.debug.print(" {s}=(", .{name});
        if (tracks.tracks) |all| for (all[0..tracks.track_count]) |*track| {
            printLength(style, "", &track.min);
            printLength(style, "", &track.max);
            if (track.kind != .plain) std.debug.print(" {t} {d}fr", .{ track.kind, track.flex });
            std.debug.print(",", .{});
        };
        std.debug.print("){s}", .{if (tracks.subgrid) "subgrid" else ""});
    }
    std.debug.print(" grid={any}", .{grid.*});
}

/// (A name as its number and its tree's.)
fn printAnchors(anchors: *const platform.LayoutAnchors) void {
    std.debug.print(" anchors=(", .{});
    for ([_]?[*]const platform.LayoutAnchors.Name{ anchors.names, anchors.scopes, anchors.around }, [_]u32{ anchors.name_count, anchors.scope_count, anchors.around_count }, [_][]const u8{ "names", "scopes", "around" }) |list, count, name| {
        if (count != 0) if (list) |all| {
            std.debug.print("{s}", .{name});
            for (all[0..count]) |one| std.debug.print(" {d}:{d}", .{ one.name, one.tree });
            std.debug.print(", ", .{});
        };
    }
    if (anchors.questions) |all| for (all[0..anchors.question_count], 0..) |*one, n| std.debug.print("question {d}: {any}, ", .{ n, one.* });
    for (anchors.optionsOf()) |*option| std.debug.print("option {any}, ", .{option.*});
    const plain: platform.LayoutAnchors = .{};
    inline for (.{ "default", "default_name", "implicit", "area", "order", "sight" }) |name| if (!std.meta.eql(@field(anchors, name), @field(plain, name))) std.debug.print("{s} {any}, ", .{ name, @field(anchors, name) });
    std.debug.print(")", .{});
}

fn sameStyle(a: *const LayoutStyle, b: *const LayoutStyle) bool {
    inline for (@typeInfo(LayoutStyle).@"struct".field_names) |name| if (!same(@field(a, name), @field(b, name))) return false;
    return true;
}

/// (What is no number is what it was: a length that nobody has said is one.)
fn same(a: anytype, b: @TypeOf(a)) bool {
    return switch (@typeInfo(@TypeOf(a))) {
        .float => a == b or std.math.isNan(a) and std.math.isNan(b),
        .optional => if (a) |one| (if (b) |other| same(one, other) else false) else b == null,
        else => std.meta.eql(a, b),
    };
}

test "a page comes down to what its fault needs" {
    const allocator = std.testing.allocator;
    var tree = try TestTree.init(allocator);
    defer tree.deinit();
    _, const body = try test_tree.page(&tree);
    var pages: Pages = .init(allocator);
    defer pages.deinit();
    // A float in a grid container, whose width was 50 px, among others, and in one more box.
    var grid = test_tree.block();
    grid.display.inner = .grid;
    grid.font_size = 20;
    var floated = test_tree.block();
    floated.float = .left;
    floated.width = .{ .kind = .length, .px = 50 };
    floated.height = .{ .kind = .length, .px = 70 };
    _ = try tree.element(body, "p", test_tree.block());
    const outer = try tree.element(body, "div", grid);
    const between = try tree.element(outer, "div", test_tree.block());
    const it = try tree.element(between, "div", floated);
    _ = try tree.text(it, "XX");
    _ = try tree.text(outer, "X");
    try pages.add(&tree, &.{});
    tree.at(outer).style.min_width = .{ .kind = .length, .px = 3 };
    try pages.add(&tree, &.{.{ .node = outer, .reason = .style, .child = 0 }});
    tree.at(it).style.width.px = 60;
    try pages.add(&tree, &.{ .{ .node = it, .reason = .style, .child = 0 }, .{ .node = between, .reason = .attribute, .child = 0 } });
    try std.testing.expect(try pages.smallest({}, struct {
        fn hasFault(_: void, steps: []const Step) !bool {
            if (steps.len < 2) return false;
            return widthIn(&steps[steps.len - 2], 1, false) == 50 and widthIn(&steps[steps.len - 1], 1, false) == 60;
        }

        /// Of the first float in a grid container below `id`.
        fn widthIn(step: *const Step, id: u64, in_grid: bool) ?f64 {
            const node = step.at(id).?;
            if (in_grid and node.style.float == .left) return node.style.width.px;
            for (node.children.items) |child| if (widthIn(step, child, in_grid or node.style.display.inner == .grid)) |width| return width;
            return null;
        }
    }.hasFault));
    try std.testing.expectEqual(2, pages.steps.len);
    const plain: LayoutStyle = .{};
    for (pages.steps, [_]f64{ 50, 60 }) |*step, width| {
        try std.testing.expectEqualSlices(u64, &.{outer}, step.at(body).?.children.items);
        try std.testing.expectEqualSlices(u64, &.{it}, step.at(outer).?.children.items);
        try std.testing.expectEqual(0, step.at(it).?.children.items.len);
        try std.testing.expectEqual(width, step.at(it).?.style.width.px);
        try std.testing.expect(same(step.at(it).?.style.height, plain.height) and step.at(outer).?.style.font_size == plain.font_size);
    }
    // What is another one at the last step is told still, and nothing else.
    try std.testing.expectEqualSlices(Report, &.{.{ .node = it, .reason = .style, .child = 0 }}, pages.steps[1].reports);
}
