//! Lane bst598 (Refs #1121): a shadow host is asked whether it matches `:focus` only if the focused element is in its shadow tree, or in one inside that.
//!
//! While an element has the focus, each style that is read is held against whether its element matches `:focus` now, and a shadow host may for what is in its
//! tree. So each host found the focus chain of the whole tab again at each read, 3,000 instructions: 3,600 hosts of a news site's page paid 400 M while it
//! loaded. The hosts that the focused element is in are few, and named by going up from it. And whether the focused element itself matches is asked at every
//! read of any style, of which a page may take it that a caret in a field makes none dearer: it is kept until the focus or its frame is another.
//!
//! - Counted: the instructions of a read of 300 styles with an element in focus beside none, of hosts and of plain elements.
//! - Guarded: the hosts that match, wherever the focus goes, in frames too, with the answers of Chrome 160. A Debug build asks the hosts that are left out as
//!   well, and the focused element each time.
const std = @import("std");
const instruction_count = @import("instruction_count");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

fn turn(page: helpers.Page) void {
    page.run("readAll()") catch @panic("a turn of the page's");
}

fn readsOf(comptime shadow: bool) !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.body.innerHTML = '<input id=\"field\">' + '<div class=\"h\"></div>'.repeat(300); globalThis.all = [...document.querySelectorAll('.h')];");
    if (shadow) try page.run("for (const e of all) e.attachShadow({ mode: 'open' }).innerHTML = '<p>x</p>';");
    try page.run("globalThis.field = document.getElementById('field'); globalThis.readAll = () => { let n = 0; for (const e of all) n += getComputedStyle(e).color.length; return n; }; readAll();");
    const without = try instruction_count.perCall(4, 3, turn, .{page});
    try page.run("field.focus(); if (document.activeElement !== field) throw new Error('no focus'); readAll();");
    const with = try instruction_count.perCall(4, 3, turn, .{page});
    if (with > without + without / 5) std.debug.print("{d} instructions for 300 styles with nothing in focus, {d} with a field\n", .{ without, with });
    try std.testing.expect(with <= without + without / 5);
}

fn readsOfHosts() !void {
    try readsOf(true);
}

fn readsOfPlainElements() !void {
    try readsOf(false);
}

test "the styles of shadow hosts are read for the same when an element has the focus" {
    // The audit asks each host all the same.
    const no_audit = @import("dom").node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    try helpers.onFreshThread(readsOfHosts);
}

test "the styles of other elements are read for the same when an element has the focus" {
    const no_audit = @import("dom").node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    try helpers.onFreshThread(readsOfPlainElements);
}

/// The ids of the elements whose style is that of `:focus`, after each step.
const steps =
    \\document.head.innerHTML = '<style>:focus { z-index: 7 }</style>'; document.body.innerHTML = '<div id=o></div><div id=n></div><input id=f><div id=t tabindex=0></div>';
    \\const [o, n, f, t] = ['o', 'n', 'f', 't'].map((id) => document.getElementById(id));
    \\const css = '<style>:focus { z-index: 7 }</style>'; const or = o.attachShadow({ mode: 'open' }); or.innerHTML = css + '<input id=a><div id=i></div>'; const ir = or.getElementById('i').attachShadow({ mode: 'open' }); ir.innerHTML = css + '<input id=b><slot></slot>';
    \\const nr = n.attachShadow({ mode: 'open', delegatesFocus: true }); nr.innerHTML = css + '<input id=c>'; const tr = t.attachShadow({ mode: 'open' }); tr.innerHTML = css + '<input id=d>';
    \\const all = { o, n, f, t, a: or.getElementById('a'), i: or.getElementById('i'), b: ir.getElementById('b'), c: nr.getElementById('c'), d: tr.getElementById('d') };
    \\const said = [], say = (what) => said.push(what + ':' + Object.keys(all).filter((k) => getComputedStyle(all[k]).zIndex === '7').join('')); say('none');
    \\for (const k of ['f', 'a', 'b', 'n', 'c', 't', 'd', 'b', 'f']) { all[k].focus(); say(k); } all.b.focus(); say('b'); all.b.blur(); say('blur'); all.b.focus(); o.remove(); say('gone'); document.body.append(o); say('back');
;

fn eachStep() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const said = try page.evaluate("(() => { " ++ steps ++ " return said.join(' '); })()");
    defer a.free(said);
    try std.testing.expectEqualStrings("none: f:f a:oa b:oib n:nc c:nc t:t d:td b:oib f:f b:oib blur: gone: back:", said);
}

test "a host matches :focus while the focused element is in its tree, or in one inside it" {
    try helpers.onFreshThread(eachStep);
}

/// The same in a frame, and in one inside that, as the focus goes from one document to the other: what each has designated stays what it was. Chrome 160's
/// answers.
const frames =
    \\const css = '<style>:focus { z-index: 7 }</style>', frame = (d) => d.body.appendChild(d.createElement('iframe')).contentDocument; document.body.innerHTML = css + '<input id=f>'; const f = document.getElementById('f');
    \\const one = frame(document); one.body.innerHTML = css + '<input id=x><div id=h></div>'; const x = one.getElementById('x'), h = one.getElementById('h'); h.attachShadow({ mode: 'open' }).innerHTML = css + '<input id=y>'; const y = h.shadowRoot.getElementById('y');
    \\const two = frame(one); two.body.innerHTML = css + '<input id=z>'; const z = two.getElementById('z'), all = { f, x, h, y, z };
    \\const said = [], say = (what) => said.push(what + ':' + Object.keys(all).filter((k) => all[k].ownerDocument.defaultView.getComputedStyle(all[k]).zIndex === '7').join('')); say('none');
    \\for (const k of ['x', 'f', 'y', 'f', 'z', 'x', 'z', 'y', 'f']) { all[k].focus(); say(k); say('again'); } y.focus(); one.defaultView.frameElement.remove(); f.focus(); said.push('gone:' + getComputedStyle(f).zIndex);
;

fn eachFrame() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const said = try page.evaluate("(() => { " ++ frames ++ " return said.join(' '); })()");
    defer a.free(said);
    try std.testing.expectEqualStrings("none: x:x again:x f:f again:f y:hy again:hy f:f again:f z:z again:z x:x again:x z:z again:z y:hy again:hy f:f again:f gone:7", said);
}

test "an element of a frame matches :focus while the focus is in the frame" {
    try helpers.onFreshThread(eachFrame);
}
