//! crane's --global-privacy-control (GitHub #2183): the person who runs it asks every page that their data be not sold or shared, which
//! Chrome, Firefox and Safari have a setting for. Every Browser that the command line makes has it, a client's browser contexts too: the server
//! makes them from the same configuration.

const std = @import("std");
const testing = std.testing;
const crane = @import("crane");

test "--global-privacy-control: every mode takes it, and nobody is asked for it without" {
    var bad: []const u8 = "";
    for ([_][]const []const u8{
        &.{"--global-privacy-control"},
        &.{ "--headless=new", "--remote-debugging-port=0", "--global-privacy-control", "about:blank" },
        &.{ "--mcp", "--isolated", "--global-privacy-control" },
        &.{ "--dump-dom", "--global-privacy-control", "https://example.com/" },
    }) |args| {
        const options = crane.parseOptions(args, &bad) catch |err| {
            std.debug.print("{any}: {t} at {s}\n", .{ args, err, bad });
            return err;
        };
        try testing.expect(crane.browser_cli.browserConfig(options, null).global_privacy_control);
    }
    try testing.expect(!crane.browser_cli.browserConfig(try crane.parseOptions(&.{}, &bad), null).global_privacy_control);
    try testing.expect(std.mem.indexOf(u8, crane.usage, "--global-privacy-control") != null);
}
