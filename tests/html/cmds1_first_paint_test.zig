//! Lane cmds1: a page's first paint and first contentful paint (Paint Timing; GitHub #2460), which are found with no picture of the page made, and
//! with no layout where nobody asks for them (dom.paint_timing).
//!
//! Each page is read twice: by a script that observed the entries from its start, and by one that asks when all is over.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const dom = @import("dom");
const give_up = @import("give_up");
const html = @import("html");
const interfaces = @import("interfaces");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");
const http = @import("module1_http_server.zig");
const loop_settle = @import("loop_settle.zig");

const picture = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==";

const both = "first-paint,first-contentful-paint";
const paint = "first-paint";

const Case = struct {
    what: []const u8,
    head: []const u8 = "",
    body: []const u8 = "",
    /// Run once the page is loaded and nothing is left to do. `first`: what was there before it.
    act: []const u8 = "",
    first: ?[]const u8 = null,
    then: []const u8,
};

const cases = [_]Case{
    .{ .what = "an empty page", .then = "" },
    .{ .what = "a text", .body = "<p>A text</p>", .then = both },
    .{ .what = "a text that comes later", .act = "document.body.append('A text')", .first = "", .then = both },
    .{ .what = "white space", .body = "<p> \n\t </p>", .then = "" },
    .{ .what = "the title and a script", .head = "<title>A title</title>", .body = "<script>globalThis.one = 1;</script>", .then = "" },
    .{ .what = "a box with a background", .body = "<div style='width: 10px; height: 10px; background: red'></div>", .then = paint },
    .{ .what = "the background of the page", .act = "document.body.style.backgroundColor = '#AA0000'", .first = "", .then = paint },
    .{ .what = "a box, and a text behind it", .body = "<div style='width: 10px; height: 10px; background: red'></div>", .act = "document.body.append('A text')", .first = paint, .then = both },

    .{ .what = "display: none, and then shown", .body = "<div id=it style='display: none'><p>A text</p></div>", .act = "it.style.display = 'block'", .first = "", .then = both },
    .{ .what = "visibility: hidden", .body = "<div id=it style='visibility: hidden'>A text</div>", .act = "it.style.visibility = ''", .first = "", .then = both },
    .{ .what = "a visible element in a hidden one", .body = "<div style='visibility: hidden'><p style='visibility: visible'>A text</p></div>", .then = both },
    .{ .what = "opacity: 0 around it", .body = "<div id=it style='opacity: 0'><p style='opacity: 1'>A text</p></div>", .act = "it.style.opacity = 0.1", .first = "", .then = both },
    .{ .what = "a closed details", .body = "<details id=it><summary></summary><p>A text</p></details>", .act = "it.open = true", .then = both, .first = paint },
    .{ .what = "a text of no color", .body = "<p style='color: transparent'>A text</p>", .then = both },
    .{ .what = "what is hidden ahead of what is not", .body = "<div style='display: none'><p>One</p><img src='" ++ picture ++ "'></div><p>Two</p>", .then = both },

    .{ .what = "left of the page", .body = "<p id=it style='position: absolute; left: -1000px; width: 100px'>A text</p>", .act = "it.style.left = 0", .first = "", .then = both },
    .{ .what = "a link that is moved out of the page, and a text", .body = "<a style='position: absolute; left: -9999px'>To the content</a><p>A text</p>", .then = both },
    .{ .what = "below the window", .body = "<p style='margin-top: 5000px'>A text</p>", .then = both },
    .{ .what = "as small as nothing", .body = "<p id=it style='transform: scale(0)'>A text</p>", .act = "it.style.transform = ''", .first = "", .then = both },

    .{ .what = "a picture", .body = "<img src='" ++ picture ++ "'>", .then = both },
    .{ .what = "a picture that is not there", .body = "<img src='data:image/png,nothing'>", .then = "" },
    .{ .what = "a background picture", .body = "<div style=\"width: 10px; height: 10px; background-image: url('" ++ picture ++ "')\"></div>", .then = both },
    .{ .what = "a background picture without a size", .body = "<div id=it style=\"width: 10px; height: 10px; background-image: url('" ++ picture ++ "'); background-size: 0 0\"></div>", .act = "it.style.backgroundSize = ''", .first = "", .then = both },
    .{ .what = "a gradient", .body = "<div style='width: 10px; height: 10px; background-image: linear-gradient(red, blue)'></div>", .then = paint },
    .{ .what = "a canvas", .body = "<canvas id=it width=10 height=10></canvas>", .act = "it.getContext('2d')", .first = "", .then = both },
    .{ .what = "a drawing", .body = "<svg width=10 height=10><defs><rect id=one width=5 height=5 /></defs><use id=it href='#one' style='display: none' /></svg>", .act = "it.style.display = ''", .first = "", .then = both },
    .{ .what = "a text field", .body = "<input id=it>", .act = "it.setAttribute('value', 'A text')", .first = paint, .then = both },
    .{ .what = "what a field asks for", .body = "<input placeholder='A name'>", .then = both },
    .{ .what = "a text area", .body = "<textarea>A text</textarea>", .then = both },
    .{ .what = "a drop-down box", .body = "<select><option>One</option></select>", .then = both },
    .{ .what = "a text that a style brings", .head = "<style>.it::after { content: 'A text' }</style>", .body = "<div id=it></div>", .act = "it.className = 'it'", .first = "", .then = both },
    .{ .what = "a shadow tree", .body = "<div><template shadowrootmode=open><slot></slot></template><p>A text</p></div>", .then = both },
    .{ .what = "a child that no slot takes", .body = "<div><template shadowrootmode=open></template><p>A text</p></div>", .then = "" },
    .{ .what = "a frame", .body = "<iframe srcdoc='<p>A text</p>'></iframe>", .then = paint },
    .{ .what = "a frame in what is not seen", .body = "<div style='opacity: 0'><iframe srcdoc='<p>A text</p>'></iframe></div>", .then = "" },
};

