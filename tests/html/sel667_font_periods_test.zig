//! `font-display` says for how long a text waits for its font, and until when it still takes it (CSS Fonts 4 3.2 and 4.9; GitHub #2238). Crane had read the
//! descriptor and taken every font whenever it came, so the lines of a page moved that had asked for them to stay.
//!
//! The Browser's clock is a virtual one, which stands still while a file is on its way and is moved by the test: no row depends on how long a machine takes.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const html = @import("html");
const platform = @import("platform");
const give_up = @import("give_up");
const interfaces = @import("interfaces");
const helpers = @import("edges_node_holders_helpers.zig");
const http = @import("module1_http_server.zig");

const Browser = browser_mod.Browser;

/// The page's font is as wide as it is high in each letter: two of them are 100px wide at 50px, and no installed font's.
const own = "own";
const next = "next";

const Case = struct {
    display: []const u8,
    /// When the file comes, from the frame on in which the text needed the face.
    after_ms: u64,
    /// The font of the text once it is there, "own" or "next".
    font: []const u8,
};

/// Chrome 160, Firefox 162 and Safari 27.3 have these, but for `optional`: Chrome takes no font that comes over the network after the first frame, however soon, and
/// Firefox one that comes within some 30 ms; Safari has the 100 ms that the specification recommends, and so has Crane (docs/deviations.md has no row: 4.9 leaves it open).
const cases = [_]Case{
    .{ .display = "optional", .after_ms = 0, .font = own },
    .{ .display = "optional", .after_ms = 99, .font = own },
    .{ .display = "optional", .after_ms = 100, .font = next },
    .{ .display = "optional", .after_ms = 60_000, .font = next },
    .{ .display = "fallback", .after_ms = 100, .font = own },
    .{ .display = "fallback", .after_ms = 3_099, .font = own },
    .{ .display = "fallback", .after_ms = 3_100, .font = next },
    .{ .display = "swap", .after_ms = 60_000, .font = own },
    .{ .display = "block", .after_ms = 60_000, .font = own },
    .{ .display = "auto", .after_ms = 60_000, .font = own },
};

const Fixture = struct {
    server: *http.Server,
    browser: *Browser,
    font: []const u8,
    routes: [1]http.Route,
    proxy: [64]u8 = undefined,

    fn start() !*Fixture {
        const self = try testing.allocator.create(Fixture);
        errdefer testing.allocator.destroy(self);
        self.font = try std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/wpt/fonts/Ahem.ttf", testing.allocator, .limited(1 << 20));
        errdefer testing.allocator.free(self.font);
        self.routes = .{.{ .path = "/font", .content_type = "font/ttf", .body = self.font, .held = true }};
        self.server = try http.Server.start(testing.allocator, &self.routes);
        errdefer self.server.stop();
        self.browser = try Browser.init(testing.allocator, .{
            .snapshot_path = "",
            .proxy = .{ .manual = .{ .http = try self.server.proxyUrl(&self.proxy), .no_proxy = "" } },
            .platform = .{ .virtual_clock = true },
        });
        errdefer self.browser.deinit();
        const address = "http://periods.test/page.html";
        try self.browser.navigateWithOptions(address, .window, .{ .skip_load = true });
        try (self.browser.current_context orelse return error.NoPage).loadHTML("<!doctype html><style id=rules></style><p>a page", .{ .base_url = address });
        _ = try self.browser.runEventLoopBlocking(give_up.default_ms);
        return self;
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
        self.server.stop();
        testing.allocator.free(self.font);
        testing.allocator.destroy(self);
    }

    fn page(self: *Fixture) helpers.Page {
        return .{ .browser = self.browser };
    }

    fn run(self: *Fixture, source: []const u8) !void {
        return self.page().run(source);
    }

    fn expectSays(self: *Fixture, want: []const u8, source: []const u8) !void {
        const got = try self.page().evaluate(source);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(want, got);
    }

    /// The page's clock moves on, and the loop does what is due.
    fn pass(self: *Fixture, ms: u64) !void {
        const state = self.browser.scope.existing(html.platform_state.PlatformState) orelse return error.NoPlatformState;
        platform.adapter.advanceClock(state.browser orelse return error.NoPlatformState, ms * std.time.ns_per_ms);
        try self.turn();
    }

    /// (Turns that wait for nothing move no clock.)
    fn turn(self: *Fixture) !void {
        for (0..8) |_| _ = try self.browser.runEventLoopBlocking(0);
    }

    /// Turns the loop until `source` is true. While the file is on its way the page's clock stands still.
    fn until(self: *Fixture, source: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(source)) {
            const answer = try self.page().evaluate(source);
            defer testing.allocator.free(answer);
            if (std.mem.eql(u8, answer, "true")) return;
            _ = try self.browser.runEventLoopBlocking(1);
        }
        return error.TimedOut;
    }

    /// Turns the loop until the server has been asked for the font.
    fn untilAsked(self: *Fixture) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the font is asked for")) {
            if (self.server.count("/font") == 1) return;
            _ = try self.browser.runEventLoopBlocking(1);
        }
        return error.TimedOut;
    }
};

