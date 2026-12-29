//! Every case of the C files beside this one is run by a test: one that no Zig file names is built, and never fails.

const std = @import("std");

/// Each C file, and the Zig file that declares its cases.
const files = [_][2][]const u8{
    .{ @embedFile("c_api_browser.c"), @embedFile("browser_test.zig") },
    .{ @embedFile("c_api_dialogs.c"), @embedFile("dialogs_test.zig") },
    .{ @embedFile("c_api_errors.c"), @embedFile("errors_test.zig") },
    .{ @embedFile("c_api_events.c"), @embedFile("events_test.zig") },
    .{ @embedFile("c_api_mcp.c"), @embedFile("mcp_test.zig") },
    .{ @embedFile("c_api_tabs.c"), @embedFile("tabs_test.zig") },
};

test "each case of the C files is run by a test" {
    var cases: usize = 0;
    for (files) |file| {
        const c, const zig = file;
        var lines = std.mem.splitScalar(u8, c, '\n');
        while (lines.next()) |line| for ([_][]const u8{ "CRANE_C_CASE(", "CRANE_C_CASE_UNSTARTED(" }) |macro| {
            if (!std.mem.startsWith(u8, line, macro)) continue;
            const name = std.mem.sliceTo(line[macro.len..], ')');
            cases += 1;
            var buffer: [256]u8 = undefined;
            if (std.mem.indexOf(u8, zig, try std.fmt.bufPrint(&buffer, "run(&crane_c_case_{s})", .{name})) != null) continue;
            std.debug.print("no test runs the C case {s}\n", .{name});
            return error.NotRun;
        };
    }
    try std.testing.expect(cases > files.len);
}
