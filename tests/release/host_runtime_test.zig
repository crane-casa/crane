//! tools/release/host_runtime.zig: what the release library has of Zig's compiler_rt, and what it leaves to the C library of the program that it is
//! linked into (GitHub #1220).

const std = @import("std");
const testing = std.testing;
const host_runtime = @import("release_host_runtime");
const symbols = @import("object_symbols.zig");
const fixtures = @import("release_fixtures");

test "an export that the C library has is left out, in one place, and a toolchain that exports another way is an error" {
    const before = "const std = @import(\"std\");\npub inline fn symbol(comptime func: *const anyopaque, comptime name: []const u8) void {\n";
    const after = "    @export(func, .{ .name = name });\n}\n";
    const text = try host_runtime.forHosts(testing.allocator, before ++ after);
    defer testing.allocator.free(text);
    try testing.expect(std.mem.startsWith(u8, text, before ++ "    if (comptime inTheCLibrary(name)) return;\n" ++ after));
    try testing.expect(std.mem.indexOf(u8, text, " \"memcmp\",") != null);
    try testing.expectError(error.NoExportFunction, host_runtime.forHosts(testing.allocator, after));
    try testing.expectError(error.TwoExportFunctions, host_runtime.forHosts(testing.allocator, before ++ after ++ before ++ after));
}

test "the release library's part of compiler_rt has divisions of 128 bits, and no function of the C library's" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const file = try std.Io.Dir.cwd().readFileAllocOptions(testing.io, fixtures.host_runtime, arena, .limited(16 << 20), .@"8", null);
    try testing.expectEqualStrings("__udivti3 __umodti3 ", try symbols.definedIn(arena, file, &.{ "__udivti3", "__umodti3" }));
    try testing.expectEqualStrings("", try symbols.definedIn(arena, file, &host_runtime.c_library));
}
