//! tools/release/host_runtime.zig: what the release library has of Zig's compiler_rt, and what it leaves to the C library of the program that it is
//! linked into (GitHub #1220).

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const host_runtime = @import("release_host_runtime");
const symbols = @import("object_symbols.zig");
const fixtures = @import("release_fixtures");

test "an export that the C library has is left out, in one place, and a toolchain that exports another way is an error" {
    const before = "const std = @import(\"std\");\npub inline fn symbol(comptime func: *const anyopaque, comptime name: []const u8) void {\n";
    const after = "    @export(func, .{ .name = name });\n}\n";
    const text = try host_runtime.forHosts(testing.allocator, before ++ after, .macos);
    defer testing.allocator.free(text);
    try testing.expect(std.mem.startsWith(u8, text, before ++ "    if (comptime inTheCLibrary(name)) return;\n" ++ after));
    try testing.expect(std.mem.indexOf(u8, text, " \"memcmp\",") != null);
    // glibc and musl have sincos, macOS's libSystem has not.
    try testing.expect(std.mem.indexOf(u8, text, " \"sincos\",") == null);
    const on_linux = try host_runtime.forHosts(testing.allocator, before ++ after, .linux);
    defer testing.allocator.free(on_linux);
    try testing.expect(std.mem.indexOf(u8, on_linux, " \"sincos\",") != null);
    try testing.expectError(error.NoExportFunction, host_runtime.forHosts(testing.allocator, after, .macos));
    try testing.expectError(error.TwoExportFunctions, host_runtime.forHosts(testing.allocator, before ++ after ++ before ++ after, .macos));
}

test "the release library's part of compiler_rt has divisions of 128 bits, and of the names that a C library may have those alone that this system's has not" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    const file = try std.Io.Dir.cwd().readFileAllocOptions(testing.io, fixtures.host_runtime, arena, .limited(16 << 20), .@"8", null);
    try testing.expectEqualStrings("__udivti3 __umodti3 ", try symbols.definedIn(arena, file, &.{ "__udivti3", "__umodti3" }));
    // All of them. A toolchain that brings another one fails here: does the C library of each system have it? Then it goes into tools/release/host_runtime.zig,
    // and else into this list.
    const wide = "ceilf128 cosf128 exp2f128 expf128 fabsf128 floorf128 fmaf128 fmaxf128 fminf128 fmodf128 log10f128 log2f128 logf128 roundf128 ";
    const left = if (builtin.os.tag == .macos) wide ++ "sincos sincosf sincosf128 sincosl sinf128 sqrtf128 tanf128 truncf128 " else wide ++ "sincosf128 sinf128 sqrtf128 tanf128 truncf128 ";
    try testing.expectEqualStrings(left, try symbols.plainOf(arena, file));
}
