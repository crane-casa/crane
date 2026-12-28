//! `host_runtime`: Zig's compiler_rt for the release crane and for libcrane.a, without the functions that the system's C library has (GitHub #1220).
//!
//! A program needs of it divisions of 128 bits, conversions of numbers of 16 and 128 bits, the stack's probes. Zig makes all of compiler_rt one object,
//! and in it are `memcpy`, `memset`, `memcmp`, `strlen` and the functions of the math library too, compiled for the target's oldest processor: 16 bytes a step on
//! x86-64, and `memcmp` one. A linker that takes the object for one function has them all, and a definition in a program goes before one in a shared library:
//! all of Crane had these, the engine and every library in it, and a C program that links libcrane.a had them for itself as well. The system's choose for the
//! processor that they run on.
//!
//! So this writes the root file of compiler_rt anew: every function that it exports goes through one function there, `symbol`, which leaves out
//! those of `c_library`. build.zig compiles it beside the toolchain's other files of compiler_rt, with the settings that Zig has for its own (`hostRuntime`).
//!
//!   host_runtime <the toolchain's compiler_rt.zig> <the root file to write> <linux|macos>
//!
//! std only.

const std = @import("std");

/// What each C library that Crane is made for has (glibc from 2.31 on, musl, macOS's libSystem): ISO C's, and `bcmp`. What none is sure to have stays
/// (`floorf128`, which musl has not); tests/release/host_runtime_test.zig has the list of it.
pub const c_library = [_][]const u8{
    "memcpy", "memmove", "memset", "memcmp", "bcmp",   "strlen",
    "ceil",   "ceilf",   "ceill",  "cos",    "cosf",   "cosl",
    "exp",    "expf",    "expl",   "exp2",   "exp2f",  "exp2l",
    "fabs",   "fabsf",   "fabsl",  "floor",  "floorf", "floorl",
    "fma",    "fmaf",    "fmal",   "fmax",   "fmaxf",  "fmaxl",
    "fmin",   "fminf",   "fminl",  "fmod",   "fmodf",  "fmodl",
    "log",    "logf",    "logl",   "log10",  "log10f", "log10l",
    "log2",   "log2f",   "log2l",  "round",  "roundf", "roundl",
    "sin",    "sinf",    "sinl",   "sqrt",   "sqrtf",  "sqrtl",
    "tan",    "tanf",    "tanl",   "trunc",  "truncf", "truncl",
};

/// What glibc and musl have beside it, and libSystem has not. A compiler makes one call of a sine and a cosine of the same number: with one of the two in
/// this object and the other in the C library, that number would have two sines in one program.
pub const c_library_of_linux = [_][]const u8{ "sincos", "sincosf", "sincosl" };

/// The line of compiler_rt.zig that begins the function every export goes through.
const export_function = "pub inline fn symbol(comptime func: *const anyopaque, comptime name: []const u8) void {\n";

/// The root file for hosts of `os`, of the toolchain's `text`. OWNED. An error where a toolchain has another way to export, which then has to be looked at.
pub fn forHosts(allocator: std.mem.Allocator, text: []const u8, os: std.Target.Os.Tag) ![]u8 {
    const at = std.mem.indexOf(u8, text, export_function) orelse return error.NoExportFunction;
    const inside = at + export_function.len;
    if (std.mem.indexOf(u8, text[inside..], export_function) != null) return error.TwoExportFunctions;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.print(allocator, "{s}    if (comptime inTheCLibrary(name)) return;\n{s}\nfn inTheCLibrary(comptime name: []const u8) bool {{\n    @setEvalBranchQuota(20_000);\n    for ([_][]const u8{{", .{ text[0..inside], text[inside..] });
    const of_the_system: []const []const u8 = if (os == .linux) &c_library_of_linux else &.{};
    for ([_][]const []const u8{ &c_library, of_the_system }) |names| {
        for (names) |name| try out.print(allocator, " \"{s}\",", .{name});
    }
    try out.appendSlice(allocator, " }) |its| if (std.mem.eql(u8, name, its)) return true;\n    return false;\n}\n");
    return out.toOwnedSlice(allocator);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 4) return error.Usage;
    const os = std.meta.stringToEnum(std.Target.Os.Tag, args[3]) orelse return error.Usage;
    const cwd = std.Io.Dir.cwd();
    const text = try cwd.readFileAlloc(init.io, args[1], arena, .limited(1 << 20));
    try cwd.writeFile(init.io, .{ .sub_path = args[2], .data = try forHosts(arena, text, os) });
}