const entries = "performance.getEntriesByType('paint').map(({ name, entryType, duration, startTime, paintTime, presentationTime }) => entryType === 'paint' && duration === 0 && startTime > 0 && startTime === paintTime && presentationTime === null ? name : 'another').join()";

const Page = struct {
    browser: *browser_mod.Browser,

    fn open(head: []const u8, body: []const u8) !Page {
        const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .enable_test_utils = true });
        errdefer browser.deinit();
        try browser.navigate("about:blank", .window);
        const markup = try std.fmt.allocPrint(testing.allocator, "<!doctype html><head>{s}</head><body>{s}</body>", .{ head, body });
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

    fn expect(self: Page, script: []const u8, answer: []const u8) !void {
        const found = try (self.browser.current_context orelse return error.NoPage).evaluateScriptToString(script, testing.allocator);
        defer testing.allocator.free(found);
        try testing.expectEqualStrings(answer, found);
    }

    fn document(self: Page) !*@import("runtime").Instance {
        return (self.browser.current_context orelse return error.NoPage).document_instance orelse error.NoDocument;
    }
};

test "cmds1: a page's first paint and first contentful paint, heard as they come and asked for later" {
    var failed: usize = 0;
    for (cases) |case| for ([_]bool{ true, false }) |listens| {
        heardOrAsked(case, listens) catch |err| {
            std.debug.print("{s}{s}: {t}\n", .{ case.what, if (listens) "" else ", asked for later", err });
            failed += 1;
        };
    };
    try testing.expectEqual(0, failed);
}

fn heardOrAsked(case: Case, listens: bool) !void {
    const observer = "<script>globalThis.heard = []; new PerformanceObserver((list) => heard.push(...list.getEntries().map((entry) => entry.name))).observe({ type: 'paint' });</script>";
    const head = try std.mem.concat(testing.allocator, u8, &.{ if (listens) observer else "", case.head });
    defer testing.allocator.free(head);
    const page = try Page.open(head, case.body);
    defer page.close();
    if (listens) if (case.first) |first| try page.expect("heard.join()", first);
    if (case.act.len != 0) try page.run(case.act);
    if (listens) try page.expect("heard.join()", case.then);
    // (Who asks for the first time has the page looked at whole, at its next update.)
    if (!listens) try page.run(entries);
    try page.expect(entries, case.then);
}

test "cmds1: the moment of a page's first content is the one at which it came, whoever asks when" {
    const page = try Page.open("", "<div id=it hidden>A text</div>");
    defer page.close();
    try page.run("performance.mark('before')");
    try testing.expect(dom.paint_timing.waits(try page.document()));
    try page.run("it.hidden = false");
    // Nobody waits any more, and no later change is looked at for this.
    try testing.expect(!dom.paint_timing.waits(try page.document()));
    try page.run("performance.mark('behind'); document.body.append('More')");
    try page.expect(
        \\(() => { const at = (name) => performance.getEntriesByName(name)[0].startTime; return [at('before') < at('first-contentful-paint'), at('first-contentful-paint') <= at('behind')].join(); })()
    , "true,true");
}

