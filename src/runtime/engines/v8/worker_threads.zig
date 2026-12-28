//! What V8's platform (v8_wrapper.cpp CranePlatform) asks of the system before it has V8 make its worker threads.

const platform = @import("platform");
const runtime = @import("runtime");

/// How many threads have to be there at once, for one. V8 makes its own a moment after these have gone, and ends the process where it gets none:
/// by then another process of the same container may have taken some, and Linux counts a thread for a moment longer than it can be joined.
const asked = 4;

/// Whether the system gives this process a thread of V8's, now.
export fn crane_WorkerThreads_canBeMade() bool {
    var all_are_there: runtime.task_sink.Signal = .{};
    var threads: [asked]platform.Thread = undefined;
    var made: usize = 0;
    while (made < asked) : (made += 1) threads[made] = platform.spawnThread(.{ .stack_size = 512 * 1024 }, wait, &all_are_there) catch break;
    all_are_there.set();
    for (threads[0..made]) |thread| platform.joinThread(thread);
    return made == asked;
}

fn wait(context: ?*anyopaque) callconv(.c) void {
    const all_are_there: *runtime.task_sink.Signal = @ptrCast(@alignCast(context.?));
    all_are_there.wait();
}
