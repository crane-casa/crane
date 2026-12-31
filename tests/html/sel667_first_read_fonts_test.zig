//! The first box that a script asks for, on a page with fonts of its own (GitHub #2256). The faces that the sheets say are the page's by then, so none of an installed family of the same name is measured;
//! those that the text needs are asked for before the script goes on; and one that can be had with no wait is there: its file came with the page before and may be kept, a `preload` has brought it, or
//! its address is its data. Crane had looked for fonts in its frames alone, so the first read was made as if the page had no fonts, and it was chance whether a frame came before it.
//!
//! What a script is told of it: Chrome 160, Firefox 162 and Safari 27.3, each asked with these pages. The rows say where one of the three is another way.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const dom = @import("dom");
const platform = @import("platform");
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");
const http = @import("hc1_http_server.zig");

const Browser = browser_mod.Browser;

/// Each letter of the page's font is as wide as it is high: "xx" is 100px wide at 50px, and in no installed font.
const script =
    \\globalThis.rule = (family, url) => document.head.appendChild(document.createElement('style')).textContent = `@font-face { font-family: "${family}"; src: url(${url}) }`;
    \\globalThis.text = (family, letters = 'xx') => { const s = document.body.appendChild(document.createElement('span')); s.style.cssText = `font: 50px/1 "${family}"; position: absolute`; s.textContent = letters; return s; };
    \\globalThis.widthOf = (e) => Math.round(e.getBoundingClientRect().width * 10) / 10;
    \\globalThis.face = () => [...document.fonts][0];
    \\globalThis.told = []; globalThis.listen = () => { for (const n of ['loadingdone', 'loadingerror']) document.fonts.addEventListener(n, (e) => told.push(n + ' ' + e.fontfaces.length)); face().loaded.then(() => told.push('loaded')); };
;

/// Lines whose end is an arrow, in a font of its own. What the fonts are is said when the page has loaded.
const ends = "<style>@font-face { font-family: ends; src: url(/arrow); unicode-range: U+2192 } div { font: 20px ends, monospace; overflow: hidden; white-space: nowrap; text-overflow: '\\2192' }</style>" ++
    "<script>addEventListener('load', () => { globalThis.atLoad = [...document.fonts].map((f) => f.status) + ' ' + document.fonts.status; })</script>";

const Fixture = struct {
    server: *http.Server,
    browser: *Browser,
    font: []const u8,
    routes: [12]http.Route,
    proxy: [64]u8 = undefined,

    fn start() !*Fixture {
        const self = try testing.allocator.create(Fixture);
        errdefer testing.allocator.destroy(self);
        self.font = try std.Io.Dir.cwd().readFileAlloc(testing.io, "tests/wpt/fonts/Ahem.ttf", testing.allocator, .limited(1 << 20));
        errdefer testing.allocator.free(self.font);
        const markup = "<!doctype html><p>a page";
        self.routes = .{
            .{ .path = "/page", .content_type = "text/html", .body = markup, .cache_control = "no-store" },
            .{ .path = "/other", .content_type = "text/html", .body = markup, .cache_control = "no-store" },
            .{ .path = "/preloads", .content_type = "text/html", .body = "<!doctype html><link rel=preload as=font crossorigin href=/brought>" ++ markup[15..], .cache_control = "no-store" },
            // (As two sheets of a page name one font, of which one has it asked for.)
            .{ .path = "/units", .content_type = "text/html", .body = "<!DOCTYPE html>\n<title>t</title>\n<link rel=stylesheet href=/sheet>\n<style>\n@font-face { font-family: one; src: url(/font); }\n" ++
                "div { font-family: one, monospace; font-size: 20px; white-space: pre; } div.ws { word-spacing: 1ch; }\n</style>\n<body>\n  <p>Text</p>\n  <div class=ws> a</div>\n  <div>  a</div>\n</body>\n", .cache_control = "no-store" },
            .{ .path = "/sheet", .content_type = "text/css", .body = "@font-face { font-family: one; src: url(/font); }" },
            // (The font has every letter, and the page has it for one that no text of it has.)
            .{ .path = "/cut", .content_type = "text/html", .body = "<!doctype html>" ++ ends ++ "<div style='width: 60px'>a text that is longer</div>", .cache_control = "no-store" },
            .{ .path = "/whole", .content_type = "text/html", .body = "<!doctype html>" ++ ends ++ "<div>short</div>", .cache_control = "no-store" },
            .{ .path = "/arrow", .content_type = "font/ttf", .body = self.font, .cache_control = "no-store" },
            .{ .path = "/font", .content_type = "font/ttf", .body = self.font },
            // (Which no cache may keep: the document has it for the one who asks.)
            .{ .path = "/brought", .content_type = "font/ttf", .body = self.font, .cache_control = "no-store" },
            .{ .path = "/late", .content_type = "font/ttf", .body = self.font, .hold = true, .cache_control = "no-store" },
            .{ .path = "/none", .content_type = "font/ttf", .body = "none", .cache_control = "no-store" },
        };
        self.server = try http.Server.start(testing.allocator, &self.routes);
        errdefer self.server.stop();
        self.browser = try Browser.init(testing.allocator, .{
            .snapshot_path = "",
            .proxy = .{ .manual = .{ .http = try self.server.proxyUrl(&self.proxy), .no_proxy = "" } },
        });
        errdefer self.browser.deinit();
        try self.open("page");
        return self;
    }

    fn stop(self: *Fixture) void {
        self.browser.deinit();
        self.server.stop();
        testing.allocator.free(self.font);
        testing.allocator.destroy(self);
    }

    fn open(self: *Fixture, comptime path: []const u8) !void {
        try self.browser.navigate("http://first.test/" ++ path, .window);
        _ = try self.browser.runEventLoopBlocking(give_up.default_ms);
        try self.run(script);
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
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expectEqualStrings(want, got);
    }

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
};

