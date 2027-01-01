//! Groups of a view transition in the group of an element around theirs, by `view-transition-group` (CSS View Transitions 2 3.3; GitHub #2507).
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

fn expect(page: helpers.Page, want: []const u8, source: []const u8) !void {
    const said = try page.evaluate(source);
    defer testing.allocator.free(said);
    errdefer std.debug.print("{s}\n", .{source});
    try testing.expectEqualStrings(want, said);
}

const begin =
    \\document.head.innerHTML = '<style>body { margin: 0 } :root { view-transition-name: none } #a { view-transition-name: a; view-transition-group: contain; position: absolute; left: 30px; top: 20px; width: 100px; height: 80px; border: 5px solid red; border-left-width: 12px; border-radius: 9px } #a.u { left: 60px; border-width: 25px 15px 5px 20px; border-radius: 30px } #b { view-transition-name: b; width: 20px; height: 20px; margin: 7px } #c { width: 5px; height: 5px } ::view-transition-group(*) { animation-duration: 10s; animation-delay: -5s; animation-play-state: paused; animation-timing-function: linear }</style><style id=more></style>';
    \\const root = document.documentElement; globalThis.inside = '<div id=a><div id=b><div id=c></div></div></div>';
    \\globalThis.of = (pseudo, ...names) => names.map((name) => getComputedStyle(root, `::view-transition${pseudo}`)[name]).join(' ');
    \\globalThis.place = (name) => { const it = new DOMMatrix(of(`-group(${name})`, 'transform')); return [it.e, it.f].join(); };
    \\globalThis.show = (style, body, update) => { document.activeViewTransition?.skipTransition(); more.textContent = style; document.body.innerHTML = body; document.startViewTransition(update ?? (() => {})); };
    \\globalThis.all = () => ['a', 'b', 'c'].map((name) => `${place(name)} ${of(`-group-children(${name})`, 'width') !== 'auto'}`).join(' ');
;

fn stands() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(begin);
    // Halfway. The inner one does not move in the outer one, whose edges go along with it.
    try page.run("show('', inside, () => { a.className = 'u'; });");
    try page.settle();
    try expect(page, "7,7|126px 100px|100px 80px|15px 10px 5px 16px|19.5px|solid rgba(0, 0, 0, 0) -5s", "[place('b'), of('-group(a)', 'width', 'height'), of('-group-children(a)', 'width', 'height'), of('-group-children(a)', 'borderWidth'), of('-group-children(a)', 'borderTopLeftRadius'), of('-group-children(a)', 'borderTopStyle', 'borderTopColor', 'animationDelay')].join('|')");
    // It inherits from there, and is in its tree for getAnimations() and `:only-child`.
    try page.run("more.textContent = '::view-transition-group(a) { color: rgb(1, 2, 3) } ::view-transition-group(a):only-child { text-align: right } ::view-transition-image-pair(a):only-child, ::view-transition-image-pair(b):only-child { text-align: center }';");
    try expect(page, "rgb(1, 2, 3) right right|right|center", "[of('-group(b)', 'color', 'textAlign') + ' ' + of('-group(a)', 'textAlign'), of('-image-pair(a)', 'textAlign'), of('-image-pair(b)', 'textAlign')].join('|')");
    try expect(page, "group(a) group(b) group-children(a)", "[...new Set(root.getAnimations({ subtree: true, pseudoElement: '::view-transition-group(a)' }).map((it) => it.effect.pseudoElement.replace('::view-transition-', '')))].filter((it) => it.startsWith('group')).sort().join(' ')");
    try page.run("document.activeViewTransition.skipTransition();");
    try expect(page, "auto auto", "of('-group(b)', 'width') + ' ' + of('-group-children(a)', 'width')");
    // Turned by a quarter, and the inner one with it.
    try page.run("show('#a.u { transform: rotate(90deg) }', inside, () => { a.className = 'u'; });");
    try page.settle();
    try expect(page, "1 0 7 7", "{ const it = new DOMMatrix(of('-group(b)', 'transform')); [it.a, it.b, it.e, it.f].map((one) => Math.round(one * 1000) / 1000 + 0).join(' ') }");
}

test "the group of a view transition that is in another one is counted from its padding box (GitHub #2507)" {
    try helpers.onFreshThread(stands);
}

/// Level 2 12.5.4.3 "used group name". `a` is at 42, 25 by its padding box, `b` 7 px in that, and `c` at the corner of `b`.
fn resolves() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(begin);
    const named = "#c { view-transition-name: c }";
    for ([_]struct { []const u8, []const u8 }{
        // Nothing is said by the inner two: both in the one that contains.
        .{ "", "30,20 true 7,7 false 7,7 false" },
        .{ "#b { view-transition-group: nearest } #c { view-transition-group: nearest }", "30,20 true 7,7 true 0,0 false" },
        .{ "#a { view-transition-group: normal } #c { view-transition-group: nearest }", "30,20 false 49,32 true 0,0 false" },
        // One that says `nearest` or a name contains as `contain` does.
        .{ "#b { view-transition-group: nearest }", "30,20 true 7,7 true 0,0 false" },
        .{ "#a { view-transition-group: normal } #b { view-transition-group: contain }", "30,20 false 49,32 true 0,0 false" },
        // By name: past the one that contains; and of one that is not around it, in none.
        .{ "#b { view-transition-group: contain } #c { view-transition-group: a }", "30,20 true 7,7 false 7,7 false" },
        .{ "#c { view-transition-group: zzz }", "30,20 true 7,7 false 49,32 false" },
        .{ "#c { view-transition-group: c }", "30,20 true 7,7 false 49,32 false" },
        .{ "#c { view-transition-group: none }", "30,20 true 7,7 false 49,32 false" },
    }) |case| {
        const source = try std.fmt.allocPrint(testing.allocator, "show('{s} {s}', inside);", .{ named, case[0] });
        defer testing.allocator.free(source);
        try page.run(source);
        try page.settle();
        errdefer std.debug.print("{s}\n", .{case[0]});
        try expect(page, case[1], "all()");
    }
    // One that is gone stays in the group that it was in, and goes along with it; and where the group is new the way goes from where the page had it.
    try page.run("show('', inside, () => { b.remove(); a.style.left = '300px'; });");
    try page.settle();
    try expect(page, "7,7 true", "place('b') + ' ' + (of('-group-children(a)', 'width') !== 'auto')");
    try page.run("show('::view-transition-group(*) { animation-delay: 0s !important }', '<div id=b></div>', () => { document.body.innerHTML = inside; });");
    try page.settle();
    try expect(page, "-35,-18", "place('b')");
}

test "view-transition-group says in which group another one is (GitHub #2507)" {
    try helpers.onFreshThread(resolves);
}
