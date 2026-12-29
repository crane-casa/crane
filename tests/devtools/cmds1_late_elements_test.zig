//! A client's own world (Page.createIsolatedWorld) and the elements that a removed frame has made (GitHub #2215).
//!
//! A page makes an element with a frame's document or its `Image()`, puts it into its own document and removes the frame, as scripts do to
//! get at functions that nobody has changed. The page found the element and its user saw it; Playwright's and Puppeteer's selectors, which
//! run in a world of their own, got undefined for it. What such a world had of a frame before it went threw "Illegal invocation" after.
//!
//! Chrome 160 says of each line here what these tests ask for (wpt-results/lanes/cmds1/t42-late/evidence/lateworld-chrome.txt).

const std = @import("std");
const testing = std.testing;
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const pages = [_]events.Page{
    .{ "/page", "<!doctype html><title>page</title><body><iframe id=other src=/other></iframe>" ++
        "<script>const add = () => { const f = document.createElement('iframe'); document.body.append(f); return f; }; const put = (e) => { e.id = 'late'; document.body.append(e); };</script>", "" },
    .{ "/other", "<!doctype html><p>one</p>", "" },
    .{ "/next", "<!doctype html><p>next</p>", "" },
};

const Stage = struct {
    page: Tab,
    world: i64,

    fn open(fx: *events.Fixture) !Stage {
        const page: Tab = .first(fx);
        try page.go("/page");
        return .{ .page = page, .world = try worldOf(page, page.target) };
    }

    /// The client's world in frame `frame`.
    fn worldOf(page: Tab, frame: []const u8) !i64 {
        return cdp.at(try page.ok("Page.createIsolatedWorld", .{ .frameId = frame, .worldName = "client" }), "executionContextId").?.integer;
    }

    fn collect(self: Stage) !void {
        for (0..2) |_| {
            _ = try self.page.ok("HeapProfiler.collectGarbage", .{});
            try self.page.run("0");
        }
    }

    /// The client's world says `answer`.
    fn says(self: Stage, answer: []const u8, expression: []const u8) !void {
        errdefer std.debug.print("in the client's world: {s}\n", .{expression});
        try testing.expectEqualStrings(answer, try self.page.saysIn(self.world, expression));
    }

    fn run(self: Stage, script: []const u8) !void {
        return self.page.runIn(self.world, script);
    }
};

test "a client's world finds an element that a removed frame has made, however it made it" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    for ([_][2][]const u8{
        .{ "HTMLElement", "const f = add(), d = f.contentDocument, e = d.createElement('i'); f.remove(); put(e);" },
        .{ "HTMLElement", "const f = add(), d = f.contentDocument; f.remove(); put(d.createElement('i'));" },
        .{ "HTMLImageElement", "const f = add(), I = f.contentWindow.Image; f.remove(); put(new I());" },
        .{ "HTMLElement", "const f = add(), d = f.contentDocument, e = d.createElement('i'); f.remove(); put(e.cloneNode());" },
    }) |make| {
        errdefer std.debug.print("{s}\n", .{make[1]});
        const stage: Stage = try .open(&fx);
        try stage.page.run(try stage.page.format("{{ {s} }}", .{make[1]}));
        const element = try stage.page.format("[object {s}]", .{make[0]});
        const found = "(() => { const e = document.getElementById('late'); return e === document.body.lastChild && e === document.querySelector('#late') && e === document.querySelectorAll('#late')[0] ? String(e) : 'not one object: ' + e; })()";
        try stage.page.expect(element, found);
        try stage.says(element, found);
        try stage.run("document.getElementById('late').mark = 7");
        try stage.collect();
        try stage.says("7", "document.getElementById('late').mark");
        try stage.page.expect("undefined", "document.getElementById('late').mark");
        // As a client reaches it by its number (Playwright's locators, DOM.resolveNode).
        const root = cdp.at(try stage.page.ok("DOM.getDocument", .{}), "root.nodeId").?.integer;
        const node = cdp.at(try stage.page.ok("DOM.querySelector", .{ .nodeId = root, .selector = "#late" }), "nodeId").?.integer;
        const object = cdp.stringAt(try stage.page.ok("DOM.resolveNode", .{ .nodeId = node, .executionContextId = stage.world }), "object.objectId").?;
        const answer = try stage.page.ok("Runtime.callFunctionOn", .{ .objectId = object, .functionDeclaration = "function () { return this === document.getElementById('late') ? String(this.mark) : 'another object'; }", .returnByValue = true });
        try testing.expectEqualStrings("7", cdp.stringAt(answer, "result.value").?);
    }
}

