//! crane's --host-resolver-rules (GitHub #1564), as Chrome has it: tests/devtools/cmds1_host_rules_test.zig says what it does.

const std = @import("std");
const testing = std.testing;
const crane = @import("crane");

test "--host-resolver-rules reaches the Browser's configuration, and what is no rule is left out and said" {
    var bad: []const u8 = "";
    const rules = "MAP *.test 127.0.0.1:8080, EXCLUDE left.test, MAP gone.example ~NOTFOUND";
    for ([_][]const []const u8{ &.{"--host-resolver-rules=" ++ rules}, &.{ "--host-resolver-rules", rules } }) |args| {
        try testing.expectEqualStrings(rules, crane.browser_cli.browserConfig(try crane.parseOptions(@ptrCast(args), &bad), null).host_resolver_rules);
    }
    // What is no rule is said and left out, and crane starts: Playwright 1.66.1 passes quotation marks in the value with every SOCKS proxy.
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try crane.browser_cli.writeUnreadHostRules(&out.writer, "crane", &try crane.parseOptions(&.{"--host-resolver-rules=" ++ rules}, &bad));
    try testing.expectEqualStrings("", out.written());
    try crane.browser_cli.writeUnreadHostRules(&out.writer, "crane", &try crane.parseOptions(&.{"--host-resolver-rules=\"MAP * ~NOTFOUND , EXCLUDE localhost\""}, &bad));
    try testing.expectEqualStrings("crane: --host-resolver-rules: no rule, and left out: \"MAP * ~NOTFOUND\n", out.written());
    try testing.expect(std.mem.indexOf(u8, crane.usage, "--host-resolver-rules") != null);
}
