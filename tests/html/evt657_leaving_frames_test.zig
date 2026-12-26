//! What a frame shows is there as long as the frame is: one that leaves by a transition of its `display` keeps what runs in it until that has ended
//! (CSS Display 4 2.9; GitHub #1523), and one without a box has neither a CSS animation nor a transition, an element's transition of its own `display`
//! or that of a select's picker among them, which end with it (GitHub #1158). The rows are what Chrome 160 answers. (Firefox 162 has no transition of `display`.)
const std = @import("std");
const testing = std.testing;
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");
const give_up = @import("give_up");

const user_input = html.user_input;
const pointer_point = html.pointer_point;

const script =
    \\globalThis.rows = (async () => {
    \\  const out = [], frames = async (n = 2) => { while (n--) await new Promise(requestAnimationFrame); };
    \\  const css = `* { margin: 0 } @keyframes k { to { left: 9px } } p { position: relative; left: 0; animation: k 100s infinite }
    \\    .t { opacity: 1; transition: opacity 100s steps(2, start), display 100s allow-discrete } .t.off { display: none; opacity: 0 } iframe { display: block }`;
    \\  document.head.append(Object.assign(document.createElement('style'), { textContent: css }));
    \\  const f = document.createElement('iframe'); f.srcdoc = `<!doctype html><style>${css}</style><p>x</p><div class=t id=e><button id=c>y</button></div><button id=o>z</button>`;
    \\  const loaded = new Promise((r) => { f.onload = r; }); document.body.append(f); await loaded; await frames();
    \\  const d = f.contentDocument, w = f.contentWindow, e = d.getElementById('e'), ran = [];
    \\  for (const type of ['transitionrun', 'transitionend', 'transitioncancel', 'animationstart', 'animationend', 'animationcancel']) d.addEventListener(type, (ev) => ran.push(`${type.replace('transition', '').replace('animation', 'a-')} ${ev.target.id || ev.target.localName} ${ev.propertyName || ev.animationName}`));
    \\  const told = () => '[' + ran.splice(0).sort().join(', ') + ']';
    \\  const say = (what) => out.push(`${what}: ${getComputedStyle(f).display}, in it ${getComputedStyle(f).display === 'none' ? '-' : w.getComputedStyle(e).display} ${e.getClientRects().length} ${d.getAnimations().length} ${told()}`);
    \\  const end = async (root) => { root.getAnimations().forEach((a) => { if (a.effect.getTiming().iterations !== Infinity) a.finish(); }); await frames(); };
    \\  const takes = (id) => { const b = d.getElementById(id); b.focus(); const is = d.activeElement === b; b.blur(); return is; };
    \\  say('as it is');
    \\  f.className = 't'; await frames(); const first = d.getAnimations()[0]; f.className = 't off'; await frames(); say('the frame leaves'); out.push('the same animation: ' + (d.getAnimations()[0] === first));
    \\  out.push('a button in it takes the focus: ' + takes('o'));
    \\  await end(f); say('it is gone');
    \\  f.className = 't'; await frames(); say('it comes back'); await end(f);
    \\  e.className = 't off'; await frames(); say('an element leaves in it'); out.push('a button in that takes the focus: ' + takes('c'));
    \\  f.style.display = 'none'; await frames(); say('and its frame is hidden at once'); await end(f); f.style.display = ''; await frames(); say('and shown'); await end(f); told();
    \\  f.className = ''; f.style.display = 'none'; await frames(); say('hidden without a transition'); e.className = 't'; await frames(); e.className = 't off'; await frames(); say('an element shown and hidden in it'); f.style.display = ''; await frames(); say('and the frame shown');
    \\  e.className = 't'; await frames(); say('the element shown'); await end(d); told(); e.className = 't off'; await frames(); f.className = 't'; await frames(); f.className = 't off'; await frames(); say('both leave');
    \\  f.getAnimations().find((a) => a.transitionProperty === 'display').finish(); await frames(); say('the frame has left'); f.className = 't'; await frames(); say('and is back');
    \\  return out;
    \\})().catch((x) => ['threw ' + x + ' ' + x.stack]);
;

const expected =
    \\as it is: block, in it block 1 1 []
    \\the frame leaves: block, in it block 1 1 []
    \\the same animation: true
    \\a button in it takes the focus: true
    \\it is gone: none, in it - 0 0 [a-cancel p k]
    \\it comes back: block, in it block 1 1 [a-start p k]
    \\an element leaves in it: block, in it block 1 3 [run e display, run e opacity]
    \\a button in that takes the focus: false
    \\and its frame is hidden at once: block, in it block 1 3 []
    \\and shown: block, in it none 0 1 [a-cancel p k, a-start p k, cancel e display, cancel e opacity]
    \\hidden without a transition: none, in it - 0 0 [a-cancel p k]
    \\an element shown and hidden in it: none, in it - 0 0 []
    \\and the frame shown: block, in it none 0 1 [a-start p k]
    \\the element shown: block, in it block 1 1 []
    \\both leave: block, in it block 1 3 [run e display, run e opacity]
    \\the frame has left: none, in it - 0 0 [a-cancel p k, cancel e display, cancel e opacity]
    \\and is back: block, in it none 0 1 [a-start p k]
