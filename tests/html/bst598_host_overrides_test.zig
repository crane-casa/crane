//! The tab's host overrides that media queries read - the emulated media,
//! the emulated screen, the emulated touch screen and the emulated forced
//! colors theme - move their layout revision on every write, the clear when
//! the emulating session goes included (GitHub #696): an input of the layout
//! revision of the tab's documents, so the next geometry read lays out again
//! (bst598_layout_inputs_test.zig reads that through a page).
const std = @import("std");
const testing = std.testing;
const html = @import("html");

const HostOverrides = html.window.host_overrides.HostOverrides;

test "bst598: every writer of the emulated media, screen, touch screen and forced colors theme moves the layout revision" {
    var overrides: HostOverrides = .{};
    defer overrides.deinit(testing.allocator);
    var seen = overrides.layout_revision;
    overrides.setMedia(1, .{ .color_scheme = .dark });
    try testing.expect(overrides.layout_revision != seen);
    seen = overrides.layout_revision;
    overrides.setScreen(1, .{ .width = 390, .height = 844, .device_pixel_ratio = 3, .orientation = .{ .type = .portrait_primary, .angle = 0 } });
    try testing.expect(overrides.layout_revision != seen);
    seen = overrides.layout_revision;
    overrides.setEmulatedForcedColorsTheme(1, .dark);
    try testing.expect(overrides.layout_revision != seen);
    seen = overrides.layout_revision;
    overrides.setMaxTouchPoints(1, 5); // `pointer` and `hover` (GitHub #1310).
    try testing.expect(overrides.layout_revision != seen);
    // The session that set them goes: each clear moves it too.
    seen = overrides.layout_revision;
    overrides.clearOwnedBy(testing.allocator, 1);
    try testing.expect(overrides.layout_revision != seen);
    try testing.expect(overrides.media == null and overrides.screen == null and overrides.max_touch_points == null);
    // A write of something no media query reads does not.
    seen = overrides.layout_revision;
    try testing.expect(overrides.setNetworkStateOffline(2, true));
    try testing.expectEqual(seen, overrides.layout_revision);
}

test "bst598: each clear on a session's end moves the layout revision on its own" {
    inline for (.{ "media", "screen", "theme", "touch" }) |which| {
        var overrides: HostOverrides = .{};
        defer overrides.deinit(testing.allocator);
        if (comptime std.mem.eql(u8, which, "media")) overrides.setMedia(3, .{ .color_scheme = .dark });
        if (comptime std.mem.eql(u8, which, "screen")) overrides.setScreen(3, .{ .width = 390, .height = 844, .device_pixel_ratio = 3, .orientation = .{ .type = .portrait_primary, .angle = 0 } });
        if (comptime std.mem.eql(u8, which, "theme")) overrides.setEmulatedForcedColorsTheme(3, .dark);
        if (comptime std.mem.eql(u8, which, "touch")) overrides.setMaxTouchPoints(3, 5);
        const seen = overrides.layout_revision;
        overrides.clearOwnedBy(testing.allocator, 3);
        try testing.expect(overrides.layout_revision != seen);
    }
}
