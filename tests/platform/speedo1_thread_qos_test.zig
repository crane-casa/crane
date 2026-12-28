//! A thread that the platform starts has the quality of service that it is asked for, on a system that has any (GitHub #2117): on macOS the class decides which
//! cores the thread runs on. The thread of a page asks for the highest one (BrowserHost.zig), and had the default.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const platform = @import("platform");

extern "c" fn pthread_get_qos_class_np(thread: std.c.pthread_t, class: *c_uint, relative_priority: *c_int) c_int;

const Asked = struct {
    class: c_uint = 0,
    failed: bool = true,

    fn run(context: ?*anyopaque) callconv(.c) void {
        const self: *Asked = @ptrCast(@alignCast(context.?));
        var relative: c_int = 1;
        self.failed = pthread_get_qos_class_np(std.c.pthread_self(), &self.class, &relative) != 0 or relative != 0;
    }
};

test "a thread has the quality of service that it was asked for" {
    if (comptime !builtin.os.tag.isDarwin()) {
        try testing.expectEqual(platform.Support.unsupported, platform.capabilities.thread_qos);
        return;
    }
    try testing.expectEqual(platform.Support.native, platform.capabilities.thread_qos);
    // sys/qos.h: user-interactive, user-initiated, utility, background.
    for ([_]platform.ThreadQos{ .user_interactive, .user_initiated, .utility, .background }, [_]c_uint{ 0x21, 0x19, 0x11, 0x09 }) |qos, class| {
        var asked: Asked = .{};
        const thread = try platform.spawnThread(.{ .name = .from("qos"), .qos = qos }, Asked.run, &asked);
        platform.joinThread(thread);
        try testing.expect(!asked.failed);
        try testing.expectEqual(class, asked.class);
    }
}
