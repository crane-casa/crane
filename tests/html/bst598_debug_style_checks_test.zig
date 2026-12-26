//! Lane bst598 (GitHub #1578): two checks of a Debug build that ended it where nothing was wrong.
//!
//! After a selection that looked at some elements, a Debug build looks at all of them and ends where one uses a picture that nobody asked for. An update of
//! the styles goes to nothing that a closed details holds (GitHub #1101), as in Chrome, whose contents of one are locked, so a picture there is asked for when
//! the details is opened: Chrome 160 does the same with all that comes later than its one look, a second after the load. Firefox 162 and Safari 27.0.1 ask for
//! it at once. "To a large extent" such contents "do not update their styles at all unless explicitly requested by script" (CSS Containment 2, 4).
//!
//! And after a script's read of one style that began where the read before it had left off, a Debug build looks whether what is above still stands. The read may
//! begin an animation itself, after which each animated element above it has other values: the next read sees that, and this one has nothing wrong.
//!
//! - Guarded: each way in which a picture comes into a closed details, on a page with an animation and on one without: none is asked for before it is opened, and
//!   each is then. The same at random, with a picture of its own for each element, open details and closed ones: whatever is shown has been asked for.
//! - Guarded: an element's style whose read begins its animation, below one that has an animation, behind six reads from the same inputs.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");

const Page = helpers.Page;

fn expect(page: Page, source: []const u8, want: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    if (std.mem.eql(u8, want, got)) return;
    std.debug.print("{s}\n  answered {s}, not {s}\n", .{ source, got, want });
    return error.TestExpectedEqual;
}

/// How many pictures the page's styles asked for.
fn pictures(page: Page) !usize {
    const engine = dom.style.hooks.engineOf(page.browser.current_context.?.document_instance.?) orelse return error.NoStyleEngine;
    return (engine.resourceState() orelse return error.NoSelection).cache.count();
}

/// `change` in a task of its own, with the frame that it brings.
fn after(page: Page, change: []const u8) !void {
    const script = try std.fmt.allocPrint(testing.allocator, "setTimeout(() => {{ {s}; }}, 0);", .{change});
    defer testing.allocator.free(script);
    try page.run(script);
    try page.settle();
}

/// What comes into a closed details, and the details that shows it.
const changes = [_][2][]const u8{
    .{ "box.append(details('<p class=p0>x</p>', 'd0'))", "d0" },
    .{ "d1.append(element('p', 'p1'))", "d1" },
    // Into what came before, whose own way to the root the last update went.
    .{ "one.append(element('b', 'p2')); requestAnimationFrame(() => one.firstElementChild.append(element('i', 'p3')))", "d1" },
    .{ "two.className = 'p4'", "d2" },
    .{ "three.style.backgroundImage = picture(5)", "d3" },
    .{ "four.className = 'g6'", "d4" },
    .{ "box.className = 'on'", "d5" },
    .{ "d6.append(box.lastElementChild)", "d6" },
    .{ "inner.append(element('p', 'p9'))", "outer" },
};

fn whenItIsOpened(comptime sheet: []const u8) !void {
    const page = try Page.open();
    defer page.close();
    try page.run("globalThis.picture = (n) => 'url(data:image/png;base64,AAA' + n + ')'; document.head.innerHTML = '<style>" ++ sheet ++ "' + [0, 1, 2, 3, 4, 8, 9].map((n) => '.p' + n + ' { background-image: ' + picture(n) + ' }').join('') + '.g6::before { content: \"g\"; background-image: ' + picture(6) + ' } .on .o7 { background-image: ' + picture(7) + ' }</style>';");
    try page.run(
        \\globalThis.element = (name, names) => Object.assign(document.createElement(name), { className: names, textContent: 'x' });
        \\globalThis.details = (html, id) => Object.assign(document.createElement('details'), { id, innerHTML: '<summary>s</summary>' + html });
        \\document.body.innerHTML = '<div id=box></div>'; box.append(details('', 'd1'), details('<p id=two>x</p>', 'd2'), details('<div><p id=three>x</p></div>', 'd3'), details('<p id=four>x</p>', 'd4'), details('<p class=o7>x</p>', 'd5'), details('', 'd6'), details('<details open><summary>s</summary><div id=inner>x</div></details>', 'outer'));
        \\d1.insertAdjacentHTML('beforeend', '<div id=one>x</div>');
    );
    // (The last of them is the one that is moved: `p8`.)
    try after(page, "box.append(element('p', 'p8'))");
    var asked: usize = 1;
    try testing.expectEqual(asked, try pictures(page));
    for (changes) |change| {
        errdefer std.debug.print("{s}\n", .{change[0]});
        try after(page, change[0]);
        try testing.expectEqual(asked, try pictures(page));
    }
    // d1 has three of them.
    for ([_][]const u8{ "d0", "d1", "d2", "d3", "d4", "d5", "d6", "outer" }, [_]usize{ 1, 3, 1, 1, 1, 1, 0, 1 }) |id, more| {
        errdefer std.debug.print("{s} is opened\n", .{id});
        var buffer: [64]u8 = undefined;
        try after(page, try std.fmt.bufPrint(&buffer, "{s}.open = true", .{id}));
        asked += more;
        try testing.expectEqual(asked, try pictures(page));
    }
    // Closed again, and another class in it.
    try after(page, "d2.open = false");
    try after(page, "two.className = 'p4 late'; document.head.insertAdjacentHTML('beforeend', '<style>.late.late { background-image: ' + picture('Z') + ' }</style>')");
    try after(page, "d2.open = true");
    try testing.expectEqual(asked + 1, try pictures(page));
}