fn isTestingPlatform() bool {
    return comptime std.mem.eql(u8, platform.name, "testing");
}

fn later() !void {
    if (!isTestingPlatform()) return error.SkipZigTest;
    const page: *Fixture = try .start();
    defer page.stop();
    // A rule that hides an installed family, whose font comes later: the text is in the font that stands in for it, as before the file is there in any later frame. (Safari has the installed one.)
    try page.expectSays("true loading loading false",
        \\rule('Arial', '/late'); globalThis.s = text('Arial', 'wwwiii'); globalThis.first = widthOf(s); listen();
        \\[first === widthOf(text('no such font', 'wwwiii')) && first !== widthOf(text('Helvetica', 'wwwiii')), face().status, document.fonts.status, document.fonts.check('50px Arial')].join(' ')
    );
    // The request is out before the next task.
    const waiting: give_up.Deadline = .default();
    while (page.server.count("/late") == 0) if (!waiting.on("the font is asked for")) return error.TimedOut;
    page.server.release();
    try page.until("told.length === 2");
    try page.expectSays("300 loaded loaded,loadingdone 1", "[widthOf(s), face().status, told].join(' ')");
}

test "the first read of a box knows the page's own faces, and asks for those that the text needs before the script goes on" {
    try helpers.onFreshThread(later);
}

fn kept() !void {
    if (!isTestingPlatform()) return error.SkipZigTest;
    const page: *Fixture = try .start();
    defer page.stop();
    try page.expectSays("false loading", "rule('own', '/font'); globalThis.s = text('own'); [widthOf(s) === 100, face().status].join(' ')");
    try page.until("face().status === 'loaded'");
    try page.open("other");
    // As Chrome and Firefox: the set is loading until its events have been told. (Safari's says "loaded".)
    try page.expectSays("100 loaded loading true ", "rule('own', '/font'); globalThis.s = text('own'); globalThis.first = widthOf(s); listen(); [first, face().status, document.fonts.status, document.fonts.check('50px own'), told].join(' ')");
    try page.until("told.length === 2");
    try page.expectSays("100 loaded loaded,loadingdone 1", "[widthOf(s), document.fonts.status, told].join(' ')");
    // Another face with the same file, and one of a list whose first font has nothing for its letters.
    try page.expectSays("100 100", "rule('again', '/font'); rule('none', '/none'); [widthOf(text('again')), widthOf(text('nobody\", \"again'))].join(' ')");
    try testing.expectEqual(1, page.server.count("/font"));
}

test "a font that the page before had, and that may be kept, is there at the first read" {
    try helpers.onFreshThread(kept);
}

fn preloaded() !void {
    if (!isTestingPlatform()) return error.SkipZigTest;
    const page: *Fixture = try .start();
    defer page.stop();
    try page.open("preloads");
    try testing.expectEqual(1, page.server.count("/brought"));
    // (Firefox has it in the next frame.)
    try page.expectSays("100 loaded", "rule('own', '/brought'); [widthOf(text('own')), face().status].join(' ')");
    try testing.expectEqual(1, page.server.count("/brought"));
}

