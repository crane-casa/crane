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
