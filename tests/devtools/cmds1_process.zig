//! What a test's process holds of the system: its threads and its open files. Both belong to all that runs in it, the site that answers among them, so a
//! test compares two moments and waits until the later one has no more.

const std = @import("std");
const builtin = @import("builtin");
const events = @import("page_events.zig");

extern "c" fn pthread_from_mach_thread_np(port: std.c.mach_port_t) ?*anyopaque;
extern "c" fn pthread_getname_np(thread: ?*anyopaque, name: [*]u8, size: usize) c_int;

/// The engine's own, for all of the process: it starts them one by one as it comes to need them, up to a number of its own.
const engine_threads = "V8 ";

/// How many threads this process has, but the engine's for all of it. Each one's name goes to `out`, a line for each.
fn count(out: ?*std.Io.Writer) !usize {
    var found: usize = 0;
    var name: [64]u8 = undefined;
    if (comptime builtin.os.tag.isDarwin()) {
        var ports: std.c.mach_port_array_t = undefined;
        var length: std.c.mach_msg_type_number_t = 0;
        if (std.c.task_threads(std.c.mach_task_self(), &ports, &length) != 0) return error.NotCounted;
        for (ports[0..length]) |port| {
            @memset(&name, 0);
            if (pthread_from_mach_thread_np(port)) |thread| _ = pthread_getname_np(thread, &name, name.len);
            _ = std.c.mach_port_deallocate(std.c.mach_task_self(), port);
            try note(&found, out, std.mem.sliceTo(&name, 0));
        }
        _ = std.c.vm_deallocate(std.c.mach_task_self(), @intFromPtr(ports), length * @sizeOf(std.c.mach_port_t));
        return found;
    }
    var tasks = try std.Io.Dir.cwd().openDir(std.testing.io, "/proc/self/task", .{ .iterate = true });
    defer tasks.close(std.testing.io);
    var entries = tasks.iterate();
    while (try entries.next(std.testing.io)) |entry| {
        var path: [64]u8 = undefined;
        // It may have ended since.
        const text = tasks.readFile(std.testing.io, try std.fmt.bufPrint(&path, "{s}/comm", .{entry.name}), &name) catch continue;
        try note(&found, out, std.mem.trimEnd(u8, text, "\n"));
    }
    return found;
}

fn note(found: *usize, out: ?*std.Io.Writer, name: []const u8) !void {
    if (std.mem.startsWith(u8, name, engine_threads)) return;
    found.* += 1;
    if (out) |writer| try writer.print("  {s}\n", .{if (name.len == 0) "(no name)" else name});
}

/// How many threads this process has, but the engine's and those of the site that answers.
pub fn threads(fx: *const events.Fixture) !usize {
    const answering = fx.site.active.load(.acquire);
    return try count(null) -| answering;
}

/// Say what threads there are, for a test that has found too many.
pub fn sayThreads() void {
    var buffer: [16 * 1024]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    _ = count(&writer) catch {};
    std.debug.print("the threads:\n{s}", .{writer.buffered()});
}

/// How many files, pipes and connections this process has open.
pub fn files() usize {
    var open: usize = 0;
    for (0..4096) |fd| {
        if (std.c.fcntl(@intCast(fd), std.c.F.GETFD) >= 0) open += 1;
    }
    return open;
}
