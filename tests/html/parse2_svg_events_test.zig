//! An SVG animation begins and ends by events, by other animations, by script and by a hyperlink (GitHub #1195). It heard no event at all, and
//! what a base was to do came from one that was gone.
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");

const cases = @embedFile("parse2_svg_events_cases.js");

/// Every case has a shadow tree, and the cases go on together: the first step of each, then what the page has to do after it, and so on.
const driver =
    \\document.body.innerHTML = '<div id=in_the_document></div>';
    \\globalThis.begun = [];
    \\const runs = cases.map(([name, answer, inside, steps]) => {
    \\  const host = document.body.appendChild(document.createElement('div'));
    \\  const tree = host.attachShadow({ mode: 'open' });
    \\  tree.innerHTML = '<div id=outside></div><svg id=s width=100 height=100>' + inside + '</svg>';
    \\  return { name, answer, steps, seen: [], kept: {}, find: (id) => tree.getElementById(id) };
    \\});
    \\for (const run of runs) run.find('s').pauseAnimations();
    \\globalThis.longest = Math.max(...runs.map((run) => run.steps.length));
    \\const colours = { 'rgb(255, 0, 0)': 'red', 'rgb(0, 255, 0)': 'lime' };
    \\globalThis.take = (index) => { for (const run of runs) {
    \\  const step = run.steps[index];
    \\  if (typeof step === 'number') run.find('s').setCurrentTime(step);
    \\  if (typeof step === 'function') { try { run.said = step(run.find, run.kept); } catch (error) { run.said = String(error); } }
    \\} };
    \\globalThis.look = (index) => { for (const run of runs) {
    \\  const step = run.steps[index];
    \\  if (typeof step === 'number') run.seen.push(step + ' ' + (colours[getComputedStyle(run.find('r') || run.find('s')).fill] || '-'));
    \\  if (typeof step === 'function' && run.said !== undefined) run.seen.push(run.said);
    \\} };
    \\globalThis.wrong = () => runs.map((run) => run.seen.join(', ') === run.answer ? '' : run.name + ': ' + run.seen.join(', ') + ', not ' + run.answer).filter(Boolean).join('\n');
;

fn events() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(cases);
    try page.run(driver);
    try page.settle();
    const longest = try page.evaluate("String(longest)");
    defer testing.allocator.free(longest);
    for (0..try std.fmt.parseInt(usize, longest, 10)) |index| {
        var buffer: [64]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "take({d})", .{index}));
        try page.settle();
        try page.run(try std.fmt.bufPrint(&buffer, "look({d})", .{index}));
    }
    const wrong = try page.evaluate("wrong()");
    defer testing.allocator.free(wrong);
    try testing.expectEqualStrings("", wrong);
}

test "parse2_svg_events: what begins and ends an animation does so when the specification and the browsers say (GitHub #1195)" {
    try helpers.onFreshThread(events);
}

/// A hyperlink to an animation (SMIL Animation 3.6.5): "to the (current) begin time of the element" that is active, else "to the earliest resolved
/// begin time", else it begins where the timeline is. So in Firefox, from any link. In Chrome the first two begin it now, and only from SVG's `a`.
const links =
    \\globalThis.seen = () => s.getCurrentTime() + (getComputedStyle(r).fill === 'rgb(255, 0, 0)' ? ' red' : ' -');
    \\globalThis.begins = (begin, at) => {
    \\  document.body.innerHTML = `<svg id=s><rect id=r width=9 height=9><set id=a attributeName=fill to=red begin="${begin}" dur=2s /></rect><a href="#a"><rect id=l width=9 height=9 /></a></svg><a id=m href="#a">1</a>`;
    \\  s.pauseAnimations(), s.setCurrentTime(at);
    \\};
    \\globalThis.follow = (link) => { link.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true })); };
;

fn hyperlinks() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(links);
    try page.settle();
    const rows = [_]struct { []const u8, []const u8, []const u8, []const u8 }{
        .{ "'3s; 8s', 1", "l", "1 -", "3 red" },
        .{ "'3s; 8s', 4", "l", "4 red", "3 red" },
        .{ "'3s; 8s', 6", "m", "6 -", "3 red" },
        .{ "'indefinite', 7", "l", "7 -", "7 red" },
        .{ "'indefinite', 7", "m", "7 -", "7 red" },
    };
    for (rows) |row| {
        var buffer: [64]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "begins({s})", .{row[0]}));
        try page.settle();
        const before = try page.evaluate("seen()");
        defer testing.allocator.free(before);
        try testing.expectEqualStrings(row[2], before);
        try page.run(try std.fmt.bufPrint(&buffer, "follow({s})", .{row[1]}));
        try page.settle();
        const after = try page.evaluate("seen()");
        defer testing.allocator.free(after);
        try testing.expectEqualStrings(row[3], after);
    }
}

test "parse2_svg_events: a hyperlink to an animation takes the timeline to where it begins (GitHub #1195)" {
    try helpers.onFreshThread(hyperlinks);
}

/// Two animations that begin each other, and begin with the end of a third: each begin is raised once.
fn cycle() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.heard = [];
        \\addEventListener('beginEvent', (e) => heard.push(e.target.id + ' begins'), true);
        \\addEventListener('endEvent', (e) => heard.push(e.target.id + ' ends'), true);
        \\document.body.innerHTML = '<svg><rect><set attributeName=fill to=red id=a begin="c.end; b.begin" dur="10ms" /></rect><rect><set attributeName=fill to=red id=b begin="c.end; a.begin" dur="10ms" /></rect><rect><set attributeName=fill to=red id=c begin="0; 15ms" dur="10ms" /></rect></svg>';
    );
    const waiting: give_up.Deadline = .default();
    while (waiting.on("two rounds of the cycle")) {
        const count = try page.evaluate("String(heard.filter((e) => e === 'a ends').length)");
        defer testing.allocator.free(count);
        if (std.mem.eql(u8, count, "2")) break;
        try page.turn();
    }
    // What each heard of itself: the order among them is that of the timeline's elements.
    const heard = try page.evaluate("['a', 'b', 'c'].map((id) => heard.filter((e) => e[0] === id).slice(0, 4).join(', ')).join('\\n')");
    defer testing.allocator.free(heard);
    try testing.expectEqualStrings(
        \\a begins, a ends, a begins, a ends
        \\b begins, b ends, b begins, b ends
        \\c begins, c ends, c begins, c ends
    , heard);
}

test "parse2_svg_events: an animation in a cycle raises each of its begins once (GitHub #1195)" {
    try helpers.onFreshThread(cycle);
}

/// A timeline that runs: the animation begins with the event that comes to its target, and its end comes.
fn running() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<svg><rect id=r width=9 height=9><set id=a attributeName=fill to=red begin=click dur="10ms" /></rect></svg>';
        \\globalThis.heard = [];
        \\for (const type of ['beginEvent', 'endEvent']) a.addEventListener(type, () => heard.push(type));
    );
    try page.settle();
    try page.run("r.dispatchEvent(new Event('click'));");
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the end of the animation")) {
        const heard = try page.evaluate("heard.join()");
        defer testing.allocator.free(heard);
        if (std.mem.endsWith(u8, heard, "endEvent")) return testing.expectEqualStrings("beginEvent,endEvent", heard);
        try page.turn();
    }
    return error.TheAnimationNeverEnded;
}

test "parse2_svg_events: an animation that waits for a click runs from it (GitHub #1195)" {
    try helpers.onFreshThread(running);
}
