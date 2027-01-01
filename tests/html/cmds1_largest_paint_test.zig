//! Lane cmds1: a page's largest contentful paint (GitHub #2460; dom.largest_paint), for who observes it from the start, and for who asks when all is over, as
//! most scripts that measure a page do.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const html = @import("html");
const interfaces = @import("interfaces");
const platform = @import("platform");
const loop_settle = @import("loop_settle.zig");

/// 100 by 50 pixels, of one color, in more bytes than a picture of nothing has.
const picture = "data:image/svg+xml,%3Csvg xmlns=%22http://www.w3.org/2000/svg%22 width=%22100%22 height=%2250%22%3E%3Crect width=%22100%22 height=%2250%22/%3E%3C/svg%3E";

/// As `picture`, in the bytes that one shown so large has.
const large_picture = "data:image/svg+xml,%3Csvg xmlns=%22http://www.w3.org/2000/svg%22 width=%22100%22 height=%2250%22%3E%3Crect width=%22100%22 height=%2250%22/%3E%3C!--" ++ @as([1000]u8, @splat('x')) ++ "--%3E%3C/svg%3E";

/// And another.
const other_picture = "data:image/svg+xml,%3Csvg xmlns=%22http://www.w3.org/2000/svg%22 width=%22100%22 height=%2250%22%3E%3Ccircle r=%2250%22/%3E%3C/svg%3E";

const Page = struct {
    browser: *browser_mod.Browser,

    fn open(head: []const u8, body: []const u8) !Page {
        const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true, .platform = .{ .virtual_clock = true } });
        errdefer browser.deinit();
        try browser.navigate("about:blank", .window);
        const markup = try std.fmt.allocPrint(testing.allocator, "<!doctype html><head><style>body {{ margin: 0 }} p {{ margin: 0; width: max-content }} @keyframes in {{ from {{ opacity: 0 }} }} .small {{ font-size: 10px }} .large {{ font-size: 40px }}</style>{s}</head><body>{s}</body>", .{ head, body });
        defer testing.allocator.free(markup);
        try (browser.current_context orelse return error.NoPage).loadHTML(markup, .{ .base_url = "about:blank" });
        try loop_settle.settle(browser);
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn run(self: Page, script: []const u8) !void {
        try (self.browser.current_context orelse return error.NoPage).runScript(script);
        try loop_settle.settle(self.browser);
    }

    fn turnWheel(self: Page) !void {
        const document = (self.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
        const body = (try interfaces.Document.get_body(document)) orelse return error.NoBody;
        var pointer: html.user_input.Pointer = .{};
        _ = html.user_input.wheel(&pointer, body, .{ .x = 0, .y = 10 }, .{});
        try loop_settle.settle(self.browser);
    }

    fn itsPlatform(self: Page) !*platform.BrowserPlatform {
        const state = self.browser.scope.existing(html.platform_state.PlatformState) orelse return error.NoPlatformState;
        return state.browser orelse error.NoPlatformState;
    }

    fn clockBy(self: Page, ms: u64) !void {
        platform.adapter.advanceClock(try self.itsPlatform(), ms * std.time.ns_per_ms);
        try loop_settle.settle(self.browser);
    }

    /// The page's clock moves on, by more than the search for the largest paint ever rests.
    fn later(self: Page) !void {
        try self.clockBy(4000);
    }

    fn expect(self: Page, script: []const u8, answer: []const u8) !void {
        const found = try (self.browser.current_context orelse return error.NoPage).evaluateScriptToString(script, testing.allocator);
        defer testing.allocator.free(found);
        try testing.expectEqualStrings(answer, found);
    }
};

