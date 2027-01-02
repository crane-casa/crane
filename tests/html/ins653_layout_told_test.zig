//! ins653 (GitHub #1125): a page has a layout from its first focus() on, and from then on each change of its tree was told to the layout as it
//! happened: a node put in and taken out cost a fifth more. A parent whose children the layout is to read again anyway is told of no more until
//! it has read them, as Chrome returns at the mark of a parent that is to be laid out (LayoutObject::SetChildNeedsLayout).
//!
//! - Between two reads the layout hears of a parent's first change, which it may lay out by itself (GitHub #584), and of its second, from which
//!   on it reads the whole list; of a text's data once; and of an attribute where a box was made from one of an element of that kind.
//! - What it reads it reads as it is then: wherever a node came from or went to meanwhile, in shadow trees and slots, in details, in contents that
//!   are skipped or not displayed and come to be. A Debug build compares each layout with a whole one, and asks that nothing it keeps boxes of is
//!   still held back from it.
//! - A place that an element was scrolled to ends when it leaves the document (GitHub #640), however often its parent has changed by then, and one
//!   that is scrolled makes no other change cost more.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const html = @import("html");
const platform = @import("platform");
const dom = @import("dom");
const engine = @import("engine");
const runtime = @import("runtime");
const Browser = browser_mod.Browser;

fn platformOf(browser: *Browser) !*platform.BrowserPlatform {
    return html.platform_state.of(browser.getRealm() orelse return error.NoRealm) orelse error.NoBrowserPlatform;
}

fn expectAnswer(browser: *Browser, script: []const u8, want: []const u8) !void {
    const got = try (browser.current_context orelse return error.NoContext).evaluateScriptToString(script, testing.allocator);
    defer testing.allocator.free(got);
    testing.expectEqualStrings(want, got) catch |err| {
        std.debug.print("script: {s}\n", .{script});
        return err;
    };
}

/// The layout's name of the page's document; script keeps it alive.
fn documentOf(browser: *Browser) !platform.LayoutNode {
    const held = try browser.evaluateScript("document");
    defer held.release();
    return dom.layout_source.nodeId(engine.convertToPlatformObject(browser.getRealm().?, held.borrow()) orelse return error.NotAPlatformObject);
}

const page =
    \\<!doctype html><style>body { margin: 0; font: 10px/10px sans-serif } p, li, ul { margin: 0; padding: 0; display: block } .no { display: none } #scroller { height: 20px; overflow: auto }</style>
    \\<body><div id=host></div><ul id=list></ul><div id=hidden class=no></div><div id=scroller><p style="height: 200px">tall</p></div><div id=words>words</div>
    \\<svg id=drawing width=20 height=10><rect id=rect></rect></svg><img id=picture><p id=last>last</p>
    \\<script>
    \\for (const id of ['host', 'list', 'hidden', 'scroller', 'words', 'drawing', 'rect', 'picture', 'last']) globalThis[id] = document.getElementById(id);
    \\list.innerHTML = '<li>row</li>'.repeat(20);
    \\globalThis.make = (name, text = 'x') => { const e = document.createElement(name); e.textContent = text; return e; };
    \\globalThis.text = words.firstChild; globalThis.p = make('p'); globalThis.a = make('a'); globalThis.b = make('b'); globalThis.t = new Text('t'); globalThis.li = make('li');
    \\globalThis.read = () => last.offsetTop;
    \\</script>
;

fn open() !*Browser {
    const browser = try Browser.init(testing.allocator, .{});
    errdefer browser.deinit();
    try browser.current_context.?.loadHTML(page, .{ .base_url = "https://ins653.test/" });
    // The first read lays the whole document out.
    try expectAnswer(browser, "String(read() > 200)", "true");
    return browser;
}

const Told = struct { what: []const u8, change: []const u8, most: usize };