test "cmds1: a frame has its own first paints, and none while nobody sees it" {
    const page = try Page.open("", "<iframe id=seen srcdoc='<p>A text</p>'></iframe><iframe id=unseen style='display: none' srcdoc='<p>A text</p>'></iframe>");
    defer page.close();
    const of = "['seen', 'unseen'].map((id) => document.getElementById(id).contentWindow.performance.getEntriesByType('paint').map((entry) => entry.name).join()).join(' and ')";
    try page.run(of);
    try page.expect(of, both ++ " and ");
    try page.run("unseen.style.display = ''");
    try page.expect(of, both ++ " and " ++ both);
}

test "cmds1: a page without a style sheet has its first paint with no style read" {
    const page = try Page.open("<title>A title</title><script>globalThis.one = 1;</script>", "<div hidden>One</div><noscript>Two</noscript><div><p>A text</p></div>");
    defer page.close();
    const document = try page.document();
    try testing.expect(!dom.paint_timing.waits(document));
    try testing.expect(!dom.document_internals.getInternal(document).?.style_engine.hasActiveSheets());
    try page.run(entries);
    try page.expect(entries, both);
}

/// A page that nobody asks for a style, and what its sheets say.
const Quiet = struct {
    what: []const u8,
    css: []const u8,
    body: []const u8,
    /// Something of its content is seen.
    seen: bool = true,
    /// No style of it is read for that.
    unread: bool = true,
    /// And then this is done, and something is seen.
    act: []const u8 = "",
};

const quiet_pages = [_]Quiet{
    .{ .what = "a sheet that hides nothing", .css = "body { margin: 0; background: #fff } .a { display: flex; color: red } @media (min-width: 1px) { .b { display: grid } }", .body = "<div class=a><p class=b>A text</p></div>" },
    .{ .what = "a drawing", .css = "svg { width: 1em }", .body = "<svg viewBox='0 0 1 1'><g fill=none><path d='M0 0h1v1z'/></g></svg>" },
    .{ .what = "a style of its own", .css = "p { color: red }", .body = "<p style='display: flex; color: blue'>A text</p>" },
    .{ .what = "a text behind what is hidden", .css = ".gone, #gone, [data-gone] { display: none } .out { opacity: 0 } .no { visibility: hidden }", .body = "<div class=gone>One</div><div id=gone>Two</div><div data-gone>Three</div><div class='x out'><p>Four</p></div><p class=no>Five</p><p>Six</p>" },
    .{ .what = "a picture in a drop-down box behind a menu", .css = ".menu { display: none }", .body = "<ul class=menu><li>One</ul><select><option>Two</select>" },
    .{ .what = "what is hidden on paper", .css = "@media print { p { display: none } } @media (max-width: 1px) { p { opacity: 0 } }", .body = "<p>A text</p>" },
    // (An update reads the styles of a page whose sheets have a transition or a font, whoever waits for its first paint.)
    .{ .what = "a move of a color", .css = "p { transition: color 1s }", .body = "<p>A text</p>", .unread = false },
    .{ .what = "a font that another one stands in for", .css = "@font-face { font-family: page; src: url(data:font/ttf,none); font-display: swap } p { font-family: page }", .body = "<p>A text</p>", .unread = false },
    .{ .what = "a class in capitals", .css = ".Gone { display: none }", .body = "<p class=other>A text</p>" },
    .{ .what = "the page is empty", .css = "body { color: red }", .body = "<div id=it></div>", .seen = false, .act = "it.append('A text')" },

    .{ .what = "all is hidden", .css = "body { opacity: 0 } body.ready { opacity: 1 }", .body = "<p>A text</p>", .seen = false, .unread = false, .act = "document.body.className = 'ready'" },
    .{ .what = "hidden in a rule in a rule", .css = ".a { .b & { display: none } }", .body = "<div id=it class=b><p class=a>A text</p></div>", .seen = false, .unread = false, .act = "it.className = ''" },
    .{ .what = "hidden by what it is not", .css = ":not(.ready) > p { visibility: hidden }", .body = "<div id=it><p>A text</p></div>", .seen = false, .unread = false, .act = "it.className = 'ready'" },
    .{ .what = "hidden by one of several", .css = ":is(p, .x) { display: none }", .body = "<p id=it>A text</p>", .seen = false, .unread = false, .act = "it.outerHTML = '<b>A text</b>'" },
    .{ .what = "hidden by a variable", .css = ":root { --shown: none } p { display: var(--shown) }", .body = "<p>A text</p>", .seen = false, .unread = false, .act = "document.documentElement.style.setProperty('--shown', 'block')" },
    .{ .what = "a rule that is taken back", .css = "p { display: none } p.a { display: block }", .body = "<p class=a>A text</p>", .unread = false },
    .{ .what = "one that a sheet shows though it is hidden", .css = ".a { display: block }", .body = "<p class=a hidden>A text</p>", .unread = false },
    .{ .what = "a drawing that is hidden", .css = "path { display: none } .on path { display: inline }", .body = "<svg id=it viewBox='0 0 1 1'><path d='M0 0h1v1z'/></svg>", .seen = false, .unread = false, .act = "it.setAttribute('class', 'on')" },
    .{ .what = "a host that its own tree hides", .css = "b { color: red }", .body = "<div id=it><template shadowrootmode=open><style>:host(:not(.on)) { display: none }</style><slot></slot></template>A text</div>", .seen = false, .unread = false, .act = "it.className = 'on'" },
    .{ .what = "what a slot hides", .css = "b { color: red }", .body = "<div id=it><template shadowrootmode=open><style>::slotted(p) { display: none }</style><slot></slot></template><p>A text</p></div>", .seen = false, .unread = false, .act = "document.body.append('A text')" },
};