const observer = "globalThis.heard = []; globalThis.observe = (buffered) => new PerformanceObserver((list) => heard.push(...list.getEntries())).observe({ type: 'largest-contentful-paint', buffered });";
/// Of each entry the element, and whether all that it says is as the element is. (A token of a formula is as high as its letters are, and its text as high as a line: MathML Core 3.2.1.1.)
const said = "heard.map((entry) => { const { element, id, size, url, name, entryType, duration, startTime, renderTime, loadTime, paintTime } = entry; const range = new Range(); if (element?.localName === 'mi') range.selectNodeContents(element); const box = (element?.localName === 'mi' ? range : element)?.getBoundingClientRect(); return [id, element?.id === id && name === '' && entryType === 'largest-contentful-paint' && duration === 0 && startTime >= 0 && renderTime === startTime && paintTime === startTime && (url ? loadTime >= 0 && loadTime <= startTime : loadTime === 0) && size <= (box.width + 1) * (box.height + 2) && size >= 0.75 * box.width * box.height ? '' : ' ' + JSON.stringify(entry) + box?.width + 'x' + box?.height].join(''); }).join()";

const Step = struct { act: []const u8 = "", turns_wheel: bool = false, then: []const u8 };
const Case = struct { what: []const u8, body: []const u8 = "", first: []const u8, steps: []const Step = &.{}, late: []const u8, has_picture: bool = false, grows: bool = false };

