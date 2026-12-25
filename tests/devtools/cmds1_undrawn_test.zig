//! What a client asks of a page's picture, which Crane does not draw (GitHub #1001):
//! Playwright's and Puppeteer's `screenshot({ omitBackground: true })`, and Puppeteer's
//! `page.emulateVisionDeficiency()`. Each says that it can do nothing here, and is
//! answered with success only where nothing is asked for.

const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

test "a command that would only change the picture of a page says that there is none" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &.{});
    defer fx.stop();
    const page: Tab = .first(&fx);
    const background = "Emulation.setDefaultBackgroundColorOverride";
    try page.refused(background, .{ .color = .{ .r = 0, .g = 0, .b = 0, .a = 0 } }, -32000, "Crane does not draw pages: there is no background to give a color to");
    _ = try page.ok(background, .{});
    const vision = "Emulation.setEmulatedVisionDeficiency";
    for ([_][]const u8{ "blurredVision", "reducedContrast", "achromatopsia", "deuteranopia", "protanopia", "tritanopia" }) |deficiency|
        try page.refused(vision, .{ .type = deficiency }, -32000, "Crane does not draw pages: there are no colors to show as a vision deficiency has them");
    _ = try page.ok(vision, .{ .type = "none" });
    try page.refused(vision, .{ .type = "foo" }, -32602, "Invalid parameters");
}
