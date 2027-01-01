//! Page.captureScreenshot and MCP's take_screenshot (GitHub #717): how large a picture is, what is in it, and in which format. The sizes are Chrome 160's
//! (wpt-results/lanes/cmds1/evidence/hunt/capture.py), but where a clip lies outside of the window: Chrome draws nothing there, Crane what there is. Firefox and Safari
//! have no DevTools protocol of their own; what a picture shows is the judge's to say (tools/picture_judge).

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;
const Harness = @import("mcp1_harness.zig").Harness;

/// 2000 by 3000: green, with a red corner at the top, a yellow one at the bottom, and a blue box at 500, 1000.
const markup = "<!doctype html><title>page</title><style>html{background:#0f0}body{margin:0;width:2000px;height:3000px}div{position:absolute;width:10px;height:10px}</style>" ++
    "<div style='left:0;top:0;background:#f00'></div><div style='left:1990px;top:2990px;background:#ff0'></div><div id=box style='left:500px;top:1000px;width:200px;height:100px;background:#00f'></div>";
const pages = [_]events.Page{.{ "/page", markup, "" }};

const red = [3]u8{ 255, 0, 0 };
const green = [3]u8{ 0, 255, 0 };
const blue = [3]u8{ 0, 0, 255 };
const yellow = [3]u8{ 255, 255, 0 };

const Picture = struct {
    image: platform.DecodedImage,

    /// The file `data`, in base64, in the format that its first bytes say.
    fn of(data: []const u8) !Picture {
        const decoder = std.base64.standard.Decoder;
        const file = try testing.allocator.alloc(u8, try decoder.calcSizeForSlice(data));
        defer testing.allocator.free(file);
        try decoder.decode(file, data);
        const kind = if (std.mem.startsWith(u8, file, "\x89PNG")) "image/png" else if (std.mem.startsWith(u8, file, "\xff\xd8")) "image/jpeg" else "image/webp";
        return .{ .image = try platform.decodeImage(testing.allocator, .from(kind), .from(file), .{ .max_dimension = 1 << 15, .max_pixels = 1 << 26 }) };
    }

    fn deinit(self: *const Picture) void {
        testing.allocator.free(self.image.pixels.slice());
    }

    fn expect(self: *const Picture, width: u32, height: u32, comptime places: anytype) !void {
        try testing.expectEqual([2]u32{ width, height }, [2]u32{ self.image.width, self.image.height });
        inline for (places) |place| {
            const x: usize, const y: usize, const color: [3]u8 = place;
            const pixel = self.image.pixels.slice()[4 * (y * width + x) ..][0..4];
            errdefer std.debug.print("at {d}, {d}\n", .{ x, y });
            // (Lossy ones are near it.)
            for (pixel[0..3], color) |is, want| try testing.expect(@abs(@as(i32, is) - want) <= 12);
            try testing.expectEqual(255, pixel[3]);
        }
    }
};

fn shot(page: Tab, params: anytype) !Picture {
    const answer = try page.ok("Page.captureScreenshot", params);
    return .of(cdp.stringAt(answer, "data").?);
}

const Clip = struct { x: f64, y: f64, width: f64, height: f64, scale: f64 = 1 };

fn start(fx: *events.Fixture) !Tab {
    if (comptime platform.capabilities.layout == .unsupported or platform.capabilities.image_encoding == .unsupported) return error.SkipZigTest;
    try fx.start(.{}, &pages);
    errdefer fx.stop();
    const page: Tab = .first(fx);
    _ = try page.ok("Emulation.setDeviceMetricsOverride", .{ .width = 300, .height = 200, .deviceScaleFactor = 1, .mobile = false });
    try page.go("/page");
    return page;
}

test "a screenshot is what the window shows, in the three formats" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    {
        const picture = try shot(page, .{});
        defer picture.deinit();
        try picture.expect(300, 200, .{ .{ 0, 0, red }, .{ 9, 9, red }, .{ 10, 10, green }, .{ 299, 199, green } });
    }
    for ([_][]const u8{ "png", "jpeg", "webp" }) |format| for ([_]?i64{ null, 90, 500 }) |quality| {
        const picture = try shot(page, .{ .format = format, .quality = quality });
        defer picture.deinit();
        try picture.expect(300, 200, .{ .{ 3, 3, red }, .{ 100, 100, green } });
    };
    // As it is scrolled.
    try page.run("scrollTo(480, 950)");
    const picture = try shot(page, .{});
    defer picture.deinit();
    try picture.expect(300, 200, .{ .{ 0, 0, green }, .{ 19, 49, green }, .{ 20, 50, blue }, .{ 219, 149, blue }, .{ 220, 150, green } });
}