const changes = [_]Told{
    .{ .what = "one node put in and taken out", .change = "host.append(p); p.remove();", .most = 2 },
    .{ .what = "one of its Texts", .change = "host.append(t); t.remove();", .most = 2 },
    .{ .what = "several nodes at once", .change = "host.append('Item ', b, ' of ', a, i & 63); host.replaceChildren();", .most = 2 },
    .{ .what = "a new list in place of the old one", .change = "host.innerHTML = '<p>one</p><p>two</p>';", .most = 2 },
    .{ .what = "a node put before another and replaced", .change = "list.prepend(p); p.replaceWith(li); li.remove();", .most = 2 },
    .{ .what = "two parents by turns", .change = "host.append(p); list.append(p); p.remove();", .most = 4 },
    .{ .what = "one that is not displayed", .change = "hidden.append(p); p.remove();", .most = 2 },
    .{ .what = "a text's data", .change = "text.data = 'w' + i;", .most = 1 },
    .{ .what = "the text of an element", .change = "words.textContent = 'w' + (i & 15);", .most = 3 },
    .{ .what = "an attribute that no box is made from, of an element in a drawing", .change = "rect.setAttribute('x', i & 255); rect.setAttribute('y', (i & 63) + 0.5);", .most = 0 },
    // (A rule of the browser's own sheet asks for a title, of an abbr: the element's style is asked for once.)
    .{ .what = "a title", .change = "host.title = 'title ' + i;", .most = 1 },
    .{ .what = "a name of the page's own", .change = "host.setAttribute('data-i', i); host.setAttribute('aria-label', 'n' + i);", .most = 0 },
};

test "between two reads the layout hears of a parent's first two changes and of a text's first, whatever comes after them" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    const bp = try platformOf(browser);
    const document = try documentOf(browser);
    var failed = false;
    // Twice each, and twice more where an element of the page is scrolled.
    for (0..4) |round| inline for (changes) |case| {
        if (round == 2) try expectAnswer(browser, "read(); scroller.scrollTop = 40; String(scroller.scrollTop)", "40");
        try expectAnswer(browser, "read(); (() => { for (let i = 0; i < 500; i++) { " ++ case.change ++ " } })(); 'done'", "done");
        const told = platform.adapter.layoutPendingReports(bp, document);
        const overflowed = platform.adapter.layoutReportsOverflowed(bp, document);
        if (told.len > case.most or overflowed) {
            std.debug.print("{s}, round {d}: {d} reports, not at most {d}{s}:", .{ case.what, round, told.len, case.most, if (overflowed) ", and more than are kept" else "" });
            for (std.enums.values(platform.InvalidationReason)) |reason| {
                var of: usize = 0;
                for (told) |report| of += @intFromBool(report.reason == reason);
                if (of != 0) std.debug.print(" {d} {s}", .{ of, @tagName(reason) });
            }
            std.debug.print("\n", .{});
            failed = true;
        }
    };
    try testing.expect(!failed);
    // One of an element whose box is made from its attributes is told, and only while that is so.
    try expectAnswer(browser, "read(); picture.setAttribute('width', 7); picture.setAttribute('height', 6); 'done'", "done");
    try testing.expect(platform.adapter.layoutPendingReports(bp, document).len != 0);
    try expectAnswer(browser, "read(); picture.offsetWidth + 'x' + picture.offsetHeight", "7x6");
}

test "one change of a parent is laid out by itself, and after a read its next is again" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    const bp = try platformOf(browser);
    const document = try documentOf(browser);
    const full = platform.adapter.layoutFullPasses(bp);
    // By turns: one change and a read, and many and a read.
    for (0..4) |_| {
        try expectAnswer(browser, "globalThis.was = read(); list.append(li); 'done'", "done");
        const one = platform.adapter.layoutPendingReports(bp, document);
        try testing.expect(one.len != 0 and one[0].reason == .inserted and one[0].child.id != 0);
        const visits = platform.adapter.layoutVisits(bp);
        try expectAnswer(browser, "String(read() - was)", "10");
        // The row and its text.
        try testing.expectEqual(visits + 2, platform.adapter.layoutVisits(bp));
        try expectAnswer(browser, "for (let i = 0; i < 9; i++) { li.remove(); list.prepend(li); list.append(make('li')); list.lastChild.remove(); } li.remove(); String(read() - was)", "0");
    }
    try testing.expectEqual(full, platform.adapter.layoutFullPasses(bp));
}

