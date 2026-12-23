//! A page that measures after each thing it does pays for a style update and a
//! layout only where one can change (GitHub #938): an attribute set to the value it
//! has is told to whoever hears of a set, and its element's own steps run - a frame
//! goes to its address again - and it moves no style and no box by itself; a text's
//! new data moves boxes and no style.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const html = @import("html");
const dom = @import("dom");
const platform = @import("platform");
const loop_settle = @import("loop_settle.zig");
const Browser = browser_mod.Browser;

/// A transition, so that a geometry read begins with an update of the style.
const markup =
    \\<!doctype html><style>
    \\.card { width: 200px; transition: opacity 0.2s } .narrow { width: 40px } [title=thin] { width: 30px }
    \\#wide { width: 90px } i { display: inline-block; font: 10px/10px monospace }
    \\</style><body><div id=a class=card title=t data-k=v><p><i>word</i></p></div>
;

const Page = struct {
    browser: *Browser,

    fn open() !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigate("about:blank", .window);
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML(markup, .{ .base_url = "https://bst598.test/" });
        const page: Page = .{ .browser = browser };
        try page.expect("globalThis.e = document.querySelector('.card'); globalThis.i = e.querySelector('i'); String(e.offsetWidth)", "200");
        return page;
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn expect(self: Page, source: []const u8, expected: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoPage;
        const got = try context.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(got);
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expectEqualStrings(expected, got);
    }

    const Work = struct { layouts: u64, updates: u64 };

    /// The layouts made so far, and the updates of the document's style.
    fn work(self: Page) !Work {
        const context = self.browser.current_context orelse return error.NoPage;
        const realm = self.browser.getRealm() orelse return error.NoRealm;
        const counts = dom.style.engine.styleUpdateCounts(context.document_instance.?) orelse return error.NoStyleState;
        var updates: u64 = 0;
        for (counts.full) |full| updates += full;
        for (counts.marked) |marked| updates += marked;
        return .{ .layouts = platform.adapter.layoutPasses(html.platform_state.of(realm) orelse return error.NoPlatform), .updates = updates };
    }
};

test "bst598 unchanged: an attribute set to the value it has moves no style and no box, and is told to who hears of a set" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try Page.open();
    defer page.close();
    try page.expect("globalThis.heard = []; globalThis.o = new MutationObserver(() => {}); o.observe(e, { attributes: true, attributeOldValue: true }); const x = new XMLSerializer(); 'ok'", "ok");
    const before = try page.work();
    // By the member of each, by name and through its Attr.
    for ([_][]const u8{
        "e.className = e.className",
        "e.id = e.id",
        "e.title = 't'",
        "e.dataset.k = 'v'",
        "e.setAttribute('class', 'card')",
        "e.setAttribute('TITLE', 't')",
        "e.setAttributeNS(null, 'title', 't')",
        "e.getAttributeNode('title').value = 't'",
        "e.classList.add('card')",
        "e.classList.value = 'card'",
    }) |write| {
        var source: [200]u8 = undefined;
        var want: [40]u8 = undefined;
        try page.expect(try std.fmt.bufPrint(&source, "{s}; e.offsetWidth + ' ' + o.takeRecords().map((r) => r.attributeName + '=' + r.oldValue)", .{write}), try std.fmt.bufPrint(&want, "200 {s}", .{
            if (std.mem.indexOf(u8, write, "class") != null) "class=card" else if (std.mem.indexOf(u8, write, ".id") != null) "id=a" else if (std.mem.indexOf(u8, write, "dataset") != null) "data-k=v" else "title=t",
        }));
    }
    const after = try page.work();
    try testing.expectEqual(before, after);
    // Another value moves both.
    try page.expect("e.className = 'card narrow'; String(e.offsetWidth)", "40");
    try page.expect("e.className = 'card'; e.title = 'thin'; String(e.offsetWidth)", "30");
    try page.expect("e.title = 't'; e.id = 'wide'; String(e.offsetWidth)", "90");
    try page.expect("e.id = 'a'; String(e.offsetWidth)", "200");
    const moved = try page.work();
    try testing.expect(moved.layouts >= after.layouts + 4 and moved.updates >= after.updates + 4);
}