test "a screenshot is of the frame that the page has coming, and one of a page that asks for the next in each is of the next" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    try page.run("requestAnimationFrame(() => { document.documentElement.style.background = '#00f' })");
    {
        const picture = try shot(page, .{});
        defer picture.deinit();
        try picture.expect(300, 200, .{ .{ 3, 3, red }, .{ 100, 100, blue } });
    }
    try page.run("(function again() { requestAnimationFrame(again); document.documentElement.style.background = '#0f0' })()");
    const picture = try shot(page, .{});
    defer picture.deinit();
    try picture.expect(300, 200, .{ .{ 3, 3, red }, .{ 100, 100, green } });
}

test "a clip is a part of the page wherever the window stands, larger or smaller, and without one the whole page" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    for ([_][]const u8{ "scrollTo(0, 0)", "scrollTo(700, 1500)" }) |place| {
        errdefer std.debug.print("{s}\n", .{place});
        try page.run(place);
        for ([_]?bool{ null, true }) |beyond| {
            const box = try shot(page, .{ .clip = Clip{ .x = 490, .y = 990, .width = 220, .height = 120 }, .captureBeyondViewport = beyond });
            defer box.deinit();
            try box.expect(220, 120, .{ .{ 9, 9, green }, .{ 10, 10, blue }, .{ 209, 109, blue }, .{ 210, 110, green } });
            const large = try shot(page, .{ .clip = Clip{ .x = 0, .y = 0, .width = 100, .height = 50, .scale = 2 }, .captureBeyondViewport = beyond });
            defer large.deinit();
            try large.expect(200, 100, .{ .{ 19, 19, red }, .{ 20, 20, green } });
            const small = try shot(page, .{ .clip = Clip{ .x = 0, .y = 0, .width = 99.5, .height = 50.2, .scale = 0.5 }, .captureBeyondViewport = beyond });
            defer small.deinit();
            try small.expect(50, 25, .{ .{ 4, 4, red }, .{ 6, 6, green } });
        }
        const whole = try shot(page, .{ .captureBeyondViewport = true });
        defer whole.deinit();
        try whole.expect(2000, 3000, .{ .{ 0, 0, red }, .{ 1999, 2999, yellow }, .{ 1989, 2989, green }, .{ 600, 1050, blue } });
    }
    // The page stands where it stood.
    try page.expect("700,1500,300,200", "[scrollX, scrollY, innerWidth, innerHeight].join()");
}

test "a screenshot has the pixels of the device" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    _ = try page.ok("Emulation.setDeviceMetricsOverride", .{ .width = 300, .height = 200, .deviceScaleFactor = 2, .mobile = false });
    const picture = try shot(page, .{});
    defer picture.deinit();
    try picture.expect(600, 400, .{ .{ 19, 19, red }, .{ 20, 20, green } });
    const clip = try shot(page, .{ .clip = Clip{ .x = 0, .y = 0, .width = 33, .height = 33, .scale = 0.75 } });
    defer clip.deinit();
    try clip.expect(50, 50, .{ .{ 14, 14, red }, .{ 16, 16, green } });
}

test "a line of one pixel is as much of one in a picture that is smaller than the page, wherever it falls" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    // Twenty lines, each a little further from the last than a whole number of what the picture has: some were missing, and the others black (GitHub #2428).
    try page.run("document.write('<!doctype html><title>lines</title><style>body{margin:0;width:980px;height:400px}div{position:absolute;left:0;width:900px;height:1px;background:#000}</style>' + Array.from({ length: 20 }, (_, i) => `<div style=\"top:${10 + 19 * i}px\"></div>`).join('')); document.close()");
    // As a clip says, and as a phone shows a page that says nothing of its width: 320 of its pixels for 980.
    const half = try shot(page, .{ .clip = Clip{ .x = 0, .y = 0, .width = 900, .height = 400, .scale = 0.5 } });
    defer half.deinit();
    try expectLines(&half, 0.5);
    _ = try page.ok("Emulation.setDeviceMetricsOverride", .{ .width = 320, .height = 480, .deviceScaleFactor = 1, .mobile = true });
    try page.expect("980", "innerWidth");
    const phone = try shot(page, .{});
    defer phone.deinit();
    try expectLines(&phone, 320.0 / 980.0);
}