test "what a marked parent got and lost is laid out as it is when it is read, wherever it came from" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    const bp = try platformOf(browser);
    const verified = platform.adapter.layoutVerifications(bp);
    // `mark(e)`: the layout is to read the children of `e` anyway.
    try expectAnswer(browser,
        \\globalThis.mark = (...of) => { for (const e of of) for (let i = 0; i < 3; i++) e.append(document.createElement('i')), e.lastChild.remove(); };
        \\globalThis.wrong = []; globalThis.is = (what, got, want) => { if (String(got) !== String(want)) wrong.push(what + ': ' + got + ', not ' + want); };
        \\globalThis.start = read(); globalThis.high = () => read() - start; globalThis.answer = () => wrong.splice(0).join('\n') || 'ok';
        \\'done'
    , "done");
    const steps = [_][]const u8{
        // From one parent to another, of which either was told as a whole and the other of this node alone, and back.
        "mark(host); host.append(list.firstChild); is('from a list to a marked one', high(), 0); is('it is there', host.offsetHeight, 10);",
        "mark(list); list.append(host.firstChild); is('and back to a marked one', high(), 0); is('it is not there', host.offsetHeight, 0);",
        "mark(host); list.append(li); host.append(li); is('through another one', high(), 10); li.remove(); is('gone', high(), 0);",
        "mark(host, list); host.append(li); list.append(li); host.append(li); is('between two marked ones', high(), 10); mark(host); li.remove(); is('gone', high(), 0);",
        // One in a parent that is not displayed and comes to be, which was told of while it was not.
        "mark(hidden); read(); hidden.append(make('p')); mark(hidden); is('not displayed', high(), 0); hidden.append(make('p')); hidden.className = ''; is('displayed', high(), 20); mark(hidden); hidden.append(make('p')); is('and another', high(), 30); hidden.className = 'no'; is('not any more', high(), 0); hidden.replaceChildren(); is('emptied', high(), 0); hidden.className = ''; is('displayed with nothing in it', high(), 0); hidden.className = 'no';",
        "hidden.append(p); hidden.className = ''; hidden.style.display = 'contents'; is('displayed as contents', high(), 10); mark(hidden); hidden.append(li); is('and another', high(), 20); hidden.replaceChildren(); is('emptied', high(), 0); hidden.style.display = ''; hidden.className = 'no';",
        // A new subtree, whose nodes were marked in no document or where they were before.
        "const deep = make('div', ''); mark(deep); deep.append(make('p')); mark(host); host.append(deep); is('a new subtree', high(), 10); mark(deep); deep.append(make('p')); is('more in it', high(), 20); deep.remove(); deep.append(make('p')); is('out', high(), 0); host.append(deep); is('and in', high(), 30); deep.remove(); is('out again', high(), 0);",
        // One with no style of its own yet, whose style script asks for before the next layout, and which is moved then.
        "const n = make('p'); read(); host.append(n); getComputedStyle(n).color; list.append(n); is('styled where it came to, and moved', high(), 10); is('it is in the list', list.lastChild === n && host.offsetHeight, 0); const m = make('p'); mark(host); host.append(m); getComputedStyle(m).color; mark(list); list.prepend(m); is('with both marked', high(), 20); list.style.fontSize = '20px'; list.style.lineHeight = '20px'; host.append(n); is('from a list of another size', high(), 21 * 10 + 20); list.style.cssText = ''; n.remove(); m.remove(); is('gone', high(), 0);",
        // One marked and taken out with its parent, changed there, and put back.
        "const outer = host.appendChild(make('div', '')), inner = outer.appendChild(make('div', '')); inner.append(make('p')); is('two deep', high(), 10); mark(inner); outer.remove(); inner.append(make('p')); inner.firstChild.remove(); inner.append(make('p')); host.append(outer); is('put back', high(), 20); mark(inner); outer.remove(); is('out', high(), 0); inner.append(make('p')); is('changed while it is out', high(), 0); host.append(outer); is('put back again', high(), 30); outer.remove(); inner.replaceChildren(); read(); inner.append(make('p')); list.append(outer); is('put elsewhere', high(), 10); outer.remove(); is('gone', high(), 0);",
        // A text that is white space, is empty, and has a word.
        "mark(host); const s = new Text(' '); host.append(s); is('white space', high(), 0); s.data = 'a'; s.data = 'b'; is('a word', high(), 10); s.data = ''; is('nothing', high(), 0); s.data = 'c'; is('a word again', high(), 10); s.remove(); s.data = 'd'; is('out', high(), 0); host.append(s); is('in', high(), 10); s.remove(); is('out again', high(), 0);",
        // A shadow tree, its slot's own children, and what is assigned to it.
        "const box = host.appendChild(make('div', '')), root = box.attachShadow({ mode: 'open' }); root.innerHTML = '<slot><div>own</div></slot>'; const slot = root.firstChild; is('a slot of its own', high(), 10); mark(slot, root); slot.append(make('div')); is('more in it', high(), 20); box.append(make('div')); is('one assigned', high(), 10); mark(slot); slot.append(make('div')); mark(box); box.append(make('div')); is('two', high(), 20); box.replaceChildren(); is('its own again', high(), 30); mark(root); root.append(make('div')); is('beside the slot', high(), 40); root.replaceChildren(); is('an empty shadow tree', high(), 0); box.append(make('div')); is('not assigned', high(), 0); box.remove(); is('gone', high(), 0);",
        // Details, open and closed, and contents that are skipped.
        "const d = host.appendChild(document.createElement('details')); d.innerHTML = '<summary>s</summary>'; const closed = high(); mark(d); d.append(make('p')); is('closed', high(), closed); d.open = true; is('open', high(), closed + 10); mark(d); d.append(make('p')); is('more in it', high(), closed + 20); d.open = false; mark(d); d.lastChild.remove(); is('closed again', high(), closed); d.open = true; is('open again', high(), closed + 10); d.remove(); is('gone', high(), 0);",
        "const v = host.appendChild(make('div', '')); v.style.cssText = 'content-visibility: hidden; height: 10px'; is('skipped', high(), 10); mark(v); v.append(make('p')); mark(v); v.append(make('p')); is('more in it', high(), 10); v.style.cssText = ''; is('shown', high(), 20); v.remove(); is('gone', high(), 0);",
        // One in another document, and back.
        "const other = document.implementation.createHTMLDocument('').body; mark(list, other); other.append(list.lastChild); is('one row less', high(), -10); mark(list); list.append(other.lastChild); is('back', high(), 0);",
        // A move that keeps the node's state.
        "mark(host); if (host.moveBefore) { host.moveBefore(list.firstChild, null); is('moved', high(), 0); mark(host); list.moveBefore(host.lastChild, list.firstChild); is('and back', high(), 0); is('nothing left', host.offsetHeight, 0); }",
    };
    for (0..2) |_| for (steps) |step| {
        const script = try std.fmt.allocPrint(testing.allocator, "(() => {{ {s} }})(); answer()", .{step});
        defer testing.allocator.free(script);
        try expectAnswer(browser, script, "ok");
    };
    try testing.expect(platform.adapter.layoutVerifications(bp) > verified + 40);
}