// (GitHub #2589. The first style that is read has the browser's own sheets read, and the page's rules filed: nearly a megabyte.)
test "cmds1: a page that nobody asks for a style has its first paint with none read, where its sheets leave no doubt" {
    var failed: usize = 0;
    for (quiet_pages) |case| {
        quietPage(case) catch |err| {
            std.debug.print("{s}: {t}\n", .{ case.what, err });
            failed += 1;
        };
    }
    try testing.expectEqual(0, failed);
}

fn quietPage(case: Quiet) !void {
    const head = try std.fmt.allocPrint(testing.allocator, "<style>{s}</style>", .{case.css});
    defer testing.allocator.free(head);
    const page = try Page.open(head, case.body);
    defer page.close();
    const document = try page.document();
    if (case.seen == dom.paint_timing.waits(document)) return if (case.seen) error.NotSeen else error.Seen;
    if (case.unread == dom.document_internals.getInternal(document).?.style_engine.hasActiveSheets()) return if (case.unread) error.StyleRead else error.NoStyleRead;
    if (case.act.len == 0) return;
    try page.run(case.act);
    if (dom.paint_timing.waits(document)) return error.NotSeenThen;
}

test "cmds1: a sheet that a script made hides and shows with no style read" {
    const page = try Page.open("", "<p class=gone>One</p>");
    defer page.close();
    // (The text is there before the sheet is.)
    try testing.expect(!dom.paint_timing.waits(try page.document()));
    const other = try Page.open("<script>globalThis.sheet = new CSSStyleSheet(); sheet.replaceSync('p { color: red }'); document.adoptedStyleSheets = [sheet];</script>", "<p>One</p>");
    defer other.close();
    const document = try other.document();
    try testing.expect(!dom.paint_timing.waits(document));
    try testing.expect(!dom.document_internals.getInternal(document).?.style_engine.hasActiveSheets());
}

test "cmds1: what the markup says of an element that paints first is what the browser's style sheet says" {
    const page = try Page.open("<style></style>", "<div id=it></div>");
    defer page.close();
    const it = (try interfaces.Document.get_body(try page.document())) orelse return error.NoBody;
    var failed: usize = 0;
    for (dom.paint_timing.markup_names.keys()) |name| for ([_][]const u8{ "", "hidden", "hidden=until-found", "style=visibility:hidden", "popover", "face=serif" }) |attribute| {
        const script = try std.fmt.allocPrint(testing.allocator, "(() => {{ const made = document.createElement('{s}'), [name, value] = '{s}'.split('='); if (name) made.setAttribute(name, value ?? ''); document.body.replaceChildren(made); }})()", .{ name, attribute });
        defer testing.allocator.free(script);
        try (page.browser.current_context orelse return error.NoPage).runScript(script);
        const element = (try interfaces.Element.get_firstElementChild(it)) orelse return error.NoElement;
        const markup = dom.paint_timing.markupOf(dom.instance_bridge.getNodeBase(element).?, dom.element_data.of(element).?);
        const held = (try dom.style.engine.computedStyle(element, null)) orelse return error.NoStyle;
        defer held.release();
        const style = held.style;
        const is_right = switch (markup) {
            .asks => true,
            .hidden => style.display().box == .none,
            .shown, .replaced => style.display().box != .none and style.keyword(.visibility) == .visible and style.get(.opacity).number == 1 and !dom.style.content_visibility.contentsSkipped(element, style),
        };
        // (Each is there to be asked without its style.)
        if (is_right and (markup != .asks or attribute.len != 0)) continue;
        std.debug.print("<{s} {s}>: {t}\n", .{ name, attribute, markup });
        failed += 1;
    };
    try testing.expectEqual(0, failed);
}