/// Down the middle of `picture`, whose pixels are `scale` to one of the page's: each line has made it darker by so much of one pixel, over two at the most.
fn expectLines(picture: *const Picture, scale: f64) !void {
    const width: usize = picture.image.width;
    for (0..20) |i| {
        const at: usize = @intFromFloat(@floor((10 + 19 * @as(f64, @floatFromInt(i))) * scale));
        var ink: f64 = 0;
        for (at - 1..at + 3) |y| {
            const dark = 1 - @as(f64, @floatFromInt(picture.image.pixels.slice()[4 * (y * width + 100)])) / 255;
            try testing.expect(dark <= scale + 0.02);
            ink += dark;
        }
        errdefer std.debug.print("line {d}, scale {d}: {d}\n", .{ i, scale, ink });
        try testing.expectApproxEqAbs(scale, ink, 0.03);
    }
}

test "a screenshot of nothing is refused" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    try page.refused("Page.captureScreenshot", .{ .clip = Clip{ .x = 0, .y = 0, .width = 0, .height = 5 } }, -32000, "Cannot take screenshot with 0 width.");
    try page.refused("Page.captureScreenshot", .{ .clip = Clip{ .x = 0, .y = 0, .width = 5, .height = 0 } }, -32000, "Cannot take screenshot with 0 height.");
    try page.refused("Page.captureScreenshot", .{ .clip = Clip{ .x = 0, .y = 0, .width = 5, .height = 5, .scale = 0 } }, -32000, "Cannot take screenshot with a scale of 0.");
    // Of a side in a format that has a limit, and of the whole.
    const long: Clip = .{ .x = 0, .y = 0, .width = 2, .height = 20_000 };
    const picture = try shot(page, .{ .clip = long });
    defer picture.deinit();
    try picture.expect(2, 20_000, .{ .{ 0, 9, red }, .{ 0, 19_999, green } });
    try page.refused("Page.captureScreenshot", .{ .clip = long, .format = "webp" }, -32000, "The screenshot is too large for its format.");
    for ([_]Clip{ .{ .x = 0, .y = 0, .width = 20_000, .height = 20_000 }, .{ .x = 0, .y = 0, .width = 1e300, .height = 1 }, .{ .x = 0, .y = 0, .width = 9, .height = 9, .scale = 1e300 }, .{ .x = 0, .y = 0, .width = 1e200, .height = 1e200, .scale = 1e-200 } }) |clip|
        try page.refused("Page.captureScreenshot", .{ .clip = clip }, -32000, "The screenshot is too large for its format.");
    // Far from the page there is what is under it.
    const far = try shot(page, .{ .clip = Clip{ .x = -1e300, .y = 1e300, .width = 5, .height = 5 } });
    defer far.deinit();
    try far.expect(5, 5, .{.{ 2, 2, green }});
}

test "a screenshot without the background shows what is under the page" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    try page.run("document.documentElement.style.background = 'none'");
    const color = "Emulation.setDefaultBackgroundColorOverride";
    _ = try page.ok(color, .{ .color = .{ .r = 0, .g = 0, .b = 0, .a = 0 } });
    {
        const picture = try shot(page, .{});
        defer picture.deinit();
        const pixels = picture.image.pixels.slice();
        try testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, pixels[0..4]);
        try testing.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, pixels[4 * 20 ..][0..4]);
    }
    _ = try page.ok(color, .{ .color = .{ .r = 0, .g = 0, .b = 255 } });
    const seen = try shot(page, .{});
    defer seen.deinit();
    try seen.expect(300, 200, .{ .{ 0, 0, red }, .{ 20, 20, blue } });
    _ = try page.ok(color, .{});
    const white = try shot(page, .{});
    defer white.deinit();
    try white.expect(300, 200, .{ .{ 0, 0, red }, .{ 20, 20, [3]u8{ 255, 255, 255 } } });
}

