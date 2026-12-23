//! A size read of a box - offsetWidth, offsetHeight, clientTop, clientLeft,
//! clientWidth, clientHeight - asks the renderer for the box's sizes alone
//! (protocol 6.9 boxSize; GitHub #585): the same answer as the whole box
//! metrics give (layoutBox), with no position, offsetParent or scroll
//! extent built. These tests compare the two reads over every element of
//! pages that hold each kind of box, in both modes, and pin that a loop of
//! size reads builds no metrics.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const html = @import("html");
const dom = @import("dom");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const platform = @import("platform");
const loop_settle = @import("loop_settle.zig");
const Browser = browser_mod.Browser;

const Page = struct {
    browser: *Browser,

    fn open(markup: []const u8) !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigate("about:blank", .window);
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML(markup, .{ .base_url = "http://bst598.test/sizes.html" });
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn document(self: Page) *runtime.Instance {
        return self.browser.current_context.?.document_instance.?;
    }

    fn expectEval(self: Page, source: []const u8, expected: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoPage;
        const got = try context.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(got);
        if (!std.mem.eql(u8, got, expected)) std.debug.print("{s}\n  expected: {s}\n  got:      {s}\n", .{ source, expected, got });
        try testing.expectEqualStrings(expected, got);
    }

    fn bp(self: Page) !*platform.BrowserPlatform {
        const realm = self.browser.getRealm() orelse return error.NoRealm;
        return html.platform_state.of(realm) orelse error.NoBrowserPlatform;
    }
};

/// boxSize against layoutBox for `element`: the same box or none, the same
/// offset size and client rect.
fn expectSameSizes(element: *runtime.Instance, what: []const u8) !void {
    const full = html.layout_reads.layoutBox(element);
    const size = html.layout_reads.boxSize(element);
    if ((full == null) != (size == null)) {
        std.debug.print("{s}: layoutBox {s}, boxSize {s}\n", .{ what, if (full == null) "none" else "a box", if (size == null) "none" else "a box" });
        return error.TestExpectedEqual;
    }
    const f = full orelse return;
    const s = size.?;
    if (f.offset.width != s.offset.width or f.offset.height != s.offset.height or !std.meta.eql(f.client, s.client)) {
        std.debug.print("{s}: layoutBox offset {d}x{d} client {any}; boxSize offset {d}x{d} client {any}\n", .{ what, f.offset.width, f.offset.height, f.client, s.offset.width, s.offset.height, s.client });
        return error.TestExpectedEqual;
    }
}

/// Every element of `markup`'s document, by id, and its root and body.
fn compareAll(markup: []const u8, ids: []const []const u8) !void {
    const page = try Page.open(markup);
    defer page.close();
    const document = page.document();
    if (try interfaces.Document.get_documentElement(document)) |root| try expectSameSizes(root, "the root");
    if (try interfaces.Document.get_body(document)) |body| try expectSameSizes(body, "the body");
    for (ids) |id| {
        const element = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(id))) orelse return error.NoElement;
        try expectSameSizes(element, id);
    }
}

const kinds_body =
    \\<body style="margin: 3px; border: 2px solid; padding: 4px">
    \\<div id=block style="width: 120px; height: 30px; border: 1px solid; border-left-width: 5px; padding: 2px 7px">block</div>
    \\<p id=para>text with an <span id=inline style="border: 3px solid; padding: 1px">inline box</span> and <b id=bold>bold</b> words that wrap over several lines in a narrow box</p>
    \\<span id=atomic style="display: inline-block; width: 40px; height: 12px; border: 2px dotted">x</span>
    \\<table id=table style="border: 1px solid"><tr><td id=cell style="padding: 3px; border: 2px solid">c</td><th id=head>h</th></tr></table>
    \\<div id=scroller style="overflow: auto; width: 50px; height: 20px; border: 4px solid"><div id=tall style="height: 200px; width: 300px">t</div></div>
    \\<div id=abs style="position: absolute; left: 10px; top: 20px; width: 33px; height: 11px; border: 1px solid">a</div>
    \\<div id=fixed style="position: fixed; right: 0; bottom: 0; width: 21px; height: 9px">f</div>
    \\<img id=image width=30 height=15 style="border: 2px solid">
    \\<input id=field value=v style="border-width: 3px">
    \\<button id=button>b</button>
    \\<div id=hidden style="display: none">h</div>
    \\<div id=contents style="display: contents"><span id=inner>i</span></div>
    \\<br id=break>
    \\</body>
;
const kinds_ids = [_][]const u8{ "block", "para", "inline", "bold", "atomic", "table", "cell", "head", "scroller", "tall", "abs", "fixed", "image", "field", "button", "hidden", "contents", "inner", "break" };

