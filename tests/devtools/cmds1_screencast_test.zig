//! A client sees a page as it changes: Page.startScreencast (GitHub #2427), which no page had. The frames, their sizes and what is said with them are those of
//! Chrome 160.0.8195.19 (wpt-results/lanes/cmds1/evidence/cast/), but where src/devtools/screencast.zig says otherwise. Firefox and Safari have no such command.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const Value = std.json.Value;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><style>body{margin:0}#d:hover{border-top:5px solid lime}</style><div id=d style='width:100px;height:100px;background:red'></div><p id=p>text</p>" ++
        "<input id=i><textarea id=t></textarea><input id=c type=checkbox><select id=l size=3><option>one<option>two</select><canvas id=x width=50 height=50></canvas><canvas id=y width=50 height=50></canvas><canvas id=z width=50 height=50></canvas>" ++
        "<div id=s style='width:50px;height:50px;overflow:scroll'><p style='height:200px'>inner</p></div><iframe id=r src=/frame></iframe><img id=m width=20 height=20>", "" },
    .{ "/frame", "<!doctype html><title>frame</title><p id=q>frame", "" },
    .{ "/long", "<!doctype html><title>long</title><body style='margin:0;height:3000px'><p id=p>top</p><p style='position:absolute;top:900px'>below", "" },
    .{ "/image", "<svg xmlns='http://www.w3.org/2000/svg' width='20' height='20'><rect width='20' height='20' fill='green'/></svg>", "Content-Type: image/svg+xml\r\n" },
};

const Asked = struct {
    format: ?[]const u8 = null,
    quality: ?i64 = null,
    maxWidth: ?i64 = null,
    maxHeight: ?i64 = null,
    everyNthFrame: ?i64 = null,
    maxFramesInFlight: ?i64 = null,
};

/// A cast, and what a client has heard of it.
const Cast = struct {
    page: Tab,
    /// Behind the last frame that a test has looked at.
    at: usize,

    fn start(page: Tab, asked: Asked) !Cast {
        const from = page.fx.rec.log.items.len;
        _ = try page.ok("Page.startScreencast", asked);
        const visible = page.fx.rec.at(try page.hears("Page.screencastVisibilityChanged", from, &.{}));
        try testing.expect(cdp.at(visible, "params.visible").?.bool);
        return .{ .page = page, .at = from };
    }

    /// The next frame, with its picture's size.
    fn next(self: *Cast) !Frame {
        const index = try self.page.hears("Page.screencastFrame", self.at, &.{});
        self.at = index + 1;
        const said = cdp.at(self.page.fx.rec.at(index), "params").?;
        return .{ .said = said, .image = try imageOf(cdp.stringAt(said, "data").?) };
    }

    /// `next`, and the client says that it has it.
    fn taken(self: *Cast) !Frame {
        const frame = try self.next();
        _ = try self.page.ok("Page.screencastFrameAck", .{ .sessionId = frame.number() });
        return frame;
    }

    /// The page has had two updates of its rendering, and there was nothing in them for the client.
    fn expectNone(self: *Cast) !void {
        try self.settle();
        try testing.expectEqual(null, self.page.fx.rec.eventIndex("Page.screencastFrame", self.page.session, self.at, &.{}));
    }

    fn settle(self: *Cast) !void {
        _ = try self.page.says("new Promise(settle => requestAnimationFrame(() => requestAnimationFrame(() => settle(1))))");
    }

    /// What frames there are of the updates until now are looked at.
    fn forget(self: *Cast) !void {
        try self.settle();
        while (self.page.fx.rec.eventIndex("Page.screencastFrame", self.page.session, self.at, &.{}) != null) _ = try self.taken();
    }

    fn stop(self: *Cast) !void {
        _ = try self.page.ok("Page.stopScreencast", .{});
    }
};

const Frame = struct {
    said: Value,
    image: Image,

    fn number(self: *const Frame) i64 {
        return cdp.at(self.said, "sessionId").?.integer;
    }

    fn expect(self: *const Frame, kind: []const u8, width: u32, height: u32) !void {
        try testing.expectEqualStrings(kind, self.image.kind);
        try testing.expectEqual([2]u32{ width, height }, [2]u32{ self.image.width, self.image.height });
    }

    fn expectSaid(self: *const Frame, comptime name: []const u8, value: f64) !void {
        const is = switch (cdp.at(self.said, "metadata." ++ name).?) {
            .integer => |n| @as(f64, @floatFromInt(n)),
            .float => |n| n,
            else => return error.NoNumber,
        };
        errdefer std.debug.print("{s}\n", .{name});
        try testing.expectApproxEqAbs(value, is, 0.001);
    }
};

const Image = struct { kind: []const u8, width: u32, height: u32, size: usize, first: [3]u8 };