test "cmds1: the place of an element in a frame, for a clip, is its place in the page" {
    var fx: events.Fixture = .{};
    const page = try start(&fx);
    defer fx.stop();
    try page.run("document.body.insertAdjacentHTML('beforeend', `<iframe style='position: absolute; left: 30px; top: 1020px; border: 5px solid blue; width: 100px; height: 80px' srcdoc=\"<body style='margin: 0; background: blue'><div style='position: absolute; left: 10px; top: 12px; width: 40px; height: 30px; background: red'>\"></iframe>`)");
    try page.expect("true", "new Promise((done) => { const frame = document.querySelector('iframe'); frame.onload = () => done(true); if (frame.contentDocument?.querySelector('div')) done(true); })");
    try page.run("scrollTo(0, 900)");
    const found = try page.ok("Runtime.evaluate", .{ .expression = "document.querySelector('iframe').contentDocument.querySelector('div')" });
    const model = try page.ok("DOM.getBoxModel", .{ .objectId = cdp.stringAt(found, "result.objectId").? });
    const border = cdp.at(model, "model.border").?.array.items;
    // (The box is the window's, and a clip the page's.)
    const picture = try shot(page, .{ .clip = Clip{ .x = number(border[0]), .y = number(border[1]) + 900, .width = number(border[4]) - number(border[0]), .height = number(border[5]) - number(border[1]) } });
    defer picture.deinit();
    try picture.expect(40, 30, .{ .{ 0, 0, red }, .{ 39, 0, red }, .{ 0, 29, red }, .{ 39, 29, red } });
}

fn number(value: std.json.Value) f64 {
    return if (value == .integer) @floatFromInt(value.integer) else value.float;
}

/// take_screenshot's answer: the line that it says, and its picture.
fn taken(h: *Harness, arguments: []const u8, words: []const u8) !Picture {
    const arena = h.arena.allocator();
    const answer = try h.send("tools/call", try std.fmt.allocPrint(arena, "{{\"name\":\"take_screenshot\",\"arguments\":{s}}}", .{arguments}));
    const content = answer.object.get("result").?.object.get("content").?.array.items;
    errdefer std.debug.print("{f}\n", .{std.json.fmt(content[0], .{})});
    try testing.expect(std.mem.indexOf(u8, content[0].object.get("text").?.string, words) != null);
    try testing.expectEqual(2, content.len);
    try testing.expectEqualStrings("image", content[1].object.get("type").?.string);
    return .of(content[1].object.get("data").?.string);
}

test "an agent's take_screenshot is of the window, of the whole page or of an element, smaller where the server says so, and in a file" {
    if (comptime platform.capabilities.layout == .unsupported or platform.capabilities.image_encoding == .unsupported) return error.SkipZigTest;
    var h: Harness = .{ .options = .{ .allow_unrestricted_paths = true } };
    try h.start();
    defer h.stop();
    _ = try h.tool("resize_page", "{\"pageId\":1,\"width\":300,\"height\":200}");
    const page = "{\"pageId\":1,\"function\":\"() => { document.write(`" ++ markup ++ "`); document.close(); document.body.append(Object.assign(document.createElement('button'), { textContent: 'press', style: 'position:absolute;left:600px;top:2000px;width:80px;height:30px;padding:0;border:0;background:#f00;color:#f00' })) }\"}";
    try testing.expect(!(try h.tool("evaluate_script", page)).is_error);
    {
        const picture = try taken(&h, "{\"pageId\":1}", "Took a screenshot of the current page's viewport.");
        defer picture.deinit();
        try picture.expect(300, 200, .{ .{ 9, 9, red }, .{ 10, 10, green } });
        const whole = try taken(&h, "{\"pageId\":1,\"fullPage\":true,\"format\":\"jpeg\",\"quality\":80}", "Took a screenshot of the full current page.");
        defer whole.deinit();
        try whole.expect(2000, 3000, .{ .{ 600, 1050, blue }, .{ 1994, 2994, yellow } });
    }
    const snapshot = try h.tool("take_snapshot", "{\"pageId\":1}");
    const at = std.mem.indexOf(u8, snapshot.text, " button \"press\"") orelse return error.NoButton;
    const uid = snapshot.text[std.mem.lastIndexOf(u8, snapshot.text[0..at], "uid=").? + 4 .. at];
    const arena = h.arena.allocator();
    {
        const button = try taken(&h, try std.fmt.allocPrint(arena, "{{\"pageId\":1,\"uid\":\"{s}\"}}", .{uid}), try std.fmt.allocPrint(arena, "Took a screenshot of node with uid \"{s}\".", .{uid}));
        defer button.deinit();
        try button.expect(80, 30, .{ .{ 0, 0, red }, .{ 79, 29, red } });
        const both = try h.tool("take_screenshot", try std.fmt.allocPrint(arena, "{{\"pageId\":1,\"uid\":\"{s}\",\"fullPage\":true}}", .{uid}));
        try testing.expect(std.mem.indexOf(u8, both.text, "Providing both \"uid\" and \"fullPage\" is not allowed.") != null);
    }
    // One in a frame, at its place in the page.
    try testing.expect(!(try h.tool("evaluate_script", "{\"pageId\":1,\"function\":\"() => new Promise((done) => { const frame = Object.assign(document.createElement('iframe'), { style: 'position:absolute;left:40px;top:50px;border:5px solid #00f;width:100px;height:80px', srcdoc: `<body style='margin:0;background:#00f'><button style='position:absolute;left:10px;top:12px;width:40px;height:30px;padding:0;border:0;background:#f00;color:#f00'>inner</button>`, onload: () => done(1) }); document.body.append(frame); })\"}")).is_error);
    {
        const framed = try h.tool("take_snapshot", "{\"pageId\":1}");
        const there = std.mem.indexOf(u8, framed.text, " button \"inner\"") orelse return error.NoButton;
        const inner = framed.text[std.mem.lastIndexOf(u8, framed.text[0..there], "uid=").? + 4 .. there];
        const button = try taken(&h, try std.fmt.allocPrint(arena, "{{\"pageId\":1,\"uid\":\"{s}\"}}", .{inner}), "Took a screenshot of node with uid");
        defer button.deinit();
        try button.expect(40, 30, .{ .{ 0, 0, red }, .{ 39, 29, red } });
    }
    {
        defer h.letGo();
        h.hold().screenshot_max_width = 150;
    }
    const small = try taken(&h, "{\"pageId\":1}", "viewport");
    defer small.deinit();
    try small.expect(150, 100, .{ .{ 4, 4, red }, .{ 6, 6, green } });
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const folder = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    const saved = try h.tool("take_screenshot", try std.fmt.allocPrint(arena, "{{\"pageId\":1,\"format\":\"webp\",\"filePath\":\"{s}/shot.png\"}}", .{folder}));
    errdefer std.debug.print("{s}\n", .{saved.text});
    try testing.expect(std.mem.indexOf(u8, saved.text, try std.fmt.allocPrint(arena, "Saved screenshot to {s}/shot.webp.", .{folder})) != null);
    const file = try tmp.dir.readFileAlloc(testing.io, "shot.webp", arena, .unlimited);
    try testing.expect(std.mem.startsWith(u8, file, "RIFF"));
}