test "a font that a preload has brought is there at the first read" {
    try helpers.onFreshThread(preloaded);
}

fn itsData() !void {
    if (!isTestingPlatform()) return error.SkipZigTest;
    const page: *Fixture = try .start();
    defer page.stop();
    const encoder = std.base64.standard.Encoder;
    const base64 = try testing.allocator.alloc(u8, encoder.calcSize(page.font.len));
    defer testing.allocator.free(base64);
    const source = try std.fmt.allocPrint(testing.allocator, "rule('own', 'data:font/ttf;base64,{s}'); listen(); [widthOf(text('own')), face().status].join(' ')", .{encoder.encode(base64, page.font)});
    defer testing.allocator.free(source);
    try page.expectSays("100 loaded", source);
    try page.until("told.length === 2");
    try page.expectSays("loaded,loadingdone 1", "String(told)");
}

test "a font whose address is its data is there at the first read" {
    try helpers.onFreshThread(itsData);
}

fn once() !void {
    if (!isTestingPlatform()) return error.SkipZigTest;
    const page: *Fixture = try .start();
    defer page.stop();
    // A face that no text needs stays unasked for, so every change may need it: a read looks at the texts that are others, and at no text twice.
    try page.run("rule('unused', '/none'); document.body.insertAdjacentHTML('beforeend', '<p>text</p>'.repeat(300)); globalThis.p = document.querySelectorAll('p'); widthOf(p[7]);");
    const document = page.browser.current_context.?.document_instance.?;
    const reads = struct {
        fn of(its: @TypeOf(document)) !usize {
            return dom.style.engine.resource_loading.selectionReadsForTest(its) orelse error.NoSelection;
        }
    };
    const whole = try reads.of(document);
    try testing.expect(whole >= 300);
    try page.run("for (let i = 0; i < 50; i++) widthOf(p[i]);");
    try testing.expectEqual(whole, try reads.of(document));
    try page.run("for (let i = 0; i < 50; i++) { p[i].textContent = 'other'; widthOf(p[i]); }");
    try testing.expect(try reads.of(document) - whole <= 200);
    try page.expectSays("unloaded", "face().status");
}

test "a read of a box looks at no text for its fonts twice" {
    try helpers.onFreshThread(once);
}

/// What a script reads that is made of a font's figures, or measured in it, and is no box: each in a face that comes with it, whose file is at hand. Ahem's letters are 0.8em high where they are small,
/// and 1em wide. The second read is behind the next box.
const measures = [_][2][]const u8{
    .{ "getComputedStyle(put('margin-left: 1ex')).marginLeft", "40px" },
    .{ "getComputedStyle(put('width: 1ch')).width", "50px" },
    .{ "getComputedStyle(put('letter-spacing: 1ex')).letterSpacing", "40px" },
    .{ "getComputedStyle(put('text-indent: 1ch')).getPropertyValue('text-indent')", "50px" },
    .{ "getComputedStyle(put('text-indent: calc(1ex + 1ch)')).textIndent", "90px" },
    .{ "String(put('margin-left: 1ex').computedStyleMap().get('margin-left'))", "40px" },
    .{ "drawn('1ex').value", "40" },
    .{ "drawn('1ch').value", "50" },
    .{ "((l) => (l.convertToSpecifiedUnits(SVGLength.SVG_LENGTHTYPE_EXS), l.valueInSpecifiedUnits))(drawn('80px'))", "2" },
    .{ "((c) => (fresh(), c.font = '50px ' + family, c.measureText('xx').width))(document.createElement('canvas').getContext('2d'))", "100" },
};