const script =
    \\globalThis.rule = (display) => { rules.textContent = `@font-face { font-family: page; src: url(/font); font-display: ${display} }`; globalThis.face = [...document.fonts][0]; };
    \\globalThis.text = (id) => { const s = document.body.appendChild(document.createElement('span')); s.id = id; s.style.font = '50px/1 page, monospace'; s.textContent = 'xx'; };
    \\globalThis.fontOf = (id) => Math.round(document.getElementById(id).getBoundingClientRect().width) === 100 ? 'own' : 'next';
    \\globalThis.told = []; globalThis.listen = () => face.loaded.then(() => told.push('loaded'), (e) => told.push(e.name));
;

fn testingPlatform() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
}

fn each() !void {
    try testingPlatform();
    for (cases) |case| {
        errdefer std.debug.print("{s} after {d} ms\n", .{ case.display, case.after_ms });
        const page: *Fixture = try .start();
        defer page.stop();
        try page.run(script);
        var room: [64]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&room, "rule('{s}'); text('first'); listen();", .{case.display}));
        try page.untilAsked();
        if (case.after_ms != 0) try page.pass(case.after_ms);
        try page.expectSays(next, "fontOf('first')");
        try page.expectSays("loading", "face.status");
        page.server.release("/font");
        try page.until("face.status !== 'loading' && told.length === 1");
        try page.expectSays(case.font, "fontOf('first')");
        // What comes later has the same, and what a script is told is what the texts have.
        try page.run("text('second'); first.textContent += 'x'; first.textContent = 'xx'; const more = document.createElement('style'); more.textContent = '@font-face { font-family: other; src: url(/none) }'; document.head.prepend(more);");
        try page.turn();
        try page.expectSays(case.font, "fontOf('second')");
        try page.expectSays(case.font, "fontOf('first')");
        try page.expectSays(if (case.font.ptr == own.ptr) "loaded loaded true" else "error NetworkError false", "face.status + ' ' + told + ' ' + document.fonts.check('50px page')");
    }
}

test "font-display: a font that comes too late is for no text of the page, and one that comes in time is" {
    try helpers.onFreshThread(each);
}

/// A script that waits for its font before any text has it gets it, however long that takes: the periods begin with the first text that needs the face.
fn byScript() !void {
    try testingPlatform();
    const page: *Fixture = try .start();
    defer page.stop();
    try page.run(script);
    try page.run("rule('optional'); document.fonts.load('50px page').then(() => { text('first'); told.push('set'); });");
    try page.untilAsked();
    try page.pass(5_000);
    page.server.release("/font");
    try page.until("told.length === 1");
    try page.expectSays("own loaded", "fontOf('first') + ' ' + face.status");
}