test "an agent's picture right after its click has what a short transition comes to, and a long one as it stands" {
    if (comptime platform.capabilities.layout == .unsupported or platform.capabilities.image_encoding == .unsupported) return error.SkipZigTest;
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    _ = try h.tool("resize_page", "{\"pageId\":1,\"width\":300,\"height\":200}");
    const page = "{\"pageId\":1,\"function\":\"() => { document.write(`<!doctype html><style>div { position: absolute; top: 0; width: 20px; height: 20px; background: #f00 } .on div { background: #00f }</style><body><div style='left: 0; transition: background 0.3s linear'></div><div style='left: 20px; transition: background 1000s linear'></div>`); document.close(); return getComputedStyle(document.querySelector('div')).backgroundColor }\"}";
    try testing.expect(!(try h.tool("evaluate_script", page)).is_error);
    try testing.expect(!(try h.tool("evaluate_script", "{\"pageId\":1,\"function\":\"() => { document.body.className = 'on' }\"}")).is_error);
    const picture = try taken(&h, "{\"pageId\":1}", "viewport");
    defer picture.deinit();
    try picture.expect(300, 200, .{ .{ 10, 10, blue }, .{ 30, 10, red } });
}

test "an agent's picture waits for a smooth scroll, which ends soon (GitHub #1406)" {
    if (comptime platform.capabilities.layout == .unsupported or platform.capabilities.image_encoding == .unsupported) return error.SkipZigTest;
    var h: Harness = .{};
    try h.start();
    defer h.stop();
    _ = try h.tool("resize_page", "{\"pageId\":1,\"width\":300,\"height\":200}");
    const page = "{\"pageId\":1,\"function\":\"() => { document.write(`" ++ markup ++ "`); document.close(); scrollTo({ left: 490, top: 990, behavior: 'smooth' }); }\"}";
    try testing.expect(!(try h.tool("evaluate_script", page)).is_error);
    const picture = try taken(&h, "{\"pageId\":1}", "viewport");
    defer picture.deinit();
    try picture.expect(300, 200, .{ .{ 9, 9, green }, .{ 10, 10, blue }, .{ 209, 109, blue }, .{ 210, 110, green } });
}
