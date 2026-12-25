//! A text outside ASCII on its way to script (GitHub #1082). Crane keeps a text as UTF-8 and V8 a String as Latin-1 or UTF-16, and
//! V8's own decoder asks a table about each byte, and goes over the text twice: a page in Russian or in Japanese paid 54 instructions
//! a byte for each read of its text. The wrapper makes the String by simdutf now, which V8's archive has
//! (v8_wrapper.cpp stringOfUtf8), and what it makes is the same.

const std = @import("std");
const testing = std.testing;
const instruction_count = @import("instruction_count");
const test_process = @import("test_process.zig");
const ffi = @import("v8").ffi;

var test_agent: test_process.TestAgent = .{ .reset = reset };

fn reset() void {}

fn makeString(isolate: *ffi.Isolate, text: []const u8) void {
    ffi.v8_String_Dispose(ffi.v8_String_NewFromUtf8(isolate, text.ptr, @intCast(text.len)).?);
}

test "parse2 texts: a long text outside ASCII becomes a String for a few instructions a byte" {
    defer test_agent.close();
    const isolate = try test_agent.open(.{});
    var failed = false;
    for ([_]struct { []const u8, []const u8 }{
        .{ "Russian", "\u{421}\u{44A}\u{435}\u{448}\u{44C} \u{435}\u{449}\u{451} \u{44D}\u{442}\u{438}\u{445} \u{43C}\u{44F}\u{433}\u{43A}\u{438}\u{445} \u{431}\u{443}\u{43B}\u{43E}\u{43A}. " },
        .{ "Japanese", "\u{8272}\u{306F}\u{5302}\u{3078}\u{3069}\u{6563}\u{308A}\u{306C}\u{308B}\u{3092}\u{3001}\u{6211}\u{304C}\u{4E16}\u{8AB0}\u{305E}\u{5E38}\u{306A}\u{3089}\u{3080}\u{3002}" },
        .{ "French", "Portez ce vieux whisky au juge blond qui fume sur son \u{EE}le int\u{E9}rieure, \u{E0} c\u{F4}t\u{E9}. " },
    }) |language| {
        var text: [16 * 1024]u8 = undefined;
        var length: usize = 0;
        while (length + language[1].len <= text.len) : (length += language[1].len) @memcpy(text[length..][0..language[1].len], language[1]);
        const count = try instruction_count.perCall(10, 5, makeString, .{ isolate, text[0..length] });
        // V8's own decoder takes 54 a byte. simdutf steps by a vector, which has 16 bytes on arm64, and by less where letters of one and of
        // two bytes are in it: the French line takes 11.2 a byte there.
        if (count <= 18 * length) continue;
        failed = true;
        std.debug.print("{s}: {d} instructions for {d} bytes\n", .{ language[0], count, length });
    }
    try testing.expect(!failed);
}