fn figures() !void {
    if (!isTestingPlatform()) return error.SkipZigTest;
    const page: *Fixture = try .start();
    defer page.stop();
    try page.expectSays("false loading", "rule('own', '/font'); globalThis.s = text('own'); [widthOf(s) === 100, face().status].join(' ')");
    try page.until("face().status === 'loaded'");
    try page.open("other");
    try page.run(
        \\globalThis.families = 0; globalThis.family = '';
        \\globalThis.fresh = () => rule(family = 'own' + ++families, '/font');
        \\globalThis.put = (style) => { fresh(); const e = document.body.appendChild(document.createElement('div')); e.style.cssText = `font-size: 50px; font-family: ${family}; ${style}`; return e; };
        \\globalThis.drawn = (value) => {
        \\  fresh();
        \\  const [svg, rect] = ['svg', 'rect'].map((name) => document.createElementNS('http://www.w3.org/2000/svg', name));
        \\  rect.style.cssText = `font-size: 50px; font-family: ${family}`;
        \\  svg.append(rect);
        \\  document.body.append(svg);
        \\  rect.setAttribute('x', value);
        \\  return rect.x.baseVal;
        \\};
    );
    var wrong: std.ArrayList(u8) = .empty;
    defer wrong.deinit(testing.allocator);
    for (measures) |row| {
        const answer = try page.page().evaluate(row[0]);
        defer testing.allocator.free(answer);
        if (!std.mem.eql(u8, answer, row[1])) try wrong.print(testing.allocator, "{s}: {s}, not {s}\n", .{ row[0], answer, row[1] });
    }
    try testing.expectEqualStrings("", wrong.items);
    // One answer for the whole of a script (web-platform-tests' SVGLength-convertToSpecifiedUnits-font-change.html).
    try page.expectSays("40 40 40", "globalThis.l = drawn('1ex'); globalThis.first = l.value; document.body.offsetWidth; [first, l.value, (text(family).offsetWidth, l.value)].join(' ')");
    // One whose file is not there is asked for, and the script has one answer too.
    try page.expectSays("true true", "rule('slow', '/late'); globalThis.e = document.body.appendChild(document.createElement('div')); e.style.cssText = 'font: 50px slow; margin-left: 1ex'; globalThis.was = getComputedStyle(e).marginLeft; document.body.offsetWidth; [was !== '40px', getComputedStyle(e).marginLeft === was].join(' ')");
    page.server.release();
    try page.until("getComputedStyle(e).marginLeft === '40px'");
}

test "a length made of a font's figures is that of a font at hand from the first read, and no script sees it change" {
    try helpers.onFreshThread(figures);
}

fn settles() !void {
    if (!isTestingPlatform()) return error.SkipZigTest;
    const page: *Fixture = try .start();
    defer page.stop();
    // The first time the font comes over the network. From then on it is at hand, and the look for fonts that has it loaded makes a length of its figures too.
    for (0..3) |_| {
        try page.browser.navigate("http://first.test/units", .window);
        // Its frames go by before a script asks: one that asks is looked at itself.
        for (0..20) |_| _ = try page.browser.runEventLoopBlocking(1);
        try page.run("globalThis.said = ''; document.fonts.ready.then((set) => { said = set.status + ' ' + [...set].map((f) => f.status); })");
        try page.until("said !== ''");
        try page.expectSays("loaded unloaded,loaded", "said");
    }
}

test "fonts: the set is ready on every visit of a page whose lengths are made of its font's figures" {
    try helpers.onFreshThread(settles);
}

fn whereCutOff() !void {
    if (!isTestingPlatform()) return error.SkipZigTest;
    const page: *Fixture = try .start();
    defer page.stop();
    // The font of what stands where a line is cut off (GitHub #2370) is the page's like that of a text: the load event waits for it, and `ready`.
    try page.open("cut");
    try page.until("globalThis.atLoad !== undefined");
    try page.expectSays("loaded", "atLoad.split(' ')[0]");
    try page.run("document.fonts.ready.then(() => { globalThis.ready = [...document.fonts].map((f) => f.status) + ''; })");
    try page.until("globalThis.ready !== undefined");
    try page.expectSays("loaded", "ready");
    try testing.expectEqual(1, page.server.count("/arrow"));
    // Nobody asks for it where no line is.
    try page.open("whole");
    try page.until("globalThis.atLoad !== undefined");
    for (0..20) |_| _ = try page.browser.runEventLoopBlocking(1);
    try page.expectSays("unloaded loaded", "[...document.fonts].map((f) => f.status) + ' ' + document.fonts.status");
    try testing.expectEqual(1, page.server.count("/arrow"));
    // Until one is, once.
    try page.run("document.querySelector('div').style.width = '20px'");
    try page.until("[...document.fonts][0].status === 'loaded'");
    try testing.expectEqual(2, page.server.count("/arrow"));
}

test "fonts: what stands where a line is cut off has its font before the page has loaded, and a page that cuts off none asks for none" {
    try helpers.onFreshThread(whereCutOff);
}
