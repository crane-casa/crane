//! The page of `crane --smoke-crash=script` (GitHub #1102). The release tool
//! has each program that it packs crash below this page's script, and reads
//! whether the trace reaches `main` (tools/release/smoke.zig `traceProblem`).
//! Which of the engine's frames such a trace comes to first decides what it
//! can show.
//!
//! Zig's walker finds a frame's caller by the program's unwind table until it
//! comes to a function without an entry; from there it follows the frame
//! pointers, and never goes back to the table. The engine's compiled code has
//! no entry. So below a function that compiled code calls, the entries of the
//! engine's C++ are not read at all: a page whose script called the console
//! had a whole trace from a program in which 63,203 functions of the engine
//! shared one wrong entry (2026-12-24). On this page the engine's C++ calls
//! the console, and the walk goes through C++ first.
//!
//! This reads names, which a stripped test program has not, and the suites are
//! built so. tests/v8/rel1102_who_calls_a_native_function_test.zig asks the
//! same of the engine without them.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const give_up = @import("give_up");
const crane = @import("crane");
const Browser = @import("browser").Browser;
const developer_console = Browser.developer_console;

/// Takes the stack below the first message that the console gets, as the
/// crash handler does (tools/crash_handler.zig `FrameCapture`).
const Heard = struct {
    addresses: [256]usize = undefined,
    stack: ?std.debug.StackTrace = null,

    fn report(context: *anyopaque, _: *const developer_console.Message) void {
        const self: *Heard = @ptrCast(@alignCast(context));
        if (self.stack != null) return;
        self.stack = std.debug.captureCurrentStackTrace(.{ .allow_unsafe_unwind = true }, &self.addresses);
    }

    fn met(context: *anyopaque) bool {
        const self: *Heard = @ptrCast(@alignCast(context));
        return self.stack != null;
    }
};

/// The function of the program at `address` (as the program's file counts
/// them), by its symbol table. A trace with files and lines reads the debug
/// information of the whole program first: thirteen seconds for a test.
fn functionAt(program: *const std.debug.ElfFile, address: u64) ?[]const u8 {
    const symbols: []align(1) const std.elf.Elf64_Sym = @ptrCast((program.symtab orelse return null).bytes);
    for (symbols) |symbol| {
        if (address >= symbol.st_value and address - symbol.st_value < symbol.st_size) return std.mem.sliceTo(program.strtab.?[symbol.st_name..], 0);
    }
    return null;
}

test "the crash smoke's page: the engine's C++ calls the console, so a trace from there comes to C++ before it comes to compiled code (GitHub #1102)" {
    // Which of the engine's functions calls is the same on every system.
    if (builtin.object_format != .elf) return error.SkipZigTest;
    if (builtin.strip_debug_info) {
        std.debug.print("SKIPPED: this program has no symbol table (-Dstrip-tests), and so a trace has no names\n", .{});
        return error.SkipZigTest;
    }
    var bad: []const u8 = "";
    const options = try crane.parseOptions(&.{"--smoke-crash=script"}, &bad);
    const browser = try Browser.init(testing.allocator, crane.browser_cli.browserConfigWith(options, null, null));
    defer browser.deinit();
    var heard: Heard = .{};
    try browser.attachDeveloperConsole(.{ .context = &heard, .report = Heard.report });
    defer browser.detachDeveloperConsole();
    try browser.navigateTraversable(browser.hostTraversableId() orelse return error.NoWindow, crane.smoke_crash_page);
    try testing.expectEqual(.met, try browser.spinEventLoopUntil(.{ .context = &heard, .met = Heard.met }, give_up.default_ms));

    const path = try std.process.executablePathAlloc(testing.io, testing.allocator);
    defer testing.allocator.free(path);
    var file = try std.Io.Dir.cwd().openFile(testing.io, path, .{});
    defer file.close(testing.io);
    var program = try std.debug.ElfFile.load(testing.allocator, testing.io, file, null, &.none);
    defer program.deinit(testing.allocator);
    const slide = try (try std.debug.getSelfDebugInfo()).getModuleSlide(testing.io, @intFromPtr(&functionAt));
    // The engine's functions, by their names: `v8::internal::...` in C++,
    // `Builtins_...` what it compiled.
    const first = for (heard.stack.?.return_addresses) |return_address| {
        const name = functionAt(&program, return_address -% 1 -% slide) orelse continue;
        if (std.mem.indexOf(u8, name, "v88internal") != null or std.mem.indexOf(u8, name, "Builtins_") != null) break name;
    } else return error.NoFunctionOfTheEngine;
    errdefer std.debug.print("the first of the engine's functions in the trace: {s}\n", .{first});
    try testing.expect(std.mem.indexOf(u8, first, "v88internal") != null);
}