;

/// Turn the page's loop until `condition` is true.
fn until(page: helpers.Page, condition: []const u8) !void {
    const give: give_up.Deadline = .default();
    while (true) {
        const ready = try page.evaluate(condition);
        defer testing.allocator.free(ready);
        if (std.mem.eql(u8, ready, "true")) return;
        try give.check(condition);
        try page.turn();
    }
}

fn rows() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    try page.run("globalThis.said = null; rows.then((r) => { said = r.join('\\n'); });");
    try until(page, "String(said !== null)");
    const said = try page.evaluate("said");
    defer testing.allocator.free(said);
    var off: usize = 0;
    var had = std.mem.splitScalar(u8, said, '\n');
    var wanted = std.mem.splitScalar(u8, expected, '\n');
    while (wanted.next()) |want| {
        const got = had.next() orelse "";
        if (std.mem.eql(u8, want, got)) continue;
        off += 1;
        std.debug.print("want {s}\n got {s}\n", .{ want, got });
    }
    try testing.expectEqual(0, off);
    try testing.expect(had.next() == null);
}

test "a frame that leaves keeps what runs in it, and one that has no box ends the transitions of a display in it" {
    try helpers.onFreshThread(rows);
}

const picker_page =
    \\const css = 'select, ::picker(select) { appearance: base-select } * { margin: 0 } select { width: 200px; height: 40px } option { transition: color 100s } select:not(:open) option { color: red }' +
    \\  '::picker(select) { transition: display 100s allow-discrete, color 100s } select:not(:open)::picker(select) { color: red }';
    \\globalThis.f = document.createElement('iframe'); f.srcdoc = `<!doctype html><style>${css}</style><select id=s><option id=one>one</option></select>`;
    \\globalThis.loaded = false; globalThis.ran = [];
    \\f.onload = () => { for (const type of ['run', 'end', 'cancel']) f.contentDocument.addEventListener('transition' + type, (e) => ran.push(type + ' ' + (e.pseudoElement ? 'picker' : e.target.id) + ' ' + e.propertyName)); loaded = true; };
    \\document.body.append(f);
    \\globalThis.told = () => '[' + ran.splice(0).sort().join(', ') + ']'; globalThis.of = (id) => f.contentDocument.getElementById(id);
    \\globalThis.shown = () => f.contentWindow.getComputedStyle(of('s'), '::picker(select)').display + ' ' + of('one').getClientRects().length + ' ' + f.contentDocument.getAnimations().length + ' ' + told();
    \\globalThis.frames = () => { globalThis.frames_ = 0; requestAnimationFrame(() => requestAnimationFrame(() => { frames_ = 2; })); };
;

/// The mouse is pressed on the select in the frame, which opens its picker or closes it.
fn press(page: helpers.Page, mouse: *user_input.Pointer) !void {
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    const frame = (try interfaces.Document.call_querySelector(document, runtime.DOMString.initInterned("iframe"))) orelse return error.NoFrame;
    const inner = (try interfaces.HTMLIFrameElement.get_contentDocument(frame)) orelse return error.NoFrameDocument;
    const point: pointer_point.Point = .{ .x = 5, .y = 5 };
    mouse.place(.{ .origin = .of((try interfaces.Document.get_documentElement(inner)).?), .x = point.x, .y = point.y, .from_viewport = true });
    user_input.pointerMove(mouse, pointer_point.elementAt(inner, point) orelse return error.NothingThere, .{});
    user_input.pointerDown(mouse, 0, .{});
    user_input.pointerUp(mouse, 0, .{});
}

fn expect(page: helpers.Page, source: []const u8, wanted: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{source});
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(wanted, got);
}

fn picker() !void {
    const page = try helpers.Page.open();
    defer page.close();
    var mouse: user_input.Pointer = .{ .stays = true };
    defer user_input.pointerGone(&mouse);
    try page.run(picker_page);
    try until(page, "String(loaded)");
    for (0..2) |_| {
        try press(page, &mouse);
        try expect(page, "String(of('s').matches(':open'))", "true");
        try page.run("frames();");
        try until(page, "String(frames_ === 2)");
        try expect(page, "shown()", "block 1 0 []");
        try press(page, &mouse);
        try page.run("frames();");
        try until(page, "String(frames_ === 2)");
        try expect(page, "shown()", "block 1 3 [run one color, run picker color, run picker display]");
        try page.run("f.style.display = 'none'; frames();");
        try until(page, "String(frames_ === 2)");
        try expect(page, "f.contentDocument.getAnimations().length + told()", "0[cancel one color, cancel picker color, cancel picker display]");
        try page.run("f.style.display = ''; frames();");
        try until(page, "String(frames_ === 2)");
        try expect(page, "shown()", "none 0 0 []");
    }
}

test "the picker of a select that leaves is gone with the frame that it is in" {
    try helpers.onFreshThread(picker);
}
