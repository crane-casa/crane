//! The site of page_events.zig, where a test counts on what it does between two of the test's own steps.

const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");

/// More than a connection holds that nobody reads from.
const much = 64 * 1024 * 1024;

test "an answer that is to end in its middle does so whenever the test lets it go" {
    const body = try testing.allocator.alloc(u8, much);
    defer testing.allocator.free(body);
    @memset(body, 'x');
    const site = try events.Site.start(testing.allocator, &.{.{ "/long", body, "" }});
    defer site.stop();
    site.holdHalf("/long", true);
    const address: std.Io.net.IpAddress = .{ .ip4 = .loopback(site.listener.port()) };
    const stream = try address.connect(testing.io, .{ .mode = .stream });
    defer stream.close(testing.io);
    var output: [256]u8 = undefined;
    var writer = stream.writer(testing.io, &output);
    try writer.interface.writeAll("GET /long HTTP/1.1\r\nHost: localhost\r\n\r\n");
    try writer.interface.flush();
    const input = try testing.allocator.alloc(u8, 64 * 1024);
    defer testing.allocator.free(input);
    var reader = stream.reader(testing.io, input);
    // The head is there, and the site stands in its body: what a client is told of a download has come by now.
    while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) try reader.interface.fillMore();
    reader.interface.toss(std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n").? + 4);
    site.letGo();
    try testing.expectEqual(much / 2, try reader.interface.discardRemaining());
}