test "bst598 unchanged: an element's own steps run for the value it has as for another: a frame and an image load again" {
    const page = try Page.open();
    defer page.close();
    try page.expect(
        \\globalThis.loads = {};
        \\globalThis.kinds = Object.fromEntries([
        \\  ['iframe', 'src', 'data:text/html,<p>x</p>'], ['img', 'src', 'data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7'],
        \\  ['link', 'href', 'data:text/css,p{margin:0}'], ['script', 'src', 'data:text/javascript,globalThis.ran=(globalThis.ran||0)+1'],
        \\].map(([name, attribute, value]) => {
        \\  const made = document.createElement(name);
        \\  loads[name] = 0;
        \\  if (name === 'link') made.rel = 'stylesheet';
        \\  for (const type of ['load', 'error']) made.addEventListener(type, () => { loads[name]++; });
        \\  made[attribute] = value;
        \\  document.body.append(made);
        \\  return [name, made];
        \\}));
        \\customElements.define('x-told', class extends HTMLElement {
        \\  static observedAttributes = ['title'];
        \\  attributeChangedCallback(name, old, now) { (globalThis.told ??= []).push(name + ':' + old + '>' + now); }
        \\});
        \\kinds.told = document.createElement('x-told'); kinds.told.title = 'a'; document.body.append(kinds.told);
        \\kinds.base = document.createElement('base'); kinds.base.setAttribute('href', 'dir/'); document.head.append(kinds.base);
        \\document.baseURI
    , "https://bst598.test/dir/");
    try loop_settle.settle(page.browser);
    try page.expect("JSON.stringify([loads, ran, told])", "[{\"iframe\":1,\"img\":1,\"link\":1,\"script\":1},1,[\"title:null>a\"]]");
    // A frame's src set to the same address is how a page loads the frame again.
    try page.expect(
        \\kinds.iframe.src = kinds.iframe.src; kinds.img.src = kinds.img.src; kinds.link.href = kinds.link.href; kinds.script.src = kinds.script.src;
        \\kinds.told.title = 'a'; kinds.told.setAttribute('title', 'a');
        \\history.pushState(null, '', '/other/page'); kinds.base.setAttribute('href', 'dir/');
        \\document.baseURI
    , "https://bst598.test/other/dir/");
    try loop_settle.settle(page.browser);
    // A frame's and an image's load follows a src that is set (HTML 4.8.5, 4.8.3); a
    // sheet's, an href that is changed (4.6.7.23), which this one is not, by the link's
    // own steps. The script ran already: it is not to be prepared twice.
    try page.expect("JSON.stringify([loads, ran, told])", "[{\"iframe\":2,\"img\":2,\"link\":1,\"script\":1},1,[\"title:null>a\",\"title:a>a\",\"title:a>a\"]]");
}

test "bst598 unchanged: a live list, a query and an XPath result are what they were after a value is set again" {
    const page = try Page.open();
    defer page.close();
    try page.expect(
        \\const live = document.getElementsByClassName('card'), named = document.all, found = document.evaluate('//div', document, null, XPathResult.UNORDERED_NODE_ITERATOR_TYPE, null);
        \\[live.length, document.querySelectorAll('[title=t]').length, e.matches('.card')].join(' ')
    , "1 1 true");
    try page.expect("e.className = 'card'; e.title = 't'; [live.length, document.querySelectorAll('[title=t]').length, e.matches('.card'), found.iterateNext() === e].join(' ')", "1 1 true true");
    try page.expect("e.className = 'other'; e.title = 'u'; [live.length, document.querySelectorAll('[title=t]').length, e.matches('.card')].join(' ')", "0 0 false");
}

test "bst598 unchanged: a text's new data moves its boxes and updates no style" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try Page.open();
    defer page.close();
    try page.expect("globalThis.t = i.firstChild; globalThis.was = i.offsetWidth; String(was > 0)", "true");
    const before = try page.work();
    try page.expect("t.data = 'longer word'; String(i.offsetWidth > was)", "true");
    try page.expect("t.data = 'word'; String(i.offsetWidth === was)", "true");
    try page.expect("t.appendData('s'); String(i.offsetWidth > was)", "true");
    const after = try page.work();
    try testing.expectEqual(before.updates, after.updates);
    try testing.expectEqual(before.layouts + 3, after.layouts);
}
