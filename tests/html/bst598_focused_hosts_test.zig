//! Lane bst598 (Refs #1121): a shadow host is asked whether it matches `:focus` only if the focused element is in its shadow tree, or in one inside that.
//!
//! While an element has the focus, each style that is read is held against whether its element matches `:focus` now, and a shadow host may for what is in its
//! tree. So each host found the focus chain of the whole tab again at each read, 3,000 instructions: 3,600 hosts of a news site's page paid 400 M while it
//! loaded. The hosts that the focused element is in are few, and named by going up from it.
//!
//! - Counted: the instructions of a read of 300 hosts' styles with an element in focus beside none.
//! - Guarded: the hosts that match, wherever the focus goes, with the answers of Chrome and Firefox. A Debug build asks the hosts that are left out as well.
const std = @import("std");
const instruction_count = @import("instruction_count");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

fn turn(page: helpers.Page) void {
    page.run("readAll()") catch @panic("a turn of the page's");
}

fn readsOfHosts() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<input id="field">' + '<div class="h"></div>'.repeat(300); globalThis.hosts = [...document.querySelectorAll('.h')]; for (const e of hosts) e.attachShadow({ mode: 'open' }).innerHTML = '<p>x</p>';
        \\globalThis.field = document.getElementById('field'); globalThis.readAll = () => { let n = 0; for (const e of hosts) n += getComputedStyle(e).color.length; return n; }; readAll();
    );
    const without = try instruction_count.perCall(4, 3, turn, .{page});
    try page.run("field.focus(); if (document.activeElement !== field) throw new Error('no focus'); readAll();");
    const with = try instruction_count.perCall(4, 3, turn, .{page});
    if (with > without + without / 5) std.debug.print("{d} instructions for the styles of 300 hosts with nothing in focus, {d} with a field\n", .{ without, with });
    try std.testing.expect(with <= without + without / 5);
}

test "the styles of shadow hosts are read for the same when an element has the focus" {
    // The audit asks each host all the same.
    const no_audit = @import("dom").node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    try helpers.onFreshThread(readsOfHosts);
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
