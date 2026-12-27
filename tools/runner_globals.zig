//! Which of src/'s global variables a test program's runner compares before
//! and after each test (tests/test_runner/globals.zig), for build.zig.
//!
//! lint-global-state's inventory, tools/global_state_baseline.txt, has every
//! mutable global of src/. build.zig reads it once, and writes into the
//! `suite.zig` of each test program those that lie under a module root which
//! the program imports (`write`; the same roots as `suite.roots`), with the way
//! from the root to the variable. So a program is compiled again when a
//! variable of its own changes in the inventory, and not when another does.
//!
//! The runner used to have the text itself and read it at compile time, letter
//! by letter, in every test program: more than half of the work of a small one,
//! of whose directories no file is in the inventory (GitHub #1939).

const std = @import("std");

/// A variable of the inventory that Zig declares. C++'s cannot be read from Zig.
pub const Variable = struct {
    path: []const u8,
    name: []const u8,
    class: []const u8,

    /// How the runner compares it: a constant that is made once, and a counter
    /// that only rises, not at all; what the process start makes, as that; the
    /// rest must be as it was.
    fn compare(variable: Variable) []const u8 {
        for ([_][]const u8{ "P-const", "D" }) |class| if (std.mem.eql(u8, variable.class, class)) return "never";
        return if (variable.isHook()) "start" else "held";
    }

    /// Whether it is what the process start makes: its file is a hook module.
    fn isHook(variable: Variable) bool {
        return std.mem.eql(u8, variable.class, "H") or std.mem.eql(u8, variable.class, "P-res");
    }
};

/// A module root that a test program imports: its directory, with the slash
/// at the end, and the name that the program imports it by.
pub const Root = struct { directory: []const u8, import: []const u8 };

/// The directories of which no runner may read a variable, and why.
pub const never_read = [_]struct { directory: []const u8, why: []const u8 }{
    .{ .directory = "src/webidl/impls/", .why = "only an impl's own interface may name it" },
    .{ .directory = "src/runtime/engines/", .why = "only an engine's adapter names the engine" },
};

/// The Zig variables of the inventory `text`, in its order, which is by file.
/// They are slices of `text`.
pub fn parse(arena: std.mem.Allocator, text: []const u8) ![]const Variable {
    var variables: std.ArrayList(Variable) = .empty;
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line[0] == '#') continue;
        // path name count kind class, and a hash of the declaration.
        var columns = std.mem.tokenizeScalar(u8, line, ' ');
        const path = columns.next() orelse continue;
        const name = columns.next() orelse continue;
        _ = columns.next() orelse continue;
        _ = columns.next() orelse continue;
        const class = columns.next() orelse continue;
        if (std.mem.endsWith(u8, path, ".zig")) try variables.append(arena, .{ .path = path, .name = name, .class = class });
    }
    return variables.items;
}

/// The root of `roots` that has the file `path`, the deepest one; null where
/// none has it, or no runner may read it.
pub fn rootOf(path: []const u8, roots: []const Root) ?Root {
    for (never_read) |never| if (std.mem.startsWith(u8, path, never.directory)) return null;
    var found: ?Root = null;
    for (roots) |root| if (std.mem.startsWith(u8, path, root.directory)) {
        if (found == null or root.directory.len > found.?.directory.len) found = root;
    };
    return found;
}

