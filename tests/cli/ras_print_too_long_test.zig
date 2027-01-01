//! `crane --print-to-pdf` of a page that is more than a print may have (GitHub #717): said in words and by the exit status, without a file, and the other pages are dumped as if nothing had been.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const dump_run = @import("dump_run.zig");
const md1_site = @import("md1_site.zig");

fn times(comptime text: []const u8, comptime n: usize) []const u8 {
    comptime var out: []const u8 = "";
    inline for (0..n) |_| out = out ++ text;
    return out;
}

const pages = [_]md1_site.Route{
    .{ .path = "/long", .body = "<!doctype html><title>x</title><div style='position:fixed;top:0'>" ++ times("abcdefghij", 20) ++ "</div><div style='height:480000px'></div>" },
    .{ .path = "/other", .body = "<!doctype html><title>x</title><p>The other page.</p>" },
};

test "a page that is too long to print has no file, an error that says so and exit status 1, with every page in one process and with a process for each" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const site = try md1_site.Site.start(testing.allocator, &pages);
    defer site.stop();
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for (dump_run.both_ways) |processes| {
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const file = try std.fmt.allocPrint(arena, "{s}/page.pdf", .{try tmp.dir.realPathFileAlloc(testing.io, ".", arena)});
        var its = try dump_run.runDumpWith(processes, &.{ try std.fmt.allocPrint(arena, "--print-to-pdf={s}", .{file}), "--dump-dom", try site.url(arena, "/long"), try site.url(arena, "/other") }, 250_000);
        defer its.deinit();
        errdefer std.debug.print("{t}: {d}\n{s}\n{s}\n", .{ processes, its.code, its.out.written(), its.err.written() });
        try testing.expectEqual(1, its.code);
        const said = try std.fmt.allocPrint(arena, "crane: --print-to-pdf={s}: The page is too long to print\n", .{file});
        try testing.expect(std.mem.indexOf(u8, its.err.written(), said) != null);
        try testing.expect(std.mem.indexOf(u8, its.out.written(), "The other page.") != null);
        try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "page.pdf", .{}));
    }
}