test "a client's world finds an element that a removed frame has parsed, when nothing of the frame is kept" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const stage: Stage = try .open(&fx);
    try stage.page.run("{ const f = add(); f.contentDocument.body.innerHTML = '<div id=outer><b id=late>x</b></div>'; document.body.append(f.contentDocument.getElementById('outer')); f.remove(); }");
    try stage.collect();
    try stage.says("[object HTMLElement] outer", "(() => { const e = document.getElementById('late'); e.mark = 7; return e + ' ' + e.parentNode.id; })()");
    try stage.collect();
    try stage.says("7", "document.getElementById('late').mark");
}

test "what a client's world has of a frame goes on after the frame was removed" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const stage: Stage = try .open(&fx);
    try stage.page.run("{ const f = add(); f.id = 'mine'; put(f.contentDocument.createElement('i')); }");
    // The client's own script removes it, and goes on.
    try stage.run(
        \\globalThis.held = document.getElementById('late'); held.mark = 5; globalThis.heard = 0; held.addEventListener('click', () => heard++);
        \\{ const f = document.getElementById('mine'); globalThis.w = f.contentWindow; globalThis.d = f.contentDocument; d.mark = 6; f.remove(); }
        \\if (held !== document.getElementById('late') || held.mark !== 5 || d.body.localName !== 'body' || !w.closed || w.document !== d) throw new Error('not the same');
    );
    for (0..2) |_| {
        try stage.says("true 5 i body6 true true", "[held === document.getElementById('late'), held.mark, held.localName, d.body.localName + d.mark, w.closed, w.document === d].join(' ')");
        try stage.collect();
    }
    try stage.page.run("document.getElementById('late').click()");
    try stage.says("1", "heard");
    try stage.run("document.getElementById('late').addEventListener('click', () => heard += 10)");
    try stage.page.run("document.getElementById('late').click()");
    try stage.says("12", "heard");
    // Only the document that it is in holds the element.
    try stage.run("delete globalThis.held; delete globalThis.d; delete globalThis.w");
    try stage.collect();
    try stage.says("5", "document.getElementById('late').mark");
}

test "what a client's world has put on such an element stays when the frame that it asked from goes elsewhere" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const page: Tab = .first(&fx);
    try page.go("/page");
    const other = cdp.stringAt(cdp.at(try page.ok("Page.getFrameTree", .{}), "frameTree.childFrames").?.array.items[0], "frame.id").?;
    var stage: Stage = .{ .page = page, .world = try Stage.worldOf(page, other) };
    try page.run("{ const f = add(), e = f.contentDocument.createElement('i'); f.remove(); put(e); }");
    try stage.run("parent.document.getElementById('late').mark = 9");
    try stage.collect();
    try stage.says("9", "parent.document.getElementById('late').mark");
    try page.expect("next", "new Promise((r) => { const f = document.getElementById('other'); f.onload = () => r(f.contentDocument.body.textContent); f.src = '/next'; })");
    stage.world = try Stage.worldOf(page, other);
    try stage.collect();
    try stage.says("next 9", "document.body.textContent + ' ' + parent.document.getElementById('late').mark");
}

test "what a client's script in a frame listens to is not called any more when the frame is gone, and what its script in the page does is" {
    var fx: events.Fixture = .{};
    try fx.start(.{}, &pages);
    defer fx.stop();
    const stage: Stage = try .open(&fx);
    const frames = cdp.at(try stage.page.ok("Page.getFrameTree", .{}), "frameTree.childFrames").?.array.items;
    const in_frame: Stage = .{ .page = stage.page, .world = try Stage.worldOf(stage.page, cdp.stringAt(frames[0], "frame.id").?) };
    try stage.page.run("globalThis.other = document.getElementById('other'); { const e = other.contentDocument.createElement('i'); e.id = 'late'; other.contentDocument.body.append(e); }");
    try in_frame.run("document.getElementById('late').addEventListener('it', () => { parent.document.title += ' frame'; })");
    try stage.page.run("document.title = 'heard:'; document.body.append(other.contentDocument.getElementById('late'))");
    try stage.run("document.getElementById('late').addEventListener('it', () => { document.title += ' page'; })");
    const say = "document.getElementById('late').dispatchEvent(new Event('it'))";
    try stage.page.run(say);
    try stage.page.expect("heard: frame page", "document.title");
    try stage.page.run("other.remove()");
    try stage.page.run(say);
    try stage.page.expect("heard: frame page page", "document.title");
}