test "font-display: a font that a script loads before a text needs it is there for the text" {
    try helpers.onFreshThread(byScript);
}

/// The text that needs the face while a script has it loaded begins its periods.
fn byScriptAndText() !void {
    try testingPlatform();
    const page: *Fixture = try .start();
    defer page.stop();
    try page.run(script);
    try page.run("rule('optional'); face.load().catch(() => 0);");
    try page.untilAsked();
    try page.pass(5_000);
    // (The frame that finds it.)
    try page.run("text('first');");
    try page.pass(20);
    try page.pass(99);
    // Another value counts from the same moment.
    try page.run("face.display = 'fallback';");
    try page.pass(1);
    try page.run("face.display = 'optional'; text('second');");
    page.server.release("/font");
    try page.until("face.status !== 'loading'");
    try page.expectSays("next next error", "fontOf('first') + ' ' + fontOf('second') + ' ' + face.status");
}

test "font-display: the periods begin with the first text, whoever loads the font, and another value counts from there" {
    try helpers.onFreshThread(byScriptAndText);
}

/// The value may change back before the file is there.
fn changedBack() !void {
    try testingPlatform();
    const page: *Fixture = try .start();
    defer page.stop();
    try page.run(script);
    try page.run("rule('optional'); text('first');");
    try page.untilAsked();
    try page.pass(500);
    try page.run("face.display = 'swap';");
    page.server.release("/font");
    try page.until("face.status !== 'loading'");
    try page.expectSays("own loaded", "fontOf('first') + ' ' + face.status");
}

test "font-display: a face that was too late is not for a value that waits longer" {
    try helpers.onFreshThread(changedBack);
}

/// Of two faces of a family the one that is too late leaves its letters to the other (5.2 step 3).
fn otherFace() !void {
    try testingPlatform();
    const page: *Fixture = try .start();
    defer page.stop();
    try page.run(script);
    var room: std.ArrayList(u8) = .empty;
    defer room.deinit(testing.allocator);
    const encoder = std.base64.standard.Encoder;
    const base64 = try testing.allocator.alloc(u8, encoder.calcSize(page.font.len));
    defer testing.allocator.free(base64);
    try room.print(testing.allocator, "rules.textContent = '@font-face {{ font-family: page; font-weight: 700; src: url(data:font/ttf;base64,{s}) }} @font-face {{ font-family: page; font-weight: 400; font-display: optional; src: url(/font) }}'; text('first'); text('bold'); bold.style.fontWeight = 700; globalThis.face = [...document.fonts][1];", .{encoder.encode(base64, page.font)});
    try page.run(room.items);
    try page.untilAsked();
    try page.until("fontOf('bold') === 'own'");
    try page.expectSays(next, "fontOf('first')");
    try page.pass(100);
    try page.expectSays("own loading", "fontOf('first') + ' ' + face.status");
}

test "font-display: a face that is too late leaves its letters to another one of its family" {
    try helpers.onFreshThread(otherFace);
}

/// The text "ax" on a page, red and with a blue line under it, that waits for a face: what is seen of it, and when.
const Look = struct {
    what: []const u8,
    /// Of the face, and the families of the text.
    rule: []const u8,
    families: []const u8 = "page, monospace",
    /// How long the text waits in vain, and what is seen then: of its two letters, "a" and "x".
    seen: []const struct { u64, []const u8 },
};

