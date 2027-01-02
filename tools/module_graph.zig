//! For build.zig and the build files that it imports: what each program of a build is made
//! of, by numbers.
//!
//! There are about 1,500 modules for each platform, with 90,000 imports between them. A walk
//! by the modules' own tables asks a hash map about every import, and the build file asks
//! something of every module of every program: those walks were half of the 12 to 20 s that
//! each new configuration took (GitHub #1826). A build file runs unoptimized.

const std = @import("std");
const Module = std.Build.Module;

/// One for a whole build. A module gets its number when a walk first meets it, and the
/// imports that it has got or given up since are seen by the next walk.
pub const ModuleGraph = struct {
    gpa: std.mem.Allocator,
    numbers: std.AutoHashMapUnmanaged(*Module, u32) = .empty,
    modules: std.ArrayList(*Module) = .empty,
    imports: std.ArrayList(Imports) = .empty,
    /// The walk that met each module last, and the number of this one.
    met: std.ArrayList(u32) = .empty,
    walk: u32 = 0,
    /// The place of each module in the walk that met it last.
    places: std.ArrayList(u32) = .empty,
    /// The answers so far, by root: a program is asked about more than once.
    answers: std.AutoHashMapUnmanaged(*Module, []const *Module) = .empty,

    /// What a module imported when it was looked at last, and the numbers of those.
    const Imports = struct { seen: []const *Module = &.{}, numbers: []const u32 = &.{} };

    /// `root` and all that it imports, and what those import, each once and in the build
    /// system's order: the module, then what it imports, then what those import. Asked when
    /// every module of the program has its imports: the answer is kept.
    pub fn of(graph: *ModuleGraph, root: *Module) []const *Module {
        if (graph.answers.get(root)) |known| return known;
        const found = graph.reach(&.{root}, null);
        graph.answers.put(graph.gpa, root, found) catch @panic("OOM");
        return found;
    }

    /// `roots` and all that they import, as `of` has it of one, as it is now; without `except`
    /// and what nothing but that imports.
    pub fn reach(graph: *ModuleGraph, roots: []const *Module, except: ?*Module) []const *Module {
        var names: std.ArrayList([]const u8) = .empty;
        return graph.walkFrom(roots, except, &names, false);
    }

    /// Gives the build system its own answer about the program of root module `root`
    /// (`Module.getGraph`: each module, and the name by which the last import of it has it),
    /// which it asks for once of each program and puts together by a hash of every import. Said
    /// when nothing of the program changes any more. One that has it keeps it.
    pub fn say(graph: *ModuleGraph, root: *Module) void {
        if (root.cached_graph.modules.len != 0) return;
        var names: std.ArrayList([]const u8) = .empty;
        const modules = graph.walkFrom(&.{root}, null, &names, true);
        root.cached_graph = .{ .modules = modules, .names = names.items };
    }

    fn walkFrom(graph: *ModuleGraph, roots: []const *Module, except: ?*Module, names: *std.ArrayList([]const u8), named: bool) []const *Module {
        const gpa = graph.gpa;
        graph.walk += 1;
        var met: std.ArrayList(u32) = .empty;
        defer met.deinit(gpa);
        if (except) |module| graph.met.items[graph.number(module)] = graph.walk;
        for (roots) |root| {
            const start = graph.number(root);
            if (graph.met.items[start] == graph.walk) continue;
            graph.met.items[start] = graph.walk;
            graph.places.items[start] = @intCast(met.items.len);
            met.append(gpa, start) catch @panic("OOM");
            if (named) names.append(gpa, "root") catch @panic("OOM");
        }
        var at: usize = 0;
        while (at < met.items.len) : (at += 1) {
            const module = graph.modules.items[met.items[at]];
            for (graph.importsOf(met.items[at]), 0..) |imported, i| {
                if (graph.met.items[imported] != graph.walk) {
                    graph.met.items[imported] = graph.walk;
                    graph.places.items[imported] = @intCast(met.items.len);
                    met.append(gpa, imported) catch @panic("OOM");
                    if (named) names.append(gpa, module.import_table.keys()[i]) catch @panic("OOM");
                } else if (named) names.items[graph.places.items[imported]] = module.import_table.keys()[i];
            }
        }
        const found = gpa.alloc(*Module, met.items.len) catch @panic("OOM");
        for (found, met.items) |*module, n| module.* = graph.modules.items[n];
        return found;
    }

    /// The module of the program of root module `root` whose own root file is
    /// `sub_path` (relative to the build root); null when none is.
    pub fn moduleAt(graph: *ModuleGraph, root: *Module, sub_path: []const u8) ?*Module {
        for (graph.of(root)) |module| {
            const source = module.root_source_file orelse continue;
            if (source == .src_path and std.mem.eql(u8, source.src_path.sub_path, sub_path)) return module;
        }
        return null;
    }

    fn number(graph: *ModuleGraph, module: *Module) u32 {
        const entry = graph.numbers.getOrPut(graph.gpa, module) catch @panic("OOM");
        if (!entry.found_existing) {
            entry.value_ptr.* = @intCast(graph.modules.items.len);
            graph.modules.append(graph.gpa, module) catch @panic("OOM");
            graph.imports.append(graph.gpa, .{}) catch @panic("OOM");
            graph.met.append(graph.gpa, 0) catch @panic("OOM");
            graph.places.append(graph.gpa, 0) catch @panic("OOM");
        }
        return entry.value_ptr.*;
    }

    fn importsOf(graph: *ModuleGraph, at: u32) []const u32 {
        const now = graph.modules.items[at].import_table.values();
        const before = graph.imports.items[at];
        const same = sameFirst(before.seen, now);
        if (same == now.len and same == before.seen.len) return before.numbers;
        const numbers = graph.gpa.alloc(u32, now.len) catch @panic("OOM");
        @memcpy(numbers[0..same], before.numbers[0..same]);
        for (now[same..], numbers[same..]) |imported, *n| n.* = graph.number(imported);
        graph.imports.items[at] = .{ .seen = graph.gpa.dupe(*Module, now) catch @panic("OOM"), .numbers = numbers };
        return numbers;
    }
};