/// 5.2.2: a text in the block period of its font is not painted. The font is on its way until the server lets it go, and the page's clock is a virtual one.
fn textThatWaitsForItsFont() !void {
    for ([_]bool{ true, false }) |comes| {
        const font = try std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/wpt/fonts/Ahem.ttf", testing.allocator, .limited(1 << 20));
        defer testing.allocator.free(font);
        const routes = [_]http.Route{.{ .path = "/font", .content_type = "font/ttf", .body = font, .held = true }};
        const server = try http.Server.start(testing.allocator, &routes);
        defer server.stop();
        var proxy: [64]u8 = undefined;
        const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .proxy = .{ .manual = .{ .http = try server.proxyUrl(&proxy), .no_proxy = "" } }, .platform = .{ .virtual_clock = true } });
        defer browser.deinit();
        const page: Page = .{ .browser = browser };
        try browser.navigateWithOptions("http://paints.test/page.html", .window, .{ .skip_load = true });
        try (browser.current_context orelse return error.NoPage).loadHTML("<!doctype html><style>@font-face { font-family: page; src: url(/font); font-display: block }</style><p style='font: 50px page, monospace'>xx</p>", .{ .base_url = "http://paints.test/page.html" });
        const waiting: give_up.Deadline = .default();
        while (server.count("/font") == 0) {
            if (!waiting.on("the font is asked for")) return error.TimedOut;
            _ = try browser.runEventLoopBlocking(1);
        }
        const document = try page.document();
        for (0..3) |_| {
            try pass(browser, 100);
            try testing.expect(dom.paint_timing.waits(document));
        }
        // It comes, or its period is over and the next font of the list shows the text.
        if (comes) server.release("/font") else try pass(browser, 3_000);
        while (dom.paint_timing.waits(document)) {
            if (!waiting.on("the text is seen")) return error.TimedOut;
            // (The clock stands still while the file is on its way.)
            if (comes) _ = try browser.runEventLoopBlocking(1) else try pass(browser, 20);
        }
        if (!comes) server.release("/font");
    }
}

fn pass(browser: *browser_mod.Browser, ms: u64) !void {
    const state = browser.scope.existing(html.platform_state.PlatformState) orelse return error.NoPlatformState;
    platform.adapter.advanceClock(state.browser orelse return error.NoPlatformState, ms * std.time.ns_per_ms);
    for (0..8) |_| _ = try browser.runEventLoopBlocking(0);
}

test "cmds1: a text that waits for its font is no first paint until it is seen" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try helpers.onFreshThread(textThatWaitsForItsFont);
}

test "cmds1: where the pointer is brings an update of the rendering to a page that waits for its first content only where something in it could be seen" {
    for ([_]struct { []const u8, bool }{ .{ "<div id=it></div>", false }, .{ "<div id=it><p>A text</p></div>", true } }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        const page = try Page.open("<style>p { display: none } #it:hover p { display: block }</style>", case[0]);
        defer page.close();
        const document = try page.document();
        const tree = (dom.refcount.documentCounts(document) orelse return error.NoCounts).version.tree;
        try testing.expect(dom.paint_timing.waits(document));
        try testing.expect(!dom.paint_timing.isDue(document, tree));
        dom.pointer_states.set(document, .pointed, (try @import("interfaces").Document.call_getElementById(document, .initInterned("it"))) orelse return error.NoElement);
        try testing.expectEqual(case[1], dom.paint_timing.isDue(document, tree));
        // A style sheet may bring a text and a color wherever it is.
        dom.update_the_rendering.changed(document);
        try testing.expect(dom.paint_timing.isDue(document, tree));
    }
}