/// The letters of the font that is waited for are not drawn, and the line under them is: Chrome 160 and Safari 27.3. (Chrome 160 and Firefox 162 leave out the letters that another face of the text's
/// has, too: they are there, and Safari shows them.) `auto` is as `block` is in Firefox and in Safari; Chrome shows the next font 2 s after the page began.
const looks = [_]Look{
    .{ .what = "block", .rule = "font-display: block", .seen = &.{ .{ 0, "" }, .{ 2_999, "" }, .{ 1, "ax" }, .{ 60_000, "ax" } } },
    .{ .what = "auto", .rule = "", .seen = &.{ .{ 0, "" }, .{ 2_999, "" }, .{ 1, "ax" } } },
    .{ .what = "swap", .rule = "font-display: swap", .seen = &.{ .{ 0, "ax" }, .{ 100, "ax" } } },
    .{ .what = "fallback", .rule = "font-display: fallback", .seen = &.{ .{ 0, "" }, .{ 99, "" }, .{ 1, "ax" }, .{ 5_000, "ax" } } },
    .{ .what = "optional", .rule = "font-display: optional", .seen = &.{ .{ 0, "" }, .{ 99, "" }, .{ 1, "ax" } } },
    .{ .what = "a face for one of the letters", .rule = "unicode-range: U+78", .seen = &.{ .{ 0, "a" }, .{ 3_000, "ax" } } },
    .{ .what = "a font of the machine's goes before it", .rule = "", .families = "monospace, page", .seen = &.{} },
    .{ .what = "a name that nobody has goes before it", .rule = "", .families = "nobody, page", .seen = &.{ .{ 0, "" }, .{ 3_000, "ax" } } },
};

/// Which of the letters are seen, and whether the line is.
fn seenOf(page: *Fixture, buffer: *[2]u8) ![]const u8 {
    const width = 300;
    const window = page.browser.traversableWindow(page.browser.hostTraversableId() orelse return error.NoPage) orelse return error.NoPage;
    const area: platform.Rect = .{ .width = width, .height = 100 };
    var picture = (try html.page_picture.of(try interfaces.Window.get_document(window), area, testing.allocator)) orelse return error.NoPicture;
    defer picture.deinit();
    const pixels = try html.page_picture.pixels(&picture, area, 1, .white, testing.allocator);
    defer testing.allocator.free(pixels);
    var red: [2]usize = @splat(0);
    var blue: usize = 0;
    for (0..area.height) |y| for (0..width) |x| {
        const at = pixels[(y * width + x) * 4 ..][0..4];
        if (at[0] > 200 and at[1] < 60 and at[2] < 60) red[if (x < 100) 0 else 1] += 1;
        if (at[0] < 60 and at[1] < 60 and at[2] > 200) blue += 1;
    };
    try testing.expect(blue != 0);
    var len: usize = 0;
    for (red, "ax") |count, letter| if (count != 0) {
        buffer[len] = letter;
        len += 1;
    };
    return buffer[0..len];
}

fn eachLook() !void {
    try testingPlatform();
    for (looks) |look| {
        errdefer std.debug.print("{s}\n", .{look.what});
        const page: *Fixture = try .start();
        defer page.stop();
        var room: [1024]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&room,
            \\document.body.style.margin = 0; rules.textContent = '@font-face {{ font-family: page; src: url(/font); {s} }}'; globalThis.face = [...document.fonts][0];
            \\document.body.innerHTML = '<div style="position: absolute; left: 0; top: 0; font: 60px/80px {s}; letter-spacing: 80px; color: #f00; text-decoration: underline #00f">ax</div>';
        , .{ look.rule, look.families }));
        var letters: [2]u8 = undefined;
        if (look.seen.len == 0) {
            // (Its face is asked for all the same: which letters the machine's font has, only the layout knows.)
            try page.turn();
            try testing.expectEqualStrings("ax", try seenOf(page, &letters));
            continue;
        }
        try page.untilAsked();
        for (look.seen) |moment| {
            errdefer std.debug.print("after {d} ms more\n", .{moment[0]});
            if (moment[0] != 0) try page.pass(moment[0]);
            try testing.expectEqualStrings(moment[1], try seenOf(page, &letters));
        }
        page.server.release("/font");
        try page.until("face.status !== 'loading'");
        try testing.expectEqualStrings("ax", try seenOf(page, &letters));
    }
}

test "font-display: the letters that wait for a font in its block period have their room and are not seen" {
    try helpers.onFreshThread(eachLook);
}