fn imageOf(data: []const u8) !Image {
    const decoder = std.base64.standard.Decoder;
    const file = try testing.allocator.alloc(u8, try decoder.calcSizeForSlice(data));
    defer testing.allocator.free(file);
    try decoder.decode(file, data);
    const kind = if (std.mem.startsWith(u8, file, "\x89PNG")) "image/png" else if (std.mem.startsWith(u8, file, "\xff\xd8")) "image/jpeg" else return error.NoImage;
    const decoded = try platform.decodeImage(testing.allocator, .from(kind), .from(file), .{ .max_dimension = 1 << 13, .max_pixels = 1 << 24 });
    defer testing.allocator.free(decoded.pixels.slice());
    return .{ .kind = kind, .width = decoded.width, .height = decoded.height, .size = file.len, .first = decoded.pixels.slice()[0..3].* };
}

fn open(fx: *events.Fixture, path: []const u8) !Tab {
    try fx.start(.{}, &pages);
    errdefer fx.stop();
    const page: Tab = .first(fx);
    _ = try page.ok("Emulation.setDeviceMetricsOverride", .{ .width = 400, .height = 300, .deviceScaleFactor = 1, .mobile = false });
    try page.go(path);
    return page;
}

const draws = platform.capabilities.layout != .unsupported and platform.capabilities.image_encoding != .unsupported;

test "a page that changes sends a frame, and one that rests none, each with its picture" {
    if (comptime !draws) return error.SkipZigTest;
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        const page = try open(&fx, "/page");
        defer fx.stop();
        var cast: Cast = try .start(page, .{});
        const first = try cast.taken();
        try first.expect("image/png", 400, 300);
        try testing.expectEqual([3]u8{ 255, 0, 0 }, first.image.first);
        try first.expectSaid("deviceWidth", 400);
        try first.expectSaid("deviceHeight", 300);
        try first.expectSaid("pageScaleFactor", 1);
        try first.expectSaid("offsetTop", 0);
        try testing.expect(cdp.at(first.said, "metadata.timestamp") != null and cdp.at(first.said, "metadata.monotonicTimestamp") != null);
        try cast.forget();
        try cast.expectNone();

        try page.run("d.style.background = 'blue'");
        try testing.expectEqual([3]u8{ 0, 0, 255 }, (try cast.taken()).image.first);
        // What is not to be seen: the same again, a rule that nothing goes by, something far below, an attribute.
        for ([_][]const u8{ "d.style.background = 'rgb(0, 0, 255)'", "d.style.transitionDelay = '1s'", "{ const far = document.createElement('p'); far.style = 'position:absolute;top:9000px'; far.textContent = 'far'; document.body.append(far) }", "d.dataset.a = 1", "document.title = 'other'" }) |change| {
            errdefer std.debug.print("{s}\n", .{change});
            try page.run(change);
            try cast.expectNone();
        }
        // It is one at a time, and another page is in the same one.
        try page.refused("Page.startScreencast", .{}, -32000, "Screencast is already active");
        const number = first.number();
        const from = fx.rec.log.items.len;
        try page.goOn("/long");
        _ = try page.hears("Page.screencastVisibilityChanged", from, &.{});
        const other = try cast.taken();
        try testing.expectEqual([3]u8{ 255, 255, 255 }, other.image.first);
        try testing.expectEqual(number, other.number());
        // Over: and the next one has another number.
        try cast.stop();
        try cast.forget();
        try page.run("p.textContent = 'unseen'");
        try cast.expectNone();
        cast = try .start(page, .{ .format = "jpeg" });
        const again = try cast.taken();
        try again.expect("image/jpeg", 400, 300);
        try testing.expectEqual(number + 1, again.number());
        // The session goes with one.
        const beside = try page.another();
        _ = try Cast.start(beside, .{});
        try beside.detach();
        _ = try page.ok("Page.disable", .{});
        try page.run("p.textContent = 'for nobody'");
    }
}