/// What a test program's `suite.zig` says of the variables under its `roots`:
/// `globals`, a list of tests/test_runner/globals.zig's `File`. Sets `given`
/// for each of `variables` that is in it.
pub fn write(w: *std.Io.Writer, variables: []const Variable, roots: []const Root, given: []bool) !void {
    try w.writeAll(
        \\/// The global variables under those roots, from lint-global-state's inventory
        \\/// (tools/runner_globals.zig).
        \\pub const globals: []const @import("globals.zig").File = &.{
        \\
    );
    var at: usize = 0;
    while (at < variables.len) {
        const path = variables[at].path;
        var end = at + 1;
        while (end < variables.len and std.mem.eql(u8, variables[end].path, path)) end += 1;
        defer at = end;
        const root = rootOf(path, roots) orelse continue;
        @memset(given[at..end], true);

        try w.print("    .{{ .path = \"{f}\", .root = @import(\"{f}\"), .way = &.{{", .{ std.zig.fmtString(path), std.zig.fmtString(root.import) });
        var way = std.mem.tokenizeScalar(u8, path[root.directory.len .. path.len - ".zig".len], '/');
        var first = true;
        while (way.next()) |segment| {
            // A directory's root.zig is the directory itself.
            if (std.mem.eql(u8, segment, "root") and way.peek() == null) break;
            try w.print("{s}\"{f}\"", .{ if (first) " " else ", ", std.zig.fmtString(segment) });
            first = false;
        }
        const hook = for (variables[at..end]) |variable| {
            if (variable.isHook()) break true;
        } else false;
        try w.print("{s}}}, .hook = {}, .variables = &.{{\n", .{ if (first) "" else " ", hook });
        for (variables[at..end]) |variable| {
            try w.print("        .{{ .name = \"{f}\", .parts = &.{{", .{std.zig.fmtString(variable.name)});
            var parts = std.mem.tokenizeScalar(u8, variable.name, '.');
            first = true;
            while (parts.next()) |part| : (first = false) try w.print("{s}\"{f}\"", .{ if (first) " " else ", ", std.zig.fmtString(part) });
            try w.print(" }}, .compare = .{s} }},\n", .{variable.compare()});
        }
        try w.writeAll("    } },\n");
    }
    try w.writeAll("};\n\n");
}

/// A line for each of `variables` that no test program was `given`, though a
/// runner may read it: its directory is one that no test program imports the
/// root of. Empty when there is none.
pub fn lost(arena: std.mem.Allocator, variables: []const Variable, given: []const bool) ![]const u8 {
    var text: std.Io.Writer.Allocating = .init(arena);
    for (variables, given) |variable, got| {
        if (got) continue;
        for (never_read) |never| {
            if (std.mem.startsWith(u8, variable.path, never.directory)) break;
        } else try text.writer.print("\n  {s} {s}", .{ variable.path, variable.name });
    }
    return text.written();
}

const testing = std.testing;

const sample =
    \\# path name count kind class decl
    \\src/a/deep/root.zig steps 1 G H decl:01
    \\src/a/one.zig next_id 1 G I/engine decl:02
    \\src/a/one.zig Table.Row.slots 1 G P-const decl:03
    \\src/b/two.zig hooks 1 G P-res decl:04
    \\src/b/two.zig per_thread 1 TL C decl:05
    \\src/b/inner/three.zig reads 1 G D decl:06
    \\src/runtime/engines/x/agents.zig agents 1 G P-res decl:07
    \\src/runtime/engines/x/glue.cpp g_live 1 C++G D decl:08
    \\src/webidl/impls/Node.zig next_id 1 G I/engine decl:09
    \\
;

fn written(arena: std.mem.Allocator, roots: []const Root, given: []bool) ![]const u8 {
    var text: std.Io.Writer.Allocating = .init(arena);
    try write(&text.writer, try parse(arena, sample), roots, given);
    return text.written();
}

test "a program has the variables under the roots that it imports, each with the way to it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var given: [8]bool = @splat(false);
    try testing.expectEqualStrings(
        \\/// The global variables under those roots, from lint-global-state's inventory
        \\/// (tools/runner_globals.zig).
        \\pub const globals: []const @import("globals.zig").File = &.{
        \\    .{ .path = "src/a/deep/root.zig", .root = @import("a"), .way = &.{ "deep" }, .hook = true, .variables = &.{
        \\        .{ .name = "steps", .parts = &.{ "steps" }, .compare = .start },
        \\    } },
        \\    .{ .path = "src/a/one.zig", .root = @import("a"), .way = &.{ "one" }, .hook = false, .variables = &.{
        \\        .{ .name = "next_id", .parts = &.{ "next_id" }, .compare = .held },
        \\        .{ .name = "Table.Row.slots", .parts = &.{ "Table", "Row", "slots" }, .compare = .never },
        \\    } },
        \\};
        \\
        \\
    , try written(arena.allocator(), &.{.{ .directory = "src/a/", .import = "a" }}, &given));
    try testing.expectEqualSlices(bool, &.{ true, true, true, false, false, false, false, false }, &given);
}

test "a file belongs to the deepest root above it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var given: [8]bool = @splat(false);
    try testing.expectEqualStrings(
        \\/// The global variables under those roots, from lint-global-state's inventory
        \\/// (tools/runner_globals.zig).
        \\pub const globals: []const @import("globals.zig").File = &.{
        \\    .{ .path = "src/a/deep/root.zig", .root = @import("deep"), .way = &.{}, .hook = true, .variables = &.{
        \\        .{ .name = "steps", .parts = &.{ "steps" }, .compare = .start },
        \\    } },
        \\    .{ .path = "src/b/two.zig", .root = @import("b"), .way = &.{ "two" }, .hook = true, .variables = &.{
        \\        .{ .name = "hooks", .parts = &.{ "hooks" }, .compare = .start },
        \\        .{ .name = "per_thread", .parts = &.{ "per_thread" }, .compare = .held },
        \\    } },
        \\    .{ .path = "src/b/inner/three.zig", .root = @import("b"), .way = &.{ "inner", "three" }, .hook = false, .variables = &.{
        \\        .{ .name = "reads", .parts = &.{ "reads" }, .compare = .never },
        \\    } },
        \\};
        \\
        \\
    , try written(arena.allocator(), &.{ .{ .directory = "src/b/", .import = "b" }, .{ .directory = "src/a/deep/", .import = "deep" } }, &given));
}

test "no program has a variable of an impl or of an engine, whatever it imports" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var given: [8]bool = @splat(false);
    const text = try written(arena.allocator(), &.{ .{ .directory = "src/runtime/engines/x/", .import = "engine_adapter" }, .{ .directory = "src/webidl/", .import = "webidl" }, .{ .directory = "src/runtime/", .import = "runtime" } }, &given);
    try testing.expect(std.mem.indexOf(u8, text, ".path") == null);
    try testing.expectEqualSlices(bool, &@as([8]bool, @splat(false)), &given);
}

test "a variable that no program was given is named, but for those that no runner may read" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const variables = try parse(arena.allocator(), sample);
    try testing.expectEqual(8, variables.len);
    var given: [8]bool = @splat(false);
    _ = try written(arena.allocator(), &.{.{ .directory = "src/a/", .import = "a" }}, &given);
    try testing.expectEqualStrings(
        \\
        \\  src/b/two.zig hooks
        \\  src/b/two.zig per_thread
        \\  src/b/inner/three.zig reads
    , try lost(arena.allocator(), variables, &given));
    _ = try written(arena.allocator(), &.{.{ .directory = "src/b/", .import = "b" }}, &given);
    try testing.expectEqualStrings("", try lost(arena.allocator(), variables, &given));
}
