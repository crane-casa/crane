//! The value of an animation that stands still follows what it is written in (GitHub #1598): a keyframe's `50vw` the viewport, its `var()` the
//! custom property, its `50cqw` the container. The animation says nothing of it, for it has not moved; the style says it, as of a value that a
//! rule declares. So each row has two elements beside each other, one whose keyframes give the value and one whose rule does, and they have
//! the same one before and after a change, at once and in the frames after it.
//!
//! (Web Animations 1 5.3.3 computes the keyframes with the element's style as it is. Of these rows Chrome 160 leaves two values as they were,
//! light-dark() and attr() in `content`; Safari 27.3 eight, `rem`, `lh`, a typed attr() and light-dark() among them; Firefox 162 ten, the
//! viewport's units and `rem` among them: wpt-results/lanes/cmds1/evidence/idle/values-three-browsers.txt.)
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");
const Page = helpers.Page;

/// What it is, the property, its value, rules besides, and what changes. In the last: `d` is the document, a frame's of 400 by 300, `f` its
/// frame, `p` the parent of both, `a` the one with the animation and `b` the one with the rule.
const Row = struct { []const u8, []const u8, []const u8, []const u8, []const u8 };
const rows = [_]Row{
    .{ "vw", "width", "50vw", "", "f.width = 600" },
    .{ "vh", "width", "50vh", "", "f.height = 500" },
    .{ "vmin", "width", "50vmin", "", "f.width = 100" },
    .{ "dvw", "width", "50dvw", "", "f.width = 600" },
    .{ "em, the parent's font", "width", "5em", "", "p.style.fontSize = '30px'" },
    .{ "em, their own font", "width", "5em", "", "a.style.fontSize = b.style.fontSize = '30px'" },
    .{ "rem", "width", "5rem", "", "d.documentElement.style.fontSize = '30px'" },
    .{ "lh", "width", "5lh", "", "p.style.lineHeight = '40px'" },
    .{ "rlh", "width", "5rlh", "", "d.documentElement.style.lineHeight = '40px'" },
    .{ "ch", "width", "5ch", "", "p.style.fontSize = '30px'" },
    .{ "ex", "width", "5ex", "", "p.style.fontSize = '30px'" },
    .{ "a custom property of the parent", "width", "var(--w)", "#p { --w: 40px }", "p.style.setProperty('--w', '60px')" },
    .{ "a custom property of the root", "width", "var(--w)", ":root { --w: 40px }", "d.documentElement.style.setProperty('--w', '60px')" },
    .{ "a custom property of their own", "width", "var(--w)", "#a, #b { --w: 40px }", "a.style.setProperty('--w', '60px'); b.style.setProperty('--w', '60px')" },
    .{ "one that a class gives", "width", "var(--w)", "#p { --w: 40px } .on { --w: 60px !important }", "p.className = 'on'" },
    .{ "one that is registered", "width", "calc(var(--n) * 1px)", "@property --n { syntax: '<number>'; inherits: true; initial-value: 5 }", "p.style.setProperty('--n', '60')" },
    .{ "the fallback of one that comes", "width", "var(--none, 40px)", "", "p.style.setProperty('--none', '60px')" },
    .{ "the container's width", "width", "50cqw", "#p { container-type: inline-size; width: 200px }", "p.style.width = '300px'" },
    .{ "the frame's, through a container", "width", "50cqw", "#p { container-type: inline-size; width: 50% }", "f.width = 600" },
    .{ "an attribute", "width", "attr(data-w type(<length>), 40px)", "", "a.dataset.w = b.dataset.w = '60px'" },
    .{ "the parent's own value", "width", "inherit", "#p { width: 200px }", "p.style.width = '300px'" },
    .{ "the color of the text", "background-color", "currentcolor", "#p { color: rgb(1, 2, 3) }", "p.style.color = 'rgb(4, 5, 6)'" },
    .{ "a mix with it", "background-color", "color-mix(in srgb, currentcolor, rgb(0, 0, 0))", "#p { color: rgb(100, 100, 100) }", "p.style.color = 'rgb(200, 200, 200)'" },
    .{ "the color scheme", "background-color", "light-dark(rgb(1, 1, 1), rgb(2, 2, 2))", "#p { color-scheme: light }", "p.style.colorScheme = 'dark'" },
    .{ "a query of the viewport in the value", "width", "if(media(min-width: 500px): 60px; else: 40px)", "", "f.width = 600" },
    .{ "a rule that a query of the viewport brings", "width", "var(--w)", "#p { --w: 40px } @media (min-width: 500px) { #p { --w: 60px } }", "f.width = 600" },
    .{ "a rule that a query of the container brings", "width", "var(--w)", "#p { --w: 40px } #o { container-type: inline-size } @container (min-width: 500px) { #p { --w: 60px } }", "f.width = 700" },
    .{ "a rule that is inserted", "width", "var(--w)", "#p { --w: 40px }", "d.styleSheets[0].insertRule('#p { --w: 60px !important }')" },
    .{ "a sheet that is adopted", "width", "var(--w)", "#p { --w: 40px }", "{ const s = new d.defaultView.CSSStyleSheet(); s.replaceSync('#p { --w: 60px !important }'); d.adoptedStyleSheets = [s]; }" },
    .{ "a font of the parent, relative", "font-size", "2em", "", "p.style.fontSize = '30px'" },
    .{ "a font of the root, relative", "font-size", "2rem", "", "d.documentElement.style.fontSize = '30px'" },
    .{ "a weight that is relative", "font-weight", "bolder", "#p { font-weight: 100 }", "p.style.fontWeight = '700'" },
    .{ "a url of an attribute's", "content", "attr(data-t)", "", "a.dataset.t = b.dataset.t = 'other'" },
    .{ "where they stand among their siblings", "width", "calc(10px * sibling-count())", "", "p.append(d.createElement('i'), d.createElement('i'))" },
};