test "bst598: boxSize answers what layoutBox answers for each kind of box, in no-quirks mode" {
    try compareAll("<!doctype html><html style=\"border: 1px solid\">" ++ kinds_body ++ "</html>", &kinds_ids);
}

test "bst598: boxSize answers what layoutBox answers for each kind of box, in quirks mode (the body's client box is the viewport's)" {
    try compareAll("<html style=\"border: 1px solid\">" ++ kinds_body ++ "</html>", &kinds_ids);
}

// Each number is Chrome 160's of the same page.
const images =
    \\<!doctype html><style>body { margin: 0; width: 400px }</style>
    \\<img id=padded style="width:50px;height:20px;padding:10px;border:5px solid">
    \\<img id=attributes width=30 height=10 style="padding:3px">
    \\<img id=border-box style="box-sizing:border-box;width:50px;height:40px;padding:4px 6px;border:2px solid">
    \\<img id=bare width=30 height=10>
    \\<img id=percent style="width:100px;height:50px;padding:10%">
    \\<img id=hidden style="display:none;width:7px" width=9 height=8>
    \\<script>const sizes = (id) => { const e = document.getElementById(id); return [e.width, e.height, e.offsetWidth, e.clientWidth].join(); };</script>
;

test "bst598: an image's width and height are its content box's, with padding, a border and box-sizing: border-box (GitHub #875)" {
    const page = try Page.open(images);
    defer page.close();
    try page.expectEval("sizes('padded')", "50,20,80,70");
    try page.expectEval("sizes('attributes')", "30,10,36,36");
    try page.expectEval("sizes('border-box')", "34,28,50,46");
    try page.expectEval("sizes('bare')", "30,10,30,30");
    try page.expectEval("sizes('percent')", "100,50,180,180");
    // Not rendered: the attributes'.
    try page.expectEval("sizes('hidden')", "9,8,0,0");
    try page.expectEval("padded.style.padding = '1px'; sizes('padded')", "50,20,62,52");
    try page.expectEval("attributes.style.padding = '0'; sizes('attributes')", "30,10,30,30");
}

test "bst598: a ResizeObserver's content box is the renderer's, a padding in per cent taken off (GitHub #875)" {
    const page = try Page.open(
        \\<!doctype html><style>body { margin: 0 } div { height: 20px; border: 1px solid }</style>
        \\<section style="width:200px"><div id=percent style="width:50px;padding:10%"></div><div id=sides style="width:50px;padding:1px 2px 3px 4px"></div><span id=line style="padding:2px;border:1px solid">inline</span></section>
        \\<script>
        \\globalThis.seen = {};
        \\new ResizeObserver((entries) => { for (const e of entries) { const r = e.contentRect, c = e.contentBoxSize[0], b = e.borderBoxSize[0];
        \\  seen[e.target.id] = [r.x, r.y, r.width, r.height, c.inlineSize, c.blockSize, b.inlineSize, b.blockSize].join(); } }).observe(percent);
        \\for (const e of [sides, line]) new ResizeObserver((entries) => { const r = entries[0].contentRect; seen[e.id] = [r.x, r.y, r.width, r.height].join(); }).observe(e);
        \\</script>
    );
    defer page.close();
    try loop_settle.settle(page.browser);
    try page.expectEval("seen.percent", "20,20,50,20,50,20,92,62");
    try page.expectEval("seen.sides", "4,1,50,20");
    try page.expectEval("seen.line", "0,0,0,0");
}

test "bst598: a loop of size reads asks for the box's sizes alone and builds no box metrics" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try Page.open("<!doctype html><body style='margin:0'><div id=b style='width:100px;height:10px;border:2px solid'></div><script>globalThis.b = document.getElementById('b');</script>");
    defer page.close();
    const bp = try page.bp();
    try page.expectEval("String(b.offsetWidth)", "104");
    const metrics = platform.adapter.layoutMetricsReads(bp);
    const sizes = platform.adapter.layoutSizeReads(bp);
    try page.expectEval("let k = 0; for (let i = 0; i < 50; i++) k += b.offsetWidth + b.offsetHeight + b.clientWidth + b.clientHeight + b.clientTop + b.clientLeft; String(k)", "11600");
    try testing.expectEqual(metrics, platform.adapter.layoutMetricsReads(bp));
    try testing.expectEqual(sizes + 300, platform.adapter.layoutSizeReads(bp));
    // A position read still builds them.
    try page.expectEval("String(b.offsetTop)", "0");
    try testing.expectEqual(metrics + 1, platform.adapter.layoutMetricsReads(bp));
}
