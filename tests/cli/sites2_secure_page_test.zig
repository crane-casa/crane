//! A run that opens an https page has what the platform trusts read from its start (fetch.network.trust_ahead); one that does not never reads it.

const std = @import("std");
const crane = @import("crane");
const cli = crane.browser_cli;

test "a run that opens an https page, in a window or for a dump" {
    for ([_]struct { []const []const u8, bool }{
        .{ &.{"https://a.test/"}, true },
        .{ &.{ "HTTPS://a.test/", "--mcp-port=off" }, true },
        .{ &.{ "--dump-dom", "https://a.test/" }, true },
        .{ &.{ "--html-dump=html", "http://a.test/", "https://b.test/" }, true },
        .{ &.{}, false },
        .{ &.{"http://a.test/?next=https://b.test/"}, false },
        .{ &.{ "--dump-dom", "data:text/html,<p>1" }, false },
        // The handshake has use for them even where the certificate is not checked.
        .{ &.{ "https://a.test/", "--accept-insecure-certs" }, true },
    }) |case| {
        var bad: []const u8 = "";
        const options = try cli.parse(case[0], &bad);
        errdefer std.debug.print("{s}\n", .{if (case[0].len == 0) "(no arguments)" else case[0][0]});
        try std.testing.expectEqual(case[1], options.opensSecurePage());
    }
}
