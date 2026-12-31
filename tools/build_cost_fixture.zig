//! The processes that a test of tools/build_cost.zig looks at.
//!
//!   build_cost_fixture parent <n> <bytes>   starts <n> of itself that hold <bytes>
//!                                           each, says so when all of them do, and
//!                                           ends them when its input ends
//!   build_cost_fixture hold <bytes>         one of them
//!   build_cost_fixture beside <bytes> <path>  starts one of them, and the program at <path>, which
//!                                           is this one, as the parent of two; for as long
//!   build_cost_fixture after <ms>           starts one of itself that takes <ms> of CPU
//!                                           time and ends, waits for it, says so, and
//!                                           stays until its input ends
//!   build_cost_fixture burn <ms>            that one
//!   build_cost_fixture exit <status>

const std = @import("std");
const Io = std.Io;

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var arena_state: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var args = try init.minimal.args.iterateAllocator(arena);
    const own_path = args.next().?;
    const what = args.next().?;
    const number = try std.fmt.parseInt(usize, args.next().?, 10);
    if (std.mem.eql(u8, what, "exit")) std.process.exit(@intCast(number));
    if (std.mem.eql(u8, what, "burn")) {
        while (Io.Clock.cpu_process.now(io).nanoseconds < number * std.time.ns_per_ms) std.atomic.spinLoopHint();
        std.process.exit(0);
    }
    if (std.mem.eql(u8, what, "after")) {
        var child = try std.process.spawn(io, .{ .argv = &.{ own_path, "burn", try std.fmt.allocPrint(arena, "{d}", .{number}) } });
        _ = try child.wait(io);
        try Io.File.stdout().writeStreamingAll(io, "h");
        untilInputEnds(io);
        std.process.exit(0);
    }
    if (std.mem.eql(u8, what, "hold")) {
        // A page that is written with zeros can be given back to the system.
        const memory = try std.heap.page_allocator.alloc(u8, number);
        for (memory, 0..) |*byte, i| byte.* = @truncate(i *% 2654435761 >> 7);
        try Io.File.stdout().writeStreamingAll(io, "h");
        untilInputEnds(io);
        std.process.exit(if (memory[number / 2] == @as(u8, @truncate(number / 2 *% 2654435761 >> 7))) 0 else 1);
    }
    const last = args.next().?;
    const beside = std.mem.eql(u8, what, "beside");
    const children = try arena.alloc(std.process.Child, if (beside) 2 else number);
    const bytes = if (beside) try std.fmt.allocPrint(arena, "{d}", .{number}) else last;
    for (children, 0..) |*child, i| child.* = try std.process.spawn(io, .{ .argv = if (beside and i == 1) &.{ last, "parent", "2", bytes } else &.{ own_path, "hold", bytes }, .stdin = .pipe, .stdout = .pipe });
    for (children) |*child| {
        var said: [1]u8 = undefined;
        if (try child.stdout.?.readStreaming(io, &.{&said}) != 1) return error.ChildHoldsNothing;
    }
    try Io.File.stdout().writeStreamingAll(io, "h");
    untilInputEnds(io);
    for (children) |*child| {
        child.stdin.?.close(io);
        child.stdin = null;
        _ = try child.wait(io);
    }
}

fn untilInputEnds(io: Io) void {
    var said: [1]u8 = undefined;
    while (true) if ((Io.File.stdin().readStreaming(io, &.{&said}) catch return) == 0) return;
}