test "a live list that is kept hears of what the layout is told nothing of" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    try expectAnswer(browser,
        \\(() => {
        \\  const wrong = [], is = (what, got, want) => { if (got !== want) wrong.push(what + ': ' + got + ', not ' + want); };
        \\  const kept = document.getElementsByClassName('kept'), named = document.getElementsByName('n'), rows = list.getElementsByTagName('li'), count = rows.length, all = () => kept.length + ' ' + named.length + ' ' + (rows.length - count);
        \\  for (let i = 0; i < 3; i++) {
        \\    read(); is('at first', all(), '0 0 0');
        \\    // Attributes that no box is made from, of a parent that was told of and of one that was not.
        \\    host.className = 'kept'; is('a class', all(), '1 0 0'); host.setAttribute('name', 'n'); is('a name', all(), '1 1 0'); host.className = 'other'; is('another class', all(), '0 1 0');
        \\    for (let k = 0; k < 3; k++) { host.append(p); p.remove(); list.append(li); li.remove(); }
        \\    host.className = 'kept other'; is('a class of a marked one', all(), '1 1 0'); host.removeAttribute('class'); host.removeAttribute('name'); is('neither', all(), '0 0 0');
        \\    // Children of parents that the layout reads again anyway.
        \\    p.className = 'kept'; host.append(p); is('a child', all(), '1 0 0'); list.append(li); is('a row', all(), '1 0 1'); li.className = 'kept'; is('its class', all(), '2 0 1');
        \\    host.innerHTML = '<b class=kept></b><b class=kept name=n></b>'; is('new content', all(), '3 1 1'); host.replaceChildren(); p.className = li.className = ''; li.remove(); is('gone', all(), '0 0 0');
        \\  }
        \\  return wrong.join('\n') || 'ok';
        \\})()
    , "ok");
}

