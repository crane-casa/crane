//! commitStyles() writes what the animation makes over what is below it. An animation or a transition that is over, and keeps no value, is below nothing: it is in no effect stack
//! (Web Animations 1 5.4.2, of the effects that are in effect, which 6.4 step 5.1 copies). Crane had each of them in it with its last value, for as long as the object was there,
//! which a collection ends: a transition that nobody was handed is gone at once.
//!
//! What is expected is what Chrome 160 and Firefox 162 say. (Safari 27.3 has one that ended in the same frame.)
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");

const cases =
    \\globalThis.over = false;
    \\(async () => {
    \\  const out = [], frame = () => new Promise((r) => requestAnimationFrame(r)), frames = async () => { for (let i = 0; i < 3; i++) await frame() };
    \\  const make = () => { const e = document.createElement('div'); document.body.append(e); e.style.marginLeft = '0px'; getComputedStyle(e).marginLeft; return e };
    \\  const moves = (e, to, more) => e.animate({ marginLeft: [to, to] }, { duration: 1e5, ...more }), ten = (e) => moves(e, '10px', { composite: 'add' }), say = (what, e) => out.push(what + ': ' + e.style.marginLeft);
    \\  { const e = make(), a = moves(e, '100px'); a.finish(); ten(e).commitStyles(); say('over one that is finished', e) }
    \\  { const e = make(), a = moves(e, '100px'), b = ten(e); a.finish(); b.finish(); b.commitStyles(); say('both finished', e); a.commitStyles(); say('and then the one below', e) }
    \\  { const e = make(), a = moves(e, '100px', { fill: 'forwards' }), b = ten(e); a.finish(); b.finish(); b.commitStyles(); say('the one below fills', e) }
    \\  { const e = make(), a = moves(e, '100px'), b = ten(e); b.commitStyles(); say('the one below runs', e); a.cancel() }
    \\  for (const asks of [true, false]) {
    \\    const e = make(); e.style.transition = 'margin-left 1e-4ms'; e.style.marginLeft = '50px'; getComputedStyle(e).marginLeft; if (asks) globalThis.held = document.getAnimations(); await frames();
    \\    e.style.transition = 'none'; e.style.marginLeft = '7px'; ten(e).commitStyles(); say('over a transition that ended' + (asks ? ', which a script has' : ''), e);
    \\  }
    \\  { const e = make(); e.style.transition = 'transform 1e-4ms'; e.style.transform = 'matrix(-1, 0, 0, -1, 0, 0)'; getComputedStyle(e).transform; globalThis.held = document.getAnimations(); await frames();
    \\    e.style.transform = ''; getComputedStyle(e).transform; globalThis.more = document.getAnimations(); await frames();
    \\    const a = e.animate({ transform: 'rotate(-90deg) scale(2)' }, { duration: 1e5 }); a.pause(); a.currentTime = 5e4; a.commitStyles(); out.push('another value of the same property: ' + e.style.transform) }
    \\  globalThis.said = out.join('\n'); globalThis.over = true;
    \\})();
;

const expected =
    \\over one that is finished: 10px
    \\both finished: 10px
    \\and then the one below: 100px
    \\the one below fills: 110px
    \\the one below runs: 110px
    \\over a transition that ended, which a script has: 17px
    \\over a transition that ended: 17px
    \\another value of the same property: rotate(-45deg) scale(1.5)
;

fn commits() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(cases);
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the last case")) {
        const got = try page.evaluate("over");
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "true")) break;
        _ = try page.browser.runEventLoopBlocking(5);
    }
    const got = try page.evaluate("globalThis.said");
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

test "commitStyles writes nothing of an animation below that is over" {
    try helpers.onFreshThread(commits);
}
