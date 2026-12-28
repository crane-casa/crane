//! What the platform that V8 has of v8_wrapper.cpp (CranePlatform) asks the system for V8's worker threads.

const platform = @import("platform");

/// Whether the system gives this process a thread, now. (Whether it did a moment ago says nothing: others of a container's make some too.)
export fn crane_WorkerThreads_canBeMade() bool {
    platform.joinThread(platform.spawnThread(.{ .stack_size = 512 * 1024 }, nothing, null) catch return false);
    return true;
}

fn nothing(_: ?*anyopaque) callconv(.c) void {}
