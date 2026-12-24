//! Where an animation of a value with no middle (a boolean, a keyword, a string) goes from `from` to `to` under calcMode="spline" with
//! keyTimes: where the eased progress passes the half, as in Chrome 160 and Safari 27.3 (GitHub #142). And a values list has the value of
//! a key time at that time, whatever the time's last bit.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

fn switches() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const NS = 'http://www.w3.org/2000/svg', made = [];
        \\const kinds = [
        \\  ['feConvolveMatrix', 'preserveAlpha', ['false', 'true', 'false'], e => String(e.preserveAlpha.animVal)],
        \\  ['linearGradient', 'gradientUnits', ['userSpaceOnUse', 'objectBoundingBox', 'userSpaceOnUse'], e => ['', 'userSpaceOnUse', 'objectBoundingBox'][e.gradientUnits.animVal]],
        \\  ['feFlood', 'result', ['A', 'B', 'C'], e => e.result.animVal],
        \\  ['rect', 'class', ['A', 'B', 'C'], e => e.className.animVal],
        \\  ['rect', 'visibility', ['hidden', 'collapse', 'visible'], e => getComputedStyle(e).visibility],
        \\];
        \\const late = '1 0 1 0', early = '0 1 0 1';
        \\// The time that each comes first to the second value, of the times that it is asked at.
        \\const cases = [
        \\  ['from-to, late', { calcMode: 'spline', keyTimes: '0;1', keySplines: late }, 2, 9.95],
        \\  ['from-to, early', { calcMode: 'spline', keyTimes: '0;1', keySplines: early }, 2, 0.15],
        \\  ['to, late', { calcMode: 'spline', keyTimes: '0;1', keySplines: late }, 1, 9.95],
        \\  ['from-to, no keyTimes', { calcMode: 'spline', keySplines: late }, 2, 5.1],
        \\  ['from-to, linear', { keyTimes: '0;1' }, 2, 5.1],
        \\  ['values, spline', { calcMode: 'spline', keyTimes: '0;.7;1', keySplines: late + ';' + early }, 3, 7],
        \\  ['values, linear', { keyTimes: '0;.7;1' }, 3, 7],
        \\];
        \\for (const [what, attributes, count, want] of cases) for (const [tag, name, values, read] of kinds) {
        \\  const svg = document.createElementNS(NS, 'svg'), e = document.createElementNS(NS, tag), n = document.createElementNS(NS, 'animate');
        \\  const given = count === 3 ? { values: values.join(';') } : count === 2 ? { from: values[0], to: values[1] } : { to: values[1] };
        \\  for (const [k, v] of Object.entries({ attributeName: name, dur: '10s', fill: 'freeze', ...attributes, ...given })) n.setAttribute(k, v);
        \\  if (count === 1) e.setAttribute(name, values[0]);
        \\  e.append(n), svg.append(e), document.body.append(svg);
        \\  made.push({ what: what + ', ' + name, svg, want, first: values[0], second: values[1], read: () => read(e), at: null, failed: null });
        \\}
    );
    try page.settle();
    try page.run("for (const m of made) m.svg.pauseAnimations();");
    for ([_][]const u8{ "0", ".05", ".15", "1", "4.9", "5", "5.1", "6.9", "7", "9.8", "9.95", "9.99" }) |time| {
        const seek = try std.fmt.allocPrint(testing.allocator, "for (const m of made) m.svg.setCurrentTime({s});", .{time});
        defer testing.allocator.free(seek);
        try page.run(seek);
        try page.settle();
        const look = try std.fmt.allocPrint(testing.allocator, "for (const m of made) {{ const v = m.read(); if (m.at === null && v !== m.first) m.at = v === m.second ? {s} : v; }}", .{time});
        defer testing.allocator.free(look);
        try page.run(look);
    }
    const said = try page.evaluate("made.filter(m => m.at !== m.want).map(m => m.what + ': ' + m.at + ', not ' + m.want).join('\\n')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("", said);
}

test "calcMode spline eases where a value with no middle switches, and a key time's value comes at that time (GitHub #142)" {
    try helpers.onFreshThread(switches);
}