fn compare() !void {
    var wrong: usize = 0;
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\globalThis.both = () => { const v = e => { const s = frames[0].getComputedStyle(e); return s.getPropertyValue(prop) + (prop == 'width' ? ' ' + e.offsetWidth : ''); }; return v(a) + ' | ' + v(b); };
        \\globalThis.make = (property, value, css, wait) => { document.body.textContent = ''; globalThis.prop = property; globalThis.there = 0; globalThis.f = document.createElement('iframe'); f.width = 400; f.height = 300; f.onload = () => {
        \\  globalThis.d = f.contentDocument; for (const id of ['p', 'a', 'b']) globalThis[id] = d.getElementById(id); there = 1; };
        \\  f.srcdoc = `<!doctype html><style>#o { width: 100% } #p { font-size: 20px } @keyframes k { from, to { ${property}: ${value} } } #a { animation: k 1ms forwards } #b { ${property}: ${value} } ${css}</style><div id=o><div id=p><div id=a>a</div><div id=b>b</div></div></div>`; document.body.append(f); };
        \\globalThis.frame = n => { globalThis.left = n; (function go() { if (left-- > 0) f.contentWindow.requestAnimationFrame(go); })(); };
    );
    for (rows) |row| {
        const what, const property, const value, const css, const change = row;
        const source = try std.fmt.allocPrint(testing.allocator, "make(`{s}`, `{s}`, `{s}`)", .{ property, value, css });
        defer testing.allocator.free(source);
        try page.run(source);
        try until(page, "there == 1 && a.getAnimations().length == 1 && a.getAnimations()[0].playState == 'finished'");
        try page.run("frame(3)");
        try until(page, "left < 0");
        const before = try page.evaluate("both()");
        defer testing.allocator.free(before);
        try page.run(change);
        const at_once = try page.evaluate("both()");
        defer testing.allocator.free(at_once);
        try page.run("frame(3)");
        try until(page, "left < 0");
        const after = try page.evaluate("both()");
        defer testing.allocator.free(after);
        const changed = !std.mem.eql(u8, before, after);
        if (same(before) and same(at_once) and same(after) and changed) continue;
        std.debug.print("{s} ({s}: {s}), animation | rule: before {s}; at once {s}; later {s}{s}\n", .{ what, property, value, before, at_once, after, if (changed) "" else " (nothing has changed)" });
        wrong += 1;
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

fn same(both: []const u8) bool {
    const at = std.mem.indexOf(u8, both, " | ") orelse return false;
    return std.mem.eql(u8, both[0..at], both[at + 3 ..]);
}

fn until(page: Page, source: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(source)) {
        const got = try page.evaluate(source);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, "true")) return;
        _ = try page.browser.runEventLoopBlocking(5);
    }
    return error.NeverHappened;
}

test "the value of an animation that is over follows what it is written in, as a rule's does" {
    try helpers.onFreshThread(compare);
}