const cases = [_]Case{
    .{ .what = "a text, a larger one and a smaller one", .body = "<p id=a class=small>A text</p>", .first = "a", .steps = &.{
        .{ .act = "document.body.insertAdjacentHTML('beforeend', '<p id=b class=large>A larger text</p>')", .then = "a,b" },
        .{ .act = "document.body.insertAdjacentHTML('beforeend', '<p id=c>A text</p>')", .then = "a,b" },
    }, .late = "a,b" },
    .{ .what = "a picture behind a text", .body = "<p id=a class=small>Text</p>", .first = "a", .steps = &.{
        .{ .act = "document.body.insertAdjacentHTML('beforeend', `<img id=b src=\"" ++ picture ++ "\">`)", .then = "a,b" },
    }, .late = "a,b", .has_picture = true },
    .{ .what = "a picture that its element had before, and is larger now", .body = "<img id=a width=20 height=10 src=\"" ++ picture ++ "\">", .first = "a", .steps = &.{
        .{ .act = "a.src = `" ++ other_picture ++ "`; a.width = 40; a.height = 20", .then = "a,a" },
        .{ .act = "a.src = `" ++ picture ++ "`; a.width = 60; a.height = 30", .then = "a,a,a" },
    }, .late = "a", .has_picture = true, .grows = true },
    // (Who asks late hears of one: a picture comes by the machine's clock, which is behind all that the page's says here.)
    .{ .what = "a picture that is larger by one pixel", .body = "<img id=a width=40 height=40 src=\"" ++ picture ++ "\">", .first = "a", .steps = &.{
        .{ .act = "document.body.insertAdjacentHTML('beforeend', `<img id=b width=41 height=41 src=\"" ++ other_picture ++ "\">`)", .then = "a,b" },
    }, .late = "b", .has_picture = true },
    .{ .what = "a text that grows is the same text", .body = "<p id=a class=small>A text</p>", .first = "a", .steps = &.{
        .{ .act = "a.className = 'large'; a.firstChild.data = 'Another text, and a longer one'", .then = "a {" },
    }, .late = "a" },
    .{ .what = "one that is shown later", .body = "<p id=a class=small>Text</p><p id=b class=large hidden>A larger text</p>", .first = "a", .steps = &.{
        .{ .act = "b.hidden = false", .then = "a,b" },
    }, .late = "b" },
    .{ .what = "what is out of sight", .body = "<p id=a class=small>Text</p><p id=b class=large style='position: absolute; top: 5000px'>A larger text</p><div style='overflow: hidden; height: 20px'><p id=c class=large style='margin-top: 30px'>A larger text</p></div>", .first = "a", .late = "a" },
    .{ .what = "a text in an element on its line is its block's", .body = "<p id=a class=small>A <b id=b>text</b></p>", .first = "a", .late = "a" },
    .{ .what = "a picture that a style brings", .body = "<div id=a style=\"width: 100px; height: 50px; background-image: url('" ++ picture ++ "')\"></div>", .first = "a", .late = "a", .has_picture = true },
    .{ .what = "the background of the whole view", .body = "<div id=a style=\"width: 100vw; height: 100vh; background-image: url('" ++ picture ++ "')\"><p id=b class=small>Text</p></div>", .first = "b", .late = "b" },
    .{ .what = "a text for a reader of the screen alone", .body = "<p id=a class=small>Text</p><p id=b class=large style='position: absolute; width: 1px; height: 1px; overflow: hidden; white-space: nowrap'>A larger text</p>", .first = "a", .late = "a" },
    .{ .what = "a text that its block cuts off", .body = "<p id=a class=large style='width: 100px; overflow: hidden; white-space: nowrap'>A text that goes on</p>", .first = "a", .late = "a" },
    .{ .what = "a text that a box on its line cuts off", .body = "<div><span id=a class=large style='display: inline-block; width: 100px; overflow: hidden; white-space: nowrap'><span>A text</span> that <b>goes</b> on</span></div>", .first = "a", .late = "a" },
    .{ .what = "a text that nobody sees, above one that is seen", .body = "<p id=a class=small>Text</p><p class=large style='color: transparent'>A larger text</p>", .first = "a", .late = "a" },
    .{ .what = "a text that a style brings on a line", .body = "<style>span::before { content: 'A text of a style' }</style><div id=a style='width: max-content'><span></span></div>", .first = "a", .steps = &.{
        .{ .act = "document.body.appendChild(Object.assign(document.createElement('div'), { id: 'b', style: 'width: max-content; font-size: 30px' })).append(document.createElement('span'))", .then = "a,b" },
    }, .late = "a,b" },
    .{ .what = "what comes behind a large one, hidden at first, in small parts, or as a picture", .body = "<p id=a style='font-size: 20px'>A text of some length</p><div id=h style='display: none'><p id=b class=large>A larger text than that</p></div>", .first = "a", .steps = &.{
        .{ .act = "document.body.insertAdjacentHTML('beforeend', '<p id=s class=small>Small</p>')", .then = "a" },
        .{ .act = "h.style.display = ''", .then = "a,b" },
        .{ .act = "document.body.insertAdjacentHTML('beforeend', '<p id=c style=\"font-size: 40px\"></p>'); for (let i = 0; i < 6; i++) c.append(Object.assign(document.createElement('b'), { textContent: 'Word' }), ' ')", .then = "a,b,c" },
        .{ .act = "document.body.insertAdjacentHTML('beforeend', `<img id=d width=700 height=350 src=\"" ++ large_picture ++ "\">`)", .then = "a,b,c,d" },
    }, .late = "b,c,d", .has_picture = true },
    .{ .what = "texts and a picture that were made before, and come into the tree later", .body = "<style>.g::before { content: 'A text of a style' }</style><p id=a class=small>Text</p><script>const made = (id, name, more) => Object.assign(document.createElement(name), { id }, more); const b = made('b', 'p', { textContent: 'A larger text' }), c = made('c', 'div', { className: 'g', style: 'width: max-content; font-size: 30px' }), d = made('d', 'img', { src: `" ++ large_picture ++ "` }); d.width = 700; d.height = 350</script>", .first = "a", .steps = &.{
        .{ .act = "document.body.append(b)", .then = "a,b" },
        .{ .act = "b.after(c)", .then = "a,b,c" },
        .{ .act = "c.after(d)", .then = "a,b,c,d" },
    }, .late = "c,d", .has_picture = true },
    .{ .what = "a text in what was empty before, on a line and in a box that was hidden", .body = "<p id=a class=small>Text</p><p id=b class=large><i><b id=i></b></i></p><div id=h hidden><p id=c class=large></p></div>", .first = "a", .steps = &.{
        .{ .act = "i.textContent = 'A larger text'", .then = "a,b" },
        .{ .act = "c.textContent = 'A text that is larger than both'", .then = "a,b" },
        .{ .act = "h.hidden = false", .then = "a,b,c" },
    }, .late = "a,b,c" },
    .{ .what = "a text that is no more than its first letter, which has a style of its own", .body = "<style>p::first-letter { color: red }</style><p id=a class=small>A</p>", .first = "a", .steps = &.{
        .{ .act = "document.body.insertAdjacentHTML('beforeend', '<p id=b class=large>Larger</p>')", .then = "a,b" },
    }, .late = "a,b" },
    .{ .what = "a text that a style takes from an attribute", .body = "<style>[data-text]::before { content: attr(data-text) }</style><p id=a class=small>Text</p>", .first = "a", .steps = &.{
        .{ .act = "document.body.insertAdjacentHTML('beforeend', '<div id=b style=\"width: max-content; font-size: 30px\" data-text=\"A text of an attribute\"></div>')", .then = "a,b" },
    }, .late = "a,b" },
    .{ .what = "a formula", .body = "<math display=block><mrow><msup><mi id=a>A text in it</mi></msup></mrow></math>", .first = "a", .late = "a" },
    .{ .what = "a drawing that is shown larger than it says", .body = "<img id=a style='width: 200px; height: 100px' src=\"" ++ picture ++ "\">", .first = "a", .late = "a", .has_picture = true },
    .{ .what = "behind a scroll of the page's own", .body = "<p id=a class=small>Text</p><div style='height: 5000px'></div>", .first = "a", .steps = &.{
        .{ .act = "scrollTo(0, 10)", .then = "a" },
        .{ .act = "a.insertAdjacentHTML('afterend', '<p id=b class=large>A larger text</p>')", .then = "a,b" },
    }, .late = "a,b" },
    .{ .what = "a text that the page scrolls to, and one that fades in", .body = "<p id=a class=small>Text</p><div style='height: 3000px'></div><p id=b class=large>A larger text</p>", .first = "a", .steps = &.{
        .{ .act = "scrollTo(0, 3000)", .then = "a,b" },
        .{ .act = "b.insertAdjacentHTML('afterend', '<p id=c class=large style=\"position: fixed; top: 0; animation: in 50ms step-end both\">A text that is larger than both</p>')", .then = "a,b,c" },
    }, .late = "b,c" },
    .{ .what = "behind a scroll of the user's", .body = "<p id=a class=small>Text</p><div style='height: 5000px'></div>", .first = "a", .steps = &.{
        .{ .turns_wheel = true, .then = "a" },
        .{ .act = "document.body.insertAdjacentHTML('afterbegin', '<p id=b class=large>A larger text</p>')", .then = "a" },
    }, .late = "a" },
};

