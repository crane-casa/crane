//! What a frame's document prefers of light and dark: the scheme that its element is shown in, and, where neither that nor the page around says one, what that page prefers itself.
const std = @import("std");
const testing = std.testing;
const html = @import("html");
const platform = @import("platform");
const Browser = @import("browser").Browser;
const loop_settle = @import("loop_settle.zig");
const helpers = @import("edges_node_holders_helpers.zig");

/// Each row: what the element around the frame says, what the frame's own does, and what the frame then prefers in a page that prefers dark.
fn prefers() !void {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .preferences = .{ .color_scheme = .dark } });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "about:blank" });
    try page.runScript(
        \\globalThis.add = (parent, around, own) => { const doc = parent.document; const div = doc.createElement('div'); div.style.colorScheme = around; const frame = doc.createElement('iframe'); frame.style.colorScheme = own; div.append(frame); doc.body.append(div); return frame; };
        \\globalThis.said = (frame) => frame.contentWindow.matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';
        \\const rows = [['', '', 'dark'], ['', 'light', 'light'], ['', 'dark', 'dark'], ['light', '', 'light'], ['dark', '', 'dark'], ['light dark', '', 'dark'], ['only light', '', 'light']];
        \\globalThis.wrong = rows.filter(([around, own, want]) => said(add(window, around, own)) !== want).map(String);
        \\// A frame in a frame, and one around it that changes.
        \\globalThis.outer = add(window, '', 'light'); globalThis.inner = add(outer.contentWindow, '', ''); if (said(inner) !== 'light') wrong.push('inner');
        \\outer.style.colorScheme = 'dark'; if (said(inner) !== 'dark') wrong.push('inner, when the outer one is dark');
        \\outer.style.colorScheme = ''; if (said(inner) !== 'dark') wrong.push('inner, when the outer one says nothing');
        \\// The page's own word.
        \\const meta = document.createElement('meta'); meta.name = 'color-scheme'; meta.content = 'light'; document.head.append(meta); if (said(inner) !== 'light') wrong.push('inner, when the page is light');
    );
    try loop_settle.settle(browser);
    const wrong = try page.evaluateScriptToString("wrong.join('; ')", testing.allocator);
    defer testing.allocator.free(wrong);
    try testing.expectEqualStrings("", wrong);
}

test "a frame prefers the colors that the page around it prefers, where nobody says another scheme (GitHub #2524)" {
    try helpers.onFreshThread(prefers);
}

/// The user's preference changes while the page is open: each frame that it reaches hears of it once.
fn changes() !void {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = "about:blank" });
    try page.runScript(
        \\globalThis.told = []; const hear = (win, name) => { const dark = win.matchMedia('(prefers-color-scheme: dark)'); (globalThis.kept ??= []).push(dark); dark.onchange = (e) => told.push(`${name} ${e.matches}`); };
        \\const add = (win, name, scheme) => { const frame = win.document.createElement('iframe'); frame.style.colorScheme = scheme; win.document.body.append(frame); hear(frame.contentWindow, name); return frame.contentWindow; };
        \\hear(window, 'page'); add(add(window, 'frame', ''), 'inner', ''); add(add(window, 'light', 'light'), 'in light', '');
    );
    try loop_settle.settle(browser);
    const bp = html.platform_state.of(browser.getRealm() orelse return error.NoRealm) orelse return error.NoPlatform;
    for ([_]struct { @FieldType(platform.UserPreferences, "color_scheme"), []const u8 }{ .{ .dark, "frame true,inner true,page true" }, .{ .light, "frame false,inner false,page false" } }) |case| {
        const preferences: platform.UserPreferences = .{ .color_scheme = case[0] };
        platform.adapter.setUserPreferences(bp, preferences);
        platform.adapter.postEvent(bp, &.{ .kind = .preferences_changed, .preferences = preferences });
        // (The platform's event is no task of the page's: the first answer says that it came.)
        const waiting: @import("give_up").Deadline = .default();
        while (waiting.on("a change of the preference")) {
            const some = try page.evaluateScriptToString("String(told.length > 0)", testing.allocator);
            defer testing.allocator.free(some);
            if (std.mem.eql(u8, some, "true")) break;
            _ = try browser.runEventLoopBlocking(10);
        }
        try loop_settle.settle(browser);
        const told = try page.evaluateScriptToString("told.splice(0).sort().join()", testing.allocator);
        defer testing.allocator.free(told);
        try testing.expectEqualStrings(case[1], told);
    }
}

test "a frame hears once that the page around it prefers other colors now (GitHub #2524)" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try helpers.onFreshThread(changes);
}