test "a frame's size follows the document around it, whose changes a mark held back" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    try expectAnswer(browser,
        \\(() => {
        \\  const box = host.appendChild(make('div', '')); box.style.cssText = 'width: 200px; display: flex'; const frame = box.appendChild(document.createElement('iframe')); frame.style.cssText = 'width: 50%; border: 0';
        \\  const width = () => frame.contentWindow.innerWidth, inside = () => frame.contentDocument.documentElement.offsetWidth, wrong = [], is = (what, got, want) => { if (got !== want) wrong.push(what + ': ' + got + ', not ' + want); };
        \\  is('at first', width(), 100); is('inside', inside(), 100);
        \\  for (let i = 0; i < 3; i++) {
        \\    for (let k = 0; k < 5; k++) { box.append(p); p.remove(); }
        \\    is('with nothing more', width(), 100); is('inside', inside(), 100);
        \\    for (let k = 0; k < 5; k++) { box.append(p); p.remove(); } box.style.width = '100px'; for (let k = 0; k < 5; k++) { box.append(p); p.remove(); }
        \\    is('smaller', width(), 50); is('inside', inside(), 50); box.style.width = '200px';
        \\  }
        \\  frame.remove(); return wrong.join('\n') || 'ok';
        \\})()
    , "ok");
}

test "an element that leaves the document leaves the place that it was scrolled to, however often its parent has changed" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    try expectAnswer(browser,
        \\(() => {
        \\  const wrong = [], is = (what, got, want) => { if (got !== want) wrong.push(what + ': ' + got + ', not ' + want); }, body = document.body, many = () => { for (let i = 0; i < 5; i++) { body.append(p); p.remove(); } };
        \\  // Into a parent that nobody has read since it changed, which was before anything was scrolled, with its place, and out of there.
        \\  for (let i = 0; i < 3; i++) { hidden.append(p); p.remove(); }
        \\  scroller.scrollTop = 40; hidden.moveBefore(scroller, null); scroller.remove(); last.before(scroller); is('out of a hidden parent', scroller.scrollTop, 0);
        \\  scroller.scrollTop = 40; const deep = make('div', ''); hidden.append(deep); deep.moveBefore(scroller, null); hidden.textContent = ''; last.before(scroller); is('out with its parent', scroller.scrollTop, 0);
        \\  for (let round = 0; round < 3; round++) {
        \\    many(); scroller.scrollTop = 40; is('scrolled', scroller.scrollTop, 40); many(); is('still there', scroller.scrollTop, 40);
        \\    many(); last.before(scroller); is('moved', scroller.scrollTop, 0); scroller.scrollTop = 30; is('scrolled again', scroller.scrollTop, 30);
        \\    many(); scroller.remove(); many(); last.before(scroller); many(); is('taken out and put back', scroller.scrollTop, 0);
        \\    const around = make('div', ''); scroller.scrollTop = 20; many(); last.before(around); around.append(scroller); is('put into another', scroller.scrollTop, 0); scroller.scrollTop = 20; many(); around.remove(); last.before(around); is('with its parent', scroller.scrollTop, 0);
        \\    around.replaceWith(scroller);
        \\  }
        \\  return wrong.join('\n') || 'ok';
        \\})()
    , "ok");
}

test "a change that leaves every style of the document stale is seen at the next read, though the layout is told nothing of it" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    try expectAnswer(browser,
        \\(() => {
        \\  const wrong = [], is = (what, want) => { const got = last.offsetHeight; if (got !== want) wrong.push(what + ': ' + got + ', not ' + want); }, many = (e) => { for (let k = 0; k < 5; k++) { e.append(p); p.remove(); } last.offsetHeight; };
        \\  // The argument of each :has() can match above its anchor, so whatever changes may change any element's style.
        \\  const sheet = document.head.appendChild(document.createElement('style')); last.style.display = 'block';
        \\  sheet.textContent = '#last { height: 10px } body:has(:is(html i)) #last { height: 40px } body:has(:is(html .on)) #last { height: 50px } body:has(:is(html [data-k])) #last { height: 60px }';
        \\  const italic = document.createElement('i'); is('at first', 10);
        \\  for (let round = 0; round < 3; round++) {
        \\    // In a parent with no box, whose list no pass reads.
        \\    many(hidden); hidden.append(italic); is('in a hidden parent', 40); italic.remove(); is('out of it', 10);
        \\    many(host); host.append(italic); is('in a parent with a box', 40); italic.remove(); is('out of that', 10);
        \\    // What no box is made from.
        \\    words.className = 'on'; is('a class', 50); words.className = ''; is('no class', 10); rect.setAttribute('data-k', round); is('data', 60); rect.removeAttribute('data-k'); is('no data', 10);
        \\    hidden.className = 'no on'; is('the class of one with no box', 50); hidden.className = 'no'; is('and gone', 10);
        \\  }
        \\  sheet.remove(); last.removeAttribute('style'); return wrong.join('\n') || 'ok';
        \\})()
    , "ok");
}