fn needsItsClock() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
}

test "cmds1: the largest of a page's paints, heard as they come" {
    try needsItsClock();
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.what});
        const page = try Page.open("<script>" ++ observer ++ " observe(false);</script>", case.body);
        defer page.close();
        try page.later();
        try page.expect(said, case.first);
        for (case.steps) |step| {
            if (step.turns_wheel) try page.turnWheel() else try page.run(step.act);
            try page.later();
            // (A text that has grown since is another size than its entry says.)
            if (case.grows) try page.expect("heard.map(({ id }) => id).join()", step.then) else if (std.mem.endsWith(u8, step.then, "{")) try page.expect("heard.map(({ id }) => id).join()", "a") else try page.expect(said, step.then);
        }
    }
}

test "cmds1: the largest of a page's paints, for who asks when all is over" {
    try needsItsClock();
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.what});
        const page = try Page.open("<script>" ++ observer ++ "</script>", case.body);
        defer page.close();
        for (case.steps) |step| {
            // (What comes in one frame has one moment.)
            try page.later();
            if (step.turns_wheel) {
                try page.turnWheel();
                continue;
            }
            const task = try std.fmt.allocPrint(testing.allocator, "setTimeout(() => {{ {s} }})", .{step.act});
            defer testing.allocator.free(task);
            try page.run(task);
        }
        try page.later();
        try page.run("observe(true); performance.mark('asked')");
        try page.expect("heard.map(({ id, element }) => element?.id === id ? id : `${id} of nobody`).join()", case.late);
        // Each at its own moment, before anybody asked. (A picture comes by the machine's clock, and not by the page's here.)
        if (!case.has_picture) try page.expect("heard.every(({ startTime }, i) => startTime <= performance.getEntriesByName('asked')[0].startTime && (i === 0 || startTime > heard[i - 1].startTime))", "true");
        // Who does not ask for what has been hears nothing of it.
        try page.run("heard.length = 0; observe(false)");
        try page.expect("heard.length", "0");
    }
}