test "whatever a person would see change is a frame" {
    if (comptime !draws) return error.SkipZigTest;
    var fx: events.Fixture = .{};
    const page = try open(&fx, "/page");
    defer fx.stop();
    _ = try page.ok("Emulation.setDeviceMetricsOverride", .{ .width = 400, .height = 800, .deviceScaleFactor = 1, .mobile = false });
    var cast: Cast = try .start(page, .{});
    for ([_][]const u8{
        "p.textContent = 'other'",
        "p.firstChild.data = 'a text'",
        "p.className = 'late'",
        "i.value = 'typed'",
        "t.value = 'typed'",
        "c.checked = true",
        "l.selectedIndex = 1",
        "i.focus()",
        "i.blur()",
        "getSelection().selectAllChildren(p)",
        "getSelection().removeAllRanges()",
        "x.getContext('2d').fillRect(0, 0, 30, 30)",
        "x.getContext('2d').clearRect(0, 0, 10, 10)",
        "createImageBitmap(x).then(bitmap => y.getContext('bitmaprenderer').transferFromImageBitmap(bitmap))",
        "z.transferControlToOffscreen().getContext('2d').fillRect(0, 0, 20, 20)",
        "s.scrollTop = 30",
        "r.contentDocument.getElementById('q').textContent = 'changed'",
        "m.src = '/image'",
        "d.style.background = 'url(/image)'",
        "document.body.style.height = '2000px'; scrollTo(0, 40)",
        "scrollTo(0, 0)",
        "document.adoptedStyleSheets = [Object.assign(new CSSStyleSheet, {})]; document.adoptedStyleSheets[0].replaceSync('p{color:red}')",
        "document.adoptedStyleSheets[0].cssRules[0].style.color = 'blue'",
        "d.attachShadow({ mode: 'open' }).innerHTML = '<b>shadow</b>'",
        "d.shadowRoot.firstChild.textContent = 'dark'",
        "d.style.transition = 'margin-left 60ms'; d.offsetWidth; d.style.marginLeft = '40px'",
        "{ const g = document.createElement('dialog'); g.id = 'g'; g.textContent = 'dialog'; document.body.append(g); g.showModal() }",
        "g.close()",
        "d.animate([{ opacity: 1 }, { opacity: 0.5 }], { duration: 60, fill: 'forwards' })",
        "d.remove()",
    }) |change| {
        errdefer std.debug.print("{s}\n", .{change});
        // (A class without a rule changes nothing until there is one.)
        if (std.mem.eql(u8, change, "p.className = 'late'")) {
            try page.run("document.head.append(Object.assign(document.createElement('style'), { textContent: '.late { color: green }' }))");
        }
        try cast.forget();
        try page.run(change);
        _ = try cast.taken();
    }
    // An animation is a picture after another until it ends.
    try cast.forget();
    try page.run("a = p.animate([{ marginLeft: '0' }, { marginLeft: '100px' }], { duration: 1000, iterations: Infinity })");
    for (0..4) |_| _ = try cast.taken();
    try page.run("a.cancel()");
    try cast.forget();
    try cast.expectNone();
    // What the user does.
    _ = try page.ok("Input.dispatchMouseEvent", .{ .type = "mouseMoved", .x = 5, .y = 5 });
    try page.run("i.focus()");
    try cast.forget();
    _ = try page.ok("Input.insertText", .{ .text = "more" });
    _ = try cast.taken();
    _ = try page.ok("Emulation.setDeviceMetricsOverride", .{ .width = 500, .height = 400, .deviceScaleFactor = 1, .mobile = false });
    try (try cast.taken()).expect("image/png", 500, 400);
}

test "a client that has frames that it has not looked at is sent no more, and then the page as it is" {
    if (comptime !draws) return error.SkipZigTest;
    for (events.forms) |in_processes| {
        var fx: events.Fixture = .{ .own_processes = in_processes };
        const page = try open(&fx, "/page");
        defer fx.stop();
        // Three where it says nothing.
        var cast: Cast = try .start(page, .{});
        const number = (try cast.next()).number();
        for ([_][]const u8{ "rgb(0, 0, 1)", "rgb(0, 0, 2)" }) |color| {
            try page.run(try page.format("d.style.background = '{s}'", .{color}));
            _ = try cast.next();
        }
        const drawn = try picturesOf(&fx);
        for ([_][]const u8{ "rgb(0, 0, 3)", "rgb(0, 0, 4)" }) |color| {
            try page.run(try page.format("d.style.background = '{s}'", .{color}));
            try cast.expectNone();
        }
        // And what is not sent is not drawn.
        try testing.expectEqual(drawn, try picturesOf(&fx));
        // One that is over is not counted.
        _ = try page.ok("Page.screencastFrameAck", .{ .sessionId = number + 1 });
        try cast.expectNone();
        _ = try page.ok("Page.screencastFrameAck", .{ .sessionId = number });
        try testing.expectEqual([3]u8{ 0, 0, 4 }, (try cast.next()).image.first);
        for (0..3) |_| _ = try page.ok("Page.screencastFrameAck", .{ .sessionId = number });
        try cast.expectNone();
        try cast.stop();

        cast = try .start(page, .{ .maxFramesInFlight = 1 });
        _ = try cast.next();
        try page.run("d.style.background = 'rgb(0, 0, 5)'");
        try cast.expectNone();
        try cast.stop();
        // Every third picture.
        cast = try .start(page, .{ .everyNthFrame = 3 });
        try cast.expectNone();
        for (6..12) |blue| {
            try page.run(try page.format("d.style.background = 'rgb(0, 0, {d})'", .{blue}));
            try cast.settle();
        }
        try testing.expectEqual([3]u8{ 0, 0, 7 }, (try cast.taken()).image.first);
        try testing.expectEqual([3]u8{ 0, 0, 10 }, (try cast.taken()).image.first);
        try cast.expectNone();
    }
}