test "the style that an element gets while it is in no document is nothing to the layout until it comes into one, whatever has left before (GitHub #1443)" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    const bp = try platformOf(browser);
    try expectAnswer(browser,
        \\globalThis.wrong = []; globalThis.is = (what, got, want) => { if (got !== want) wrong.push(what + ': ' + got + ', not ' + want); };
        \\globalThis.answer = () => wrong.splice(0).join('\n') || 'ok'; globalThis.high = () => read() - start;
        \\globalThis.frame = document.body.appendChild(document.createElement('iframe')); globalThis.inside = frame.contentDocument.body; inside.append(new Text('x')); inside.offsetHeight;
        \\globalThis.start = read();
        \\// The list of a parent with no box is read by no pass: it is told of its first change, and of none after that.
        \\globalThis.leaves = () => { hidden.append(make('p'), make('p')); read(); hidden.firstChild.remove(); read(); hidden.firstChild.remove(); };
        \\'done'
    , "done");
    const full = platform.adapter.layoutFullPasses(bp);
    try expectAnswer(browser,
        \\(() => {
        \\  for (let round = 0; round < 3; round++) {
        \\    leaves(); const made = make('p'); made.style.height = '30px'; is('a new one', high(), 0);
        \\    leaves(); hidden.append(made); hidden.firstChild.remove(); made.style.height = '40px'; is('one that has left', high(), 0);
        \\    // The layout of this document compares its version where that of another one has changed.
        \\    leaves(); made.style.height = '50px'; inside.firstChild.data = 'y' + round; is('with a change in a frame', high(), 0);
        \\    // It has that style where it comes in, and so has one that is in it.
        \\    host.append(made); is('it is there', high(), 50); made.remove(); made.style.height = '20px'; host.append(made); is('out and in again', high(), 20);
        \\    made.remove(); const outer = make('div', ''), inner = outer.appendChild(make('p')); host.append(outer); is('one in another', high(), 10);
        \\    leaves(); outer.remove(); inner.style.height = '60px'; host.append(outer); is('its style from outside', high(), 60); outer.remove(); is('gone', high(), 0);
        \\  }
        \\  return answer();
        \\})()
    , "ok");
    try testing.expectEqual(full, platform.adapter.layoutFullPasses(bp));
}

