//! A client's connection is over in both directions as soon as this side says so (platform.devtoolsShutdown), whatever the client has done with its own
//! side before. (A page's channel: page_process_test.zig.)

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const platform = @import("platform");

test "who writes to a client hears that the connection is over, though the client has shut its sending side before and reads nothing" {
    if (comptime platform.capabilities.devtools_transport == .unsupported) return error.SkipZigTest;
    const listener = try platform.devtoolsListen(0);
    defer platform.devtoolsCloseListener(listener);
    const wake = try platform.devtoolsWakeNew();
    defer platform.devtoolsWakeClose(wake);
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(listener.port) };
    const client = try address.connect(testing.io, .{ .mode = .stream });
    var is_open = true;
    defer if (is_open) client.close(testing.io);
    const stream = (try platform.devtoolsAccept(listener, wake)).?;
    defer platform.devtoolsClose(stream);
    try client.shutdown(testing.io, .send);
    // (By the end of this that has come here.)
    var nothing: [1]u8 = undefined;
    try testing.expectEqual(0, try platform.devtoolsRead(stream, &nothing));

    const Writer = struct {
        to: platform.DevtoolsStream,
        is_over: std.atomic.Value(bool) = .init(false),

        /// More than the system keeps for a client.
        fn run(self: *@This()) void {
            const much: [64 * 1024]u8 = @splat('x');
            while (true) platform.devtoolsWrite(self.to, .from(&much)) catch break;
            self.is_over.store(true, .release);
        }
    };
    var writer: Writer = .{ .to = stream };
    const thread = try std.Thread.spawn(.{}, Writer.run, .{&writer});
    platform.devtoolsShutdown(stream);
    const waiting: give_up.Deadline = .default();
    const in_time = while (!writer.is_over.load(.acquire)) {
        if (!waiting.on("the write to end")) break false;
    } else true;
    // (The client's own end ends it in any case.)
    is_open = false;
    client.close(testing.io);
    thread.join();
    try testing.expect(in_time);
}