/// How many pictures of pages have been made in the Browser of `fx`. (Of a page's own process: none that are known here.)
fn picturesOf(fx: *events.Fixture) !u64 {
    if (fx.inProcesses()) return 0;
    var made: u64 = 0;
    try fx.inside(&made, struct {
        fn read(context: ?*anyopaque, browser: *@import("browser").Browser) void {
            const out: *u64 = @ptrCast(@alignCast(context.?));
            out.* = @import("browser").page_picture.madeIn(browser);
        }
    }.read);
    return made;
}

test "a page that nobody watches is not drawn" {
    if (comptime !draws) return error.SkipZigTest;
    var fx: events.Fixture = .{};
    const page = try open(&fx, "/page");
    defer fx.stop();
    const change = "p.textContent += '!'; p.animate([{ marginLeft: '0' }, { marginLeft: '10px' }], 50)";
    var cast: Cast = .{ .page = page, .at = 0 };
    try page.run(change);
    try cast.settle();
    try testing.expectEqual(0, try picturesOf(&fx));
    cast = try .start(page, .{});
    _ = try cast.taken();
    try cast.stop();
    try cast.settle();
    const drawn = try picturesOf(&fx);
    try testing.expect(drawn > 0 or fx.inProcesses());
    try page.run(change);
    try cast.settle();
    try testing.expectEqual(drawn, try picturesOf(&fx));
}

test "how large a frame is, and in which format" {
    if (comptime !draws) return error.SkipZigTest;
    var fx: events.Fixture = .{};
    const page = try open(&fx, "/long");
    defer fx.stop();
    try page.refused("Page.startScreencast", .{ .everyNthFrame = 0 }, -32602, "everyNthFrame must be a positive integer");
    try page.refused("Page.startScreencast", .{ .maxFramesInFlight = 0 }, -32602, "maxFramesInFlight must be a positive integer");
    for ([_]struct { Asked, []const u8, u32, u32 }{
        .{ .{ .maxWidth = 200, .maxHeight = 200 }, "image/png", 200, 150 },
        .{ .{ .maxWidth = 4000, .maxHeight = 3000 }, "image/png", 400, 300 },
        .{ .{ .maxWidth = 133 }, "image/png", 133, 100 },
        .{ .{ .maxHeight = 50 }, "image/png", 67, 50 },
        .{ .{ .maxWidth = 0, .maxHeight = -3, .format = "png" }, "image/png", 400, 300 },
    }) |case| {
        const asked, const kind, const width, const height = case;
        var cast: Cast = try .start(page, asked);
        try (try cast.taken()).expect(kind, width, height);
        try cast.stop();
    }
    var sizes: [2]usize = undefined;
    for ([_]i64{ 5, 95 }, &sizes) |quality, *size| {
        var cast: Cast = try .start(page, .{ .format = "jpeg", .quality = quality });
        const frame = try cast.taken();
        try frame.expect("image/jpeg", 400, 300);
        size.* = frame.image.size;
        try cast.stop();
    }
    try testing.expect(sizes[0] < sizes[1]);
    // How many pixels the device has to one of the page's does not count.
    _ = try page.ok("Emulation.setDeviceMetricsOverride", .{ .width = 400, .height = 300, .deviceScaleFactor = 2, .mobile = false });
    {
        var cast: Cast = try .start(page, .{});
        try (try cast.taken()).expect("image/png", 400, 300);
        try cast.forget();
        try page.run("scrollTo(0, 700)");
        const scrolled = try cast.taken();
        try scrolled.expectSaid("scrollOffsetY", 700);
        try scrolled.expectSaid("scrollOffsetX", 0);
        try cast.stop();
    }
    // A phone shows a page that says nothing of its width as small as makes it fit.
    try page.run("scrollTo(0, 0)");
    _ = try page.ok("Emulation.setDeviceMetricsOverride", .{ .width = 390, .height = 844, .deviceScaleFactor = 2, .mobile = true });
    try page.goOn("/page");
    var cast: Cast = try .start(page, .{});
    const phone = try cast.taken();
    try phone.expect("image/png", 390, 844);
    try phone.expectSaid("deviceWidth", 390);
    try phone.expectSaid("deviceHeight", 844);
    try phone.expectSaid("pageScaleFactor", 390.0 / 980.0);
}
