//! Lane bst598 (GitHub #1121): what a change costs the layout of a page of web components.
//!
//! A slot has no box (`display: contents`): what it shows has its boxes in the level around it. A change of a slot's style was taken for one
//! of that level, whatever changed, so a theme whose colour every component reads had the level around each slot generated again and laid
//! out, for a colour that no box reads. And each time a box was marked to be laid out again the whole list of the marked ones was read to see
//! whether it is there: with thousands of components that was a fifth of the change.
//!
//! Held here, by the layout's own counts (Debug builds compare each incremental layout with a whole one, so a box that is not laid out and
//! should have been fails the test too): a colour lays nothing out, in slots and out of them; what a box reads does, through a slot; and to
//! mark a box looks at no other.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const html = @import("html");
const platform = @import("platform");
const Browser = browser_mod.Browser;

fn expectAnswer(browser: *Browser, script: []const u8, want: []const u8) !void {
    const ctx = browser.current_context orelse return error.NoContext;
    const got = try ctx.evaluateScriptToString(script, testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

const Counts = struct {
    layouts: u64,
    visits: u64,
    marks: u64,
    marked_read: u64,

    fn of(browser: *Browser) !Counts {
        const bp = html.platform_state.of(browser.getRealm() orelse return error.NoRealm) orelse return error.NoBrowserPlatform;
        const rechecks = platform.adapter.layoutStyleRechecks(bp);
        return .{ .layouts = platform.adapter.layoutBoxLayouts(bp), .visits = platform.adapter.layoutVisits(bp), .marks = rechecks.marks, .marked_read = rechecks.marked_read };
    }

    fn since(self: Counts, before: Counts) Counts {
        return .{ .layouts = self.layouts - before.layouts, .visits = self.visits - before.visits, .marks = self.marks - before.marks, .marked_read = self.marked_read - before.marked_read };
    }
};

/// 60 rows of three components, each with a slot that shows a text and an element, in a box that is as wide as its contents.
const page =
    \\<!doctype html><style>body { margin: 0; font: 14px sans-serif } b { font-weight: normal }</style><body><div id="host"></div><script>
    \\const host = document.getElementById('host'), root = document.documentElement;
    \\customElements.define('x-c', class extends HTMLElement { constructor() { super(); this.attachShadow({ mode: 'open' }).innerHTML =
    \\  '<style>:host { display: inline-block; color: var(--ink, black) } p { margin: 1px } slot { font-size: var(--size, 14px); letter-spacing: var(--space, 0px) } slot.off { display: none }</style><p><slot></slot></p>'; } });
    \\host.innerHTML = '<div>' + '<x-c>text <b>and more</b></x-c>'.repeat(3) + '</div>';
    \\for (let i = 1; i < 60; i++) host.append(host.firstChild.cloneNode(true));
    \\globalThis.set = (name, value) => { root.style.setProperty(name, value); return host.offsetHeight; };
    \\globalThis.slot = (i) => host.children[i].children[1].shadowRoot.querySelector('slot');
    \\</script>
;

fn open() !*Browser {
    const browser = try Browser.init(testing.allocator, .{});
    errdefer browser.deinit();
    try browser.current_context.?.loadHTML(page, .{ .base_url = "https://bst598.test/" });
    try expectAnswer(browser, "String(set('--ink', 'red') > 0)", "true");
    return browser;
}

test "a colour that the slots of a page have from its root lays nothing out" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    const before = try Counts.of(browser);
    try expectAnswer(browser, "for (let i = 0; i < 5; i++) set('--ink', `rgb(${i}, 0, 0)`); 'ok'", "ok");
    const cost = (try Counts.of(browser)).since(before);
    if (cost.layouts != 0 or cost.visits != 0) std.debug.print("five changes of a colour: {d} boxes laid out, {d} nodes read for boxes\n", .{ cost.layouts, cost.visits });
    try testing.expectEqual(@as(u64, 0), cost.layouts);
    try testing.expectEqual(@as(u64, 0), cost.visits);
}

test "what a box reads reaches the boxes of a slot's contents, and a slot that shows nothing any more has none" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    try expectAnswer(browser,
        \\(() => {
        \\  const c = host.children[7].children[1], width = () => c.offsetWidth, first = width(), height = host.offsetHeight, said = [];
        \\  set('--size', '28px'); said.push(width() > first, host.offsetHeight > height); set('--size', '14px'); said.push(width() === first, host.offsetHeight === height);
        \\  set('--space', '3px'); said.push(width() > first); set('--space', '0px'); said.push(width() === first);
        \\  slot(7).className = 'off'; said.push(width() < first); set('--ink', 'blue'); said.push(width() < first); slot(7).className = ''; said.push(width() === first);
        \\  slot(7).style.fontSize = '30px'; said.push(width() > first); slot(7).style.color = 'green'; said.push(width() > first); slot(7).style.fontSize = ''; said.push(width() === first);
        \\  return said.every((it) => it === true) ? 'ok' : said.join();
        \\})()
    , "ok");
}

// What is told of a child with no box asks the slot above it what it shows, and the slot's own report may come after that: it still finds that
// the slot is another one than its level was made with.
test "a slot that comes to show nothing, or something, is taken so whether a child of it is told of before or after it" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    try expectAnswer(browser,
        \\(() => {
        \\  const c = host.children[7].children[1], width = () => c.offsetWidth, first = width(), child = document.createElement('i'), said = [];
        \\  child.textContent = 'and more'; child.style.display = 'none'; c.append(child); said.push(width() === first);
        \\  child.style.display = 'inline'; slot(7).className = 'off'; said.push(width() < first);
        \\  child.style.display = 'none'; slot(7).className = ''; said.push(width() === first);
        \\  slot(7).className = 'off'; child.style.display = 'inline'; said.push(width() < first);
        \\  slot(7).className = ''; child.style.color = 'red'; said.push(width() > first);
        \\  child.style.display = 'contents'; slot(7).className = 'off'; said.push(width() < first);
        \\  child.style.display = 'none'; slot(7).style.color = 'red'; slot(7).className = ''; said.push(width() === first);
        \\  return said.every((it) => it === true) ? 'ok' : said.join();
        \\})()
    , "ok");
}

test "to mark a box that is to be laid out again looks at none of the others" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    const before = try Counts.of(browser);
    try expectAnswer(browser, "for (let i = 0; i < 5; i++) set('--size', (15 + i) + 'px'); 'ok'", "ok");
    const cost = (try Counts.of(browser)).since(before);
    try testing.expect(cost.marks >= 180);
    if (cost.marked_read > cost.marks) std.debug.print("{d} marks read {d} boxes that were marked\n", .{ cost.marks, cost.marked_read });
    try testing.expect(cost.marked_read <= cost.marks);
}