test "cmds1: who asks for what comes hears of a picture that an element has got since, however old that is" {
    try needsItsClock();
    const page = try Page.open("<script>" ++ observer ++ "</script>", "<p class=small>Text</p><img id=a>");
    defer page.close();
    try page.later();
    try page.run("observe(false)");
    try page.later();
    try page.expect("heard.length", "0");
    try page.run("a.src = `" ++ picture ++ "`");
    try page.later();
    try page.expect(said, "a");
}

/// 100 by 100 pixels of one gray, in 119 bytes.
const raster = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAGQAAABkCAAAAABVicqIAAAAPklEQVR42u3NAQkAAAwDoEVc/zRrcThoAdMDkUgkEolEIpFIJBKJRCKRSCQSiUQikUgkEolEIpFIJBKJ5H8yxkk1tdjDn0oAAAAASUVORK5CYII=";

test "cmds1: a picture that is enlarged counts for the pixels that it has, and a drawing for those that it is shown with" {
    try needsItsClock();
    for ([_]struct { body: []const u8, size: []const u8 }{
        .{ .body = "<img width=100 height=100 src='" ++ raster ++ "'>", .size = "10000" },
        .{ .body = "<img width=300 height=300 src='" ++ raster ++ "'>", .size = "10000" },
        .{ .body = "<div style='width: 300px; height: 300px; background: url(" ++ raster ++ ") 0 0 / 100%'></div>", .size = "10000" },
        .{ .body = "<img width=150 height=100 src=\"" ++ picture ++ "\">", .size = "15000" },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case.body});
        const page = try Page.open("<script>" ++ observer ++ " observe(false);</script>", case.body);
        defer page.close();
        try page.later();
        try page.expect("heard.map(({ size }) => size).join()", case.size);
    }
}

test "cmds1: a row of texts that grow by a pixel each ends with the last of them, and the page is not laid out for each" {
    try needsItsClock();
    const page = try Page.open("<script>" ++ observer ++ " observe(false);</script>", "<p id=t0 style='font-size: 20px'>Text</p>");
    defer page.close();
    try page.later();
    try page.expect(said, "t0");
    try page.run("globalThis.last = 0; globalThis.grow = () => setTimeout(() => { last++; document.body.insertAdjacentHTML('afterbegin', `<p id=t${last} style='font-size: ${20 + last}px; position: absolute'>Text</p>`) })");
    const before = platform.adapter.layoutPasses(try page.itsPlatform());
    const row = 40;
    for (0..row) |_| {
        try page.run("grow()");
        try page.clockBy(20);
    }
    try page.later();
    const passes = platform.adapter.layoutPasses(try page.itsPlatform()) - before;
    // Each has an entry, at its own moment.
    try page.expect("[last, heard.length, heard.at(-1).id, heard.every(({ id, startTime }, i) => id === `t${i}` && (i === 0 || startTime > heard[i - 1].startTime))].join()", std.fmt.comptimePrint("{d},{d},t{d},true", .{ row, row + 1, row }));
    // (In those 800 ms it rests 100 ms at the least behind each look.)
    errdefer std.debug.print("{d} layouts\n", .{passes});
    try testing.expect(passes >= 1 and passes <= 10);
}