fn onAnyPage() !void {
    try whenItIsOpened("");
    try whenItIsOpened("@keyframes x { to { opacity: 0.3 } } .moves { animation: x 1s } ");
}

test "bst598 debug checks: a picture that comes into a closed details is asked for when the details is opened" {
    try helpers.onFreshThread(onAnyPage);
}

const random_page =
    \\let state = 20261225, pictures = 0; globalThis.rand = (n) => { state = (Math.imul(state, 1664525) + 1013904223) >>> 0; return (state >>> 8) % n; };
    \\const sheet = new CSSStyleSheet(), one = () => `url(data:image/png;base64,${btoa(String(1000 + ++pictures))})`;
    \\sheet.replaceSync(Array.from({ length: 800 }, (_, n) => `.p${n} { background-image: ${one()} } .g${n}::before { content: "g"; background-image: ${one()} } .on${n} .in${n} { background-image: ${one()} }`).join('') + '.none { display: none }');
    \\document.adoptedStyleSheets = [sheet];
    \\let names = 0; const root = document.body, all = () => [root, ...root.querySelectorAll('*')], any = (list) => list[rand(list.length)];
    \\const make = () => { const e = document.createElement(['p', 'div', 'span', 'details', 'details', 'summary'][rand(6)]); if (rand(3)) e.className = ['p', 'g'][rand(2)] + names++ % 800; e.append('x'); return e; };
    \\globalThis.step = () => { const e = any(all()); switch (rand(9)) {
    \\  case 0: case 1: case 2: { const n = make(); if (rand(2)) n.append(make()); e.append(n); break; }
    \\  case 3: if (e !== root) e.remove(); break;
    \\  case 4: { const n = names++ % 800; e.className = 'on' + n; any([e, ...e.querySelectorAll('*')]).classList.add('in' + n); break; }
    \\  case 5: if (e !== root) e.className = ['p', 'g'][rand(2)] + names++ % 800; break;
    \\  case 6: { const d = any([...root.querySelectorAll('details'), root]); if (d !== root) d.open = !d.open; break; }
    \\  case 7: { const to = any(all()); if (e !== root && !e.contains(to)) to.append(e); break; }
    \\  case 8: if (e !== root) { if (rand(2)) e.style.backgroundImage = one(); else e.classList.toggle('none'); } break;
    \\} if (!rand(6)) root.offsetWidth; if (!rand(6)) getComputedStyle(any(all())).color; };
;

fn atRandom() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(random_page);
    try page.settle();
    // The check of a Debug build is this test's: it ends the process at a picture that is shown and was not asked for.
    for (0..300) |_| try after(page, "for (let k = rand(3); k >= 0; k--) step()");
    try testing.expect(try pictures(page) > 50);
}

test "bst598 debug checks: 300 random changes with a picture of its own for each leave none that is shown unasked for" {
    try helpers.onFreshThread(atRandom);
}

fn animationBeginsInARead() !void {
    const page = try Page.open();
    defer page.close();
    try page.run("document.head.innerHTML = '<style>p { animation: x 1s infinite } @keyframes x { to { opacity: 0.3 } }</style>'; document.body.innerHTML = '<div id=box></div>'; globalThis.answer = 'none';");
    try page.settle();
    try page.run(
        \\requestAnimationFrame(() => requestAnimationFrame(() => {
        \\  const above = document.createElement('p'), last = document.createElement('p'); for (let i = 0; i < 6; i++) above.append(document.createElement('span')); above.append(last); box.append(above);
        \\  const of = (e) => getComputedStyle(e).display + ' ' + e.getAnimations().length, said = [getComputedStyle(above).display]; for (const e of above.children) said.push(getComputedStyle(e).display);
        \\  said.push(of(last), of(above)); box.replaceChildren(); answer = said.join();
        \\}));
    );
    try page.settle();
    try expect(page, "answer", "block,inline,inline,inline,inline,inline,inline,block,block 1,block 1");
}

test "bst598 debug checks: a read that begins an animation is right about the animated elements above it" {
    try helpers.onFreshThread(animationBeginsInARead);
}