/// The page of the random rounds: `seed` chooses each step. Many changes between two reads, most of them of a few parents.
const rounds =
    \\(() => {
    \\  let seed = SEED; const rand = () => { seed = (seed + 0x6D2B79F5) | 0; let t = Math.imul(seed ^ (seed >>> 15), 1 | seed); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };
    \\  const pick = (list) => list[Math.floor(rand() * list.length)], words = ['x', 'two words', ' ', '', 'a longer run of several words'], root = host.appendChild(make('div', ''));
    \\  const element = () => { const e = document.createElement(pick(['div', 'span', 'p', 'b', 'details', 'summary', 'x-foo'])); if (rand() < 0.3) e.style.display = pick(['none', 'contents', 'inline-block', 'block', 'flex']); if (rand() < 0.5) e.append(pick(words)); return e; };
    \\  const shadows = []; const shadowed = () => { const h = document.createElement('div'), s = h.attachShadow({ mode: 'open' }); s.append(document.createElement('slot'), element()); s.firstChild.append(pick(words)); shadows.push(s); return h; };
    \\  const out = [], all = () => [root, ...root.querySelectorAll('*'), ...shadows.filter((s) => s.isConnected).flatMap((s) => [s, ...s.querySelectorAll('*')])], elements = (l) => l.filter((n) => n.nodeType === 1 && n !== root);
    \\  for (let i = 0; i < 25; i++) pick(all()).append(rand() < 0.7 ? element() : pick(words)); root.append(shadowed(), shadowed()); root.offsetHeight;
    \\  let reads = 0;
    \\  for (let step = 0; step < 60; step++) {
    \\    const few = [pick(all()), pick(all()), pick(all())];
    \\    for (let k = 0; k < 2 + Math.floor(rand() * 14); k++) {
    \\      const to = rand() < 0.8 ? pick(few) : pick(all()), r = rand(), one = pick(elements(all())), contains = (a, b) => { for (let n = b; n; n = n.parentNode ?? n.host) if (n === a) return true; return false; };
    \\      if (r < 0.25) to.append(rand() < 0.6 ? element() : new Text(pick(words)));
    \\      else if (r < 0.45 && one) { one.remove(); if (rand() < 0.5) out.push(one); }
    \\      else if (r < 0.6 && out.length) { const back = out.splice(Math.floor(rand() * out.length), 1)[0]; if (!contains(back, to)) to.insertBefore(back, rand() < 0.5 ? to.firstChild : null); }
    \\      else if (r < 0.72 && one && !contains(one, to)) to.insertBefore(one, rand() < 0.5 ? to.firstChild : null);
    \\      else if (r < 0.84) { const t = [...to.childNodes].find((n) => n.nodeType === 3); if (t) t.data = pick(words); }
    \\      else if (r < 0.9 && one) one.style.display = pick(['', 'none', 'contents', 'inline-block']);
    \\      else if (r < 0.94 && one?.localName === 'details') one.open = !one.open;
    \\      else if (r < 0.97 && one) one.slot = pick(['', 'none']);
    \\      else to.replaceChildren(...(rand() < 0.5 ? [element(), pick(words)] : []));
    \\      if (!root.isConnected) host.append(root);
    \\    }
    \\    const seen = pick(elements(all())) ?? root; reads += seen.offsetHeight >= 0 && root.getBoundingClientRect().height >= 0 ? 1 : 0;
    \\  }
    \\  root.remove(); return String(reads);
    \\})()
;

fn playRound(browser: *Browser, seed: u31) !void {
    errdefer std.debug.print("the round of seed {d}\n", .{seed});
    var number: [16]u8 = undefined;
    const script = try std.mem.replaceOwned(u8, testing.allocator, rounds, "SEED", try std.fmt.bufPrint(&number, "{d}", .{seed}));
    defer testing.allocator.free(script);
    try expectAnswer(browser, script, "60");
}

test "a round of random changes that once stopped a Debug build: a new element got a style after another had left a parent with no box (GitHub #1443)" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    // The launch seed 0xb2c449da366cd746 played it.
    try playRound(browser, 563794812);
}

test "a details element's own line goes and comes with its summary, with another style of the element that is nothing to the layout (GitHub #2583)" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    try expectAnswer(browser,
        \\(() => {
        \\  const own = make('details', 'inside'), summary = make('summary'), out = []; summary.style.height = '30px'; host.append(own); const high = () => { read(); return host.getBoundingClientRect().height; };
        \\  out.push(high()); own.style.color = 'red'; own.append(summary); out.push(high()); own.style.color = 'blue'; summary.remove(); out.push(high());
        \\  own.style.color = 'green'; own.prepend(make('p'), summary); out.push(high()); own.style.color = 'red'; own.replaceChildren('inside'); out.push(high()); own.remove();
        \\  return out.map((h) => h === 30 ? 'summary' : h === out[0] ? 'own' : h).join();
        \\})()
    , "own,summary,own,summary,own");
}

test "the rounds of random changes in which a details element's own line went with a style of it that is nothing to the layout (GitHub #2583)" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    // The launch seed 0x6c26fad132e62b92 played them, and one of them stopped a Debug build.
    for ([_]u31{ 1764129254, 770412398 }) |seed| try playRound(browser, seed);
}
test "rounds of many random changes between two reads: every layout is the whole document's" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    const bp = try platformOf(browser);
    const verified = platform.adapter.layoutVerifications(bp);
    var prng: std.Random.DefaultPrng = .init(testing.random_seed ^ 0x1125);
    for (0..6) |_| try playRound(browser, prng.random().int(u31));
    try testing.expect(platform.adapter.layoutVerifications(bp) > verified + 100);
}
