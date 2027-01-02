//! The developer console of a Browser has one host, which shows it, and any number of listeners beside it (GitHub #2635): WebDriver BiDi's log.entryAdded
//! took the place of `crane`'s own, whose pages' console was then shown nowhere, and nobody had it again once the client had gone.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const developer_console = browser_mod.Browser.developer_console;

const Heard = struct {
    lines: std.ArrayList(u8) = .empty,

    fn report(context: *anyopaque, message: *const developer_console.Message) void {
        const self: *Heard = @ptrCast(@alignCast(context));
        self.lines.print(testing.allocator, "{s} ", .{message.text}) catch {};
    }

    fn host(self: *Heard) developer_console.Host {
        return .{ .context = self, .report = report };
    }
};

test "who listens to a Browser's console hears it beside the one who shows it, and both until they go" {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    var all: [3]Heard = @splat(.{});
    defer for (&all) |*one| one.lines.deinit(testing.allocator);
    const shows, const first, const second = .{ &all[0], &all[1], &all[2] };
    try browser.attachDeveloperConsole(shows.host());
    defer browser.detachDeveloperConsole();
    try page.runScript("console.log('a')");
    try developer_console.listen(browser.scope, first.host());
    try developer_console.listen(browser.scope, second.host());
    try page.runScript("console.log('b')");
    developer_console.stopListening(browser.scope, first);
    try page.runScript("console.log('c')");
    developer_console.stopListening(browser.scope, second);
    try page.runScript("console.log('d')");
    for (all, [_][]const u8{ "a b c d ", "b ", "b c " }) |one, expected| try testing.expectEqualStrings(expected, one.lines.items);
}
