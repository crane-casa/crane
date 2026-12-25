//! The impl that codegen writes for a new interface, as a start for a person, exposes nothing (GitHub #223): each function in it is a stub
//! by its own classifier, so its member is on no object until somebody writes the body. A getter and an operation that may give null
//! answered null, and a constructor did nothing at all: copied into src/webidl/impls/, that is a member which lies.
const std = @import("std");
const codegen = @import("codegen");
const testing = std.testing;

fn expectAllStubs(root: []const u8, comptime name: []const u8, functions: usize) !void {
    const path = try std.fmt.allocPrint(testing.allocator, "{s}/impls_tmp/" ++ name ++ ".zig", .{root});
    defer testing.allocator.free(path);
    const source = try std.Io.Dir.cwd().readFileAllocOptions(testing.io, path, testing.allocator, .limited(1 << 20), .of(u8), 0);
    defer testing.allocator.free(source);
    var stubs = try codegen.stubs.classify(testing.allocator, source);
    defer stubs.deinit(testing.allocator);
    var seen: usize = 0;
    var exposed: usize = 0;
    var lines = std.mem.splitScalar(u8, source, '\n');
    while (lines.next()) |line| {
        const after = std.mem.cutPrefix(u8, line, "pub fn ") orelse continue;
        const function = after[0 .. std.mem.indexOfScalar(u8, after, '(') orelse continue];
        if (!codegen.stubs.isApiName(function)) continue;
        seen += 1;
        if (stubs.contains(function)) continue;
        exposed += 1;
        std.debug.print("{s}.{s} would be exposed\n", .{ name, function });
    }
    try testing.expectEqual(0, exposed);
    try testing.expectEqual(functions, seen);
}

test "parse2_impl_template: no member of a new interface is exposed before it is written" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(root);
    var config = codegen.config.CodegenConfig{ .allocator = testing.allocator, .dest_root = root };
    defer config.deinit();
    try codegen.processSources(testing.allocator, &.{"tests/codegen/fixtures/parse2_impl_template"}, &config);
    // The constructor, the four attributes with the one setter, the four operations and the anonymous getter.
    try expectAllStubs(root, "Thing", 11);
    try expectAllStubs(root, "Twice", 1);
}