/// How many of the first modules of `a` and `b` are the same. Each walk asks it of every module, 90,000 imports in all, and
/// std's comparisons are not optimized in a build file either: eight at a time it is a tenth of their work.
fn sameFirst(a: []const *Module, b: []const *Module) usize {
    const shorter = @min(a.len, b.len);
    const Eight = @Vector(8, usize);
    var at: usize = 0;
    while (at + 8 <= shorter) : (at += 8) {
        const of_a: *align(@alignOf(usize)) const Eight = @ptrCast(a[at..].ptr);
        const of_b: *align(@alignOf(usize)) const Eight = @ptrCast(b[at..].ptr);
        if (@reduce(.Or, of_a.* != of_b.*)) break;
    }
    while (at < shorter and a[at] == b[at]) at += 1;
    return at;
}

const testing = std.testing;

/// A build with so many modules and nothing else, for the tests: what a walk reads of a module.
const Made = struct {
    arena: std.heap.ArenaAllocator,
    shared: std.Build.Graph,
    owner: std.Build,
    modules: [60]Module,

    fn init(made: *Made) void {
        made.arena = .init(testing.allocator);
        made.shared.arena = made.arena.allocator();
        made.owner.graph = &made.shared;
        for (&made.modules) |*module| {
            module.owner = &made.owner;
            module.import_table = .empty;
            module.cached_graph = .{ .modules = &.{}, .names = &.{} };
        }
    }

    fn import(made: *Made, from: usize, name: []const u8, to: usize) !void {
        try made.modules[from].import_table.put(made.arena.allocator(), name, &made.modules[to]);
    }
};

/// Holds that `graph` tells of each module as a program's root what the build system finds of it by itself.
fn expectTheBuildSystems(made: *Made, graph: *ModuleGraph) !void {
    for (&made.modules) |*root| {
        graph.say(root);
        const said = root.cached_graph;
        root.cached_graph = .{ .modules = &.{}, .names = &.{} };
        const its = root.getGraph();
        root.cached_graph = .{ .modules = &.{}, .names = &.{} };
        try testing.expectEqualSlices(*Module, its.modules, said.modules);
        try testing.expectEqual(its.names.len, said.names.len);
        for (its.names, said.names) |a, b| try testing.expectEqualStrings(a, b);
    }
}

test "what a program is made of is what the build system finds, with the imports that came since" {
    var made: Made = undefined;
    made.init();
    defer made.arena.deinit();
    const gpa = made.arena.allocator();
    for (0..made.modules.len) |i| for (0..i % 5) |k| {
        try made.import(i, try std.fmt.allocPrint(gpa, "import{d}", .{i * k % 7}), (i * 11 + k * 17 + 1) % made.modules.len);
    };
    var graph: ModuleGraph = .{ .gpa = gpa };
    try expectTheBuildSystems(&made, &graph);
    // One more import at the end, another module under a name that is there, a module that had none, and itself.
    try made.import(13, "more", 50);
    try made.import(24, made.modules[24].import_table.keys()[0], 7);
    try made.import(5, "first", 6);
    try made.import(44, "itself", 44);
    try expectTheBuildSystems(&made, &graph);
}

test "a walk leaves out the module that it is told to, and what only that one imports" {
    var made: Made = undefined;
    made.init();
    defer made.arena.deinit();
    for ([_][2]usize{ .{ 0, 1 }, .{ 0, 2 }, .{ 1, 3 }, .{ 2, 4 }, .{ 4, 0 } }) |edge| {
        try made.import(edge[0], try std.fmt.allocPrint(made.arena.allocator(), "m{d}", .{edge[1]}), edge[1]);
    }
    var graph: ModuleGraph = .{ .gpa = made.arena.allocator() };
    const m = &made.modules;
    try testing.expectEqualSlices(*Module, &.{ &m[0], &m[1], &m[2], &m[3], &m[4] }, graph.reach(&.{&m[0]}, null));
    try testing.expectEqualSlices(*Module, &.{ &m[0], &m[2], &m[4] }, graph.reach(&.{&m[0]}, &m[1]));
    try testing.expectEqualSlices(*Module, &.{ &m[2], &m[1], &m[4], &m[3], &m[0] }, graph.reach(&.{ &m[2], &m[1], &m[2] }, null));
    try testing.expectEqualSlices(*Module, &.{}, graph.reach(&.{&m[0]}, &m[0]));
}

test "how many of the first are the same, whatever the length" {
    var made: Made = undefined;
    made.init();
    defer made.arena.deinit();
    var list: [20]*Module = undefined;
    for (&list, 0..) |*one, i| one.* = &made.modules[i];
    for (0..list.len + 1) |n| for (0..list.len + 1) |k| try testing.expectEqual(@min(n, k), sameFirst(list[0..n], list[0..k]));
    for (0..list.len) |i| {
        var other = list;
        other[i] = &made.modules[40];
        try testing.expectEqual(i, sameFirst(&list, &other));
    }
}
