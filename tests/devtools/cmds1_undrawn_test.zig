//! What a client asks of a page's picture that Crane does not do yet (GitHub #1001): Puppeteer's
//! `page.emulateVisionDeficiency()`. It says that it can do nothing here, and is answered with
//! success only where nothing is asked for.

const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

test "a vision deficiency that is not shown is refused" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &.{});
    defer fx.stop();
    const page: Tab = .first(&fx);
    const vision = "Emulation.setEmulatedVisionDeficiency";
    for ([_][]const u8{ "blurredVision", "reducedContrast", "achromatopsia", "deuteranopia", "protanopia", "tritanopia" }) |deficiency|
        try page.refused(vision, .{ .type = deficiency }, -32000, "Crane does not show the colors of a page as a vision deficiency has them");
    _ = try page.ok(vision, .{ .type = "none" });
    try page.refused(vision, .{ .type = "foo" }, -32602, "Invalid parameters");
}
