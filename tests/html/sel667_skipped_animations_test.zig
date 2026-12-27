//! The CSS animations and transitions of what `content-visibility` skips, and of what is in a closed `<details>`, go on, and the page hears of their turns and their ends when they
//! are seen again (CSS Contain 2, 4.5, 9; GitHub #1396). It heard of them at once: a page that takes something away at the end of its animation did so where nobody had seen it.
//!
//! The tests are in sel667_skipped_animations.js, which a browser runs as it stands.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const answers = [_][2][]const u8{
    .{ "an animation ends", "start, false | start end, true" },
    .{ "an animation has another turn", "start, false | start iteration, false" },
    .{ "a transition ends", "run start, false | run start end, true" },
    .{ "a transition ends, and a style is asked for", "run start | run start end finish, its own" },
    .{ "the style goes on", "0.25 0.75" },
    .{ "an animation begins, and is asked for", "1, nothing | start" },
    .{ "its own animation", "start end, true | start end, true" },
    .{ "the animation of its ::before", "start end, true | start end, true" },
    .{ "the animation of a ::before in it", "start, false | start end, true" },
    .{ "an animation of a script", "nothing, true | nothing, true" },
    .{ "an animation that its element has lost", "start cancel, true | start cancel, true" },
};

fn everyOne() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_skipped_animations.js"));
    var wrong: usize = 0;
    for ([_][]const u8{ "hidden", "auto" }) |way| for (answers) |row| {
        const ask = try std.fmt.allocPrint(testing.allocator, "globalThis.said = 'nothing'; skipped.run('{s}', '{s}').then((s) => {{ globalThis.said = s; }});", .{ row[0], way });
        defer testing.allocator.free(ask);
        try page.run(ask);
        try page.settle();
        const answer = try page.evaluate("said");
        defer testing.allocator.free(answer);
        if (std.mem.eql(u8, answer, row[1])) continue;
        wrong += 1;
        std.debug.print("{s}, {s}: {s} (and not {s})\n", .{ way, row[0], answer, row[1] });
    };
    try testing.expectEqual(@as(usize, 0), wrong);
    // There is no other test.
    const names = try page.evaluate("skipped.names.length + ''");
    defer testing.allocator.free(names);
    try testing.expectEqual(answers.len, try std.fmt.parseInt(usize, names, 10));
}

test "a page hears of the turns and the ends of animations and transitions in skipped contents when they are seen again" {
    try helpers.onFreshThread(everyOne);
}

fn details() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(@embedFile("sel667_skipped_animations.js"));
    try page.run("globalThis.said = 'nothing'; skippedDetails().then((s) => { said = s; });");
    try page.settle();
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings("start | start end", answer);
}

test "so it does of those in a closed details" {
    try helpers.onFreshThread(details);
}

/// `waiting(document)`: in it is a transition of an element that is skipped for good, which has ended, and which a style looked at; [the element, it], each held weakly.
const waiting =
    \\globalThis.frames = async (n) => { for (let i = 0; i < n; i++) await new Promise((r) => requestAnimationFrame(r)); }; globalThis.said = 'nothing';
    \\globalThis.waiting = async (page) => {
    \\  page.head.innerHTML = '<style>.box { content-visibility: auto; margin-top: 5000px } p { transition: opacity 20s; opacity: 1 } .to { opacity: 0 }</style>'; page.body.innerHTML = '<div class=box><p>x</p></div>';
    \\  const p = page.querySelector('p'), look = page.defaultView.getComputedStyle; look(p).opacity; p.className = 'to'; const a = p.getAnimations()[0]; await a.ready; await frames(2); a.currentTime = 19999; await frames(3);
    \\  p.style.color = 'red'; look(p).color; await frames(2); return [new WeakRef(p), new WeakRef(a)];
    \\};
    \\globalThis.collected = async (n) => { for (let i = 0; i < n; i++) { collectNow(); await frames(1); } };
    \\
;

fn expectSaid(comptime script: []const u8, wanted: []const u8) !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(waiting ++ "(async () => { " ++ script ++ " })().catch((x) => { said = 'threw ' + x; });");
    try page.settle();
    const answer = try page.evaluate("said");
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(wanted, answer);
}

/// One that waits to be seen is let go of with its element, once that is in no page any more, and no script has it.
fn letGo() !void {
    try expectSaid(
        \\const [element, animation] = await waiting(document); await collected(2); const waits = !!animation.deref(); await frames(1); document.body.innerHTML = ''; await frames(3); await collected(4);
        \\said = `${waits ? 'waits' : 'gone'}, ${element.deref() || animation.deref() ? 'there' : 'gone'}`;
    , "waits, gone");
}

test "a transition that waits to be seen stays, and goes with its element" {
    try helpers.onFreshThread(letGo);
}

/// So it is with the page of a frame that goes, which the transition does not keep.
fn frameGoes() !void {
    try expectSaid(
        \\const all = await (async () => { const frame = document.body.appendChild(document.createElement('iframe')); const its = await waiting(frame.contentDocument); its.push(new WeakRef(frame.contentDocument)); return its; })();
        \\await collected(2); const waits = !!all[1].deref(); await frames(1); document.querySelector('iframe').remove(); await frames(2); await collected(5);
        \\said = `${waits ? 'waits' : 'gone'}, ${all.map((x) => x.deref() ? 'there' : 'gone').join(' ')}`;
    , "waits, gone gone gone");
}

test "a frame whose page has a transition that waits to be seen goes, and all of it" {
    try helpers.onFreshThread(frameGoes);
}

/// And the tab may end meanwhile: nothing of it is left (the Browser's allocator says so).
fn tabEnds() !void {
    try expectSaid("await waiting(document); said = 'waits';", "waits");
}

test "a tab ends while a transition waits to be seen" {
    try helpers.onFreshThread(tabEnds);
}

/// Nor is there one that waits for ever: what skipped it leaves the document with it, and has it in it still, but nobody will see it there. Three ways in which it is skipped,
/// and each time the element around it leaves, or the page's whole body.
fn aroundItLeaves() !void {
    try expectSaid(
        \\const styles = '<style>p { opacity: 1 } .far { content-visibility: auto; margin-top: 5000px } .none { content-visibility: hidden } .moves p { transition: opacity 20s } .to { opacity: 0 } @keyframes k { from { opacity: 0 } } .turns p.to { animation: k 20s }</style>';
        \\const ends = async (around, kind) => {
        \\  document.head.innerHTML = styles; document.body.innerHTML = `<section class=${kind}>${around.replace('*', '<p>x</p>')}</section>`; const p = document.querySelector('p'), look = getComputedStyle;
        \\  look(p).opacity; p.className = 'to'; const a = p.getAnimations()[0]; await a.ready; await frames(2); a.currentTime = 20000; await frames(3); return [new WeakRef(p), new WeakRef(a)];
        \\};
        \\const wrong = [];
        \\for (const around of ['<div class=far>*</div>', '<div class=none>*</div>', '<details>*</details>']) for (const kind of ['moves', 'turns']) for (const whole of [false, true]) {
        \\  const its = await ends(around, kind); await frames(1); if (whole) document.body.innerHTML = ''; else document.querySelector('section').firstChild.remove(); await frames(3); await collected(4);
        \\  if (its.some((x) => x.deref())) wrong.push(`${around} ${kind}${whole ? ' with all' : ''}`); await frames(1);
        \\}
        \\said = wrong.length ? 'there: ' + wrong.join(', ') : 'gone';
    , "gone");
}

test "an animation that waits to be seen goes when what skips it leaves the document with it" {
    try helpers.onFreshThread(aroundItLeaves);
}
