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

test "the crash smoke's page: the engine's C++ calls the console, so a trace from there comes to C++ before it comes to compiled code (GitHub #1102)" {
    if (builtin.strip_debug_info) {
        std.debug.print("SKIPPED: this program has no debug information (-Dstrip-tests), and so a trace has no names\n", .{});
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

    var text: std.Io.Writer.Allocating = .init(testing.allocator);
    defer text.deinit();
    try std.debug.writeStackTrace(&heard.stack.?, .{ .writer = &text.writer, .mode = .no_color });
    errdefer std.debug.print("the trace:\n{s}\n", .{text.written()});
    // The engine's functions, by their names in the program's symbol table:
    // `v8::internal::...` in C++, `Builtins_...` what it compiled.
    const compiled = std.mem.indexOf(u8, text.written(), "Builtins_") orelse return error.NoCompiledCodeInTheTrace;
    const native = std.mem.indexOf(u8, text.written(), "v88internal") orelse return error.NoCppInTheTrace;
    try testing.expect(native < compiled);
}
