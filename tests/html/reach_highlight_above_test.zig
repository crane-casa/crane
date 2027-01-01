//! What a highlight of an element has from the same highlight of the element above (CSS Pseudo-Elements 4, 3.5), after a change there alone (GitHub #2629).
//!
//! An element that gets a class, by which a rule gives its ::selection a colour and itself nothing, has the same style as before. So nothing in it was made
//! again, and the ::selection of each element in it kept the colour from before for as long as its own element stayed the same. What is kept of a
//! highlight is held against the one above it now, up to the root.
//!
//! - After each change, of a class, an ID, a property or the tree, whoever was read before it, each highlight is the one that a copy of the page has.
//! - Chrome 159 has these values too, and so has Safari 27.3, but where the innermost element alone was read before the class came. Firefox 161 has nothing
//!   from the element above, before the change and after it.
//! - The picture of a page shows its selection by them, from one picture to the next.
//! - Counted: a highlight that is as it was is resolved for nobody.
const std = @import("std");
const builtin = @import("builtin");
const dom = @import("dom");
const html = @import("html");
const interfaces = @import("interfaces");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

const page_script =
    \\const sheet = `.marked::selection { color: rgb(0, 0, 9) } .reads { color: rgb(0, 0, 7) } #named::selection { background-color: rgb(9, 0, 0) } .from::selection { color: var(--x, rgb(0, 9, 0)) }
    \\  .far .near::selection { color: rgb(3, 3, 3) } .more::highlight(one) { color: rgb(4, 4, 4) } .own::selection { color: rgb(5, 5, 5) } .both { margin-left: 1px } .both::selection { color: rgb(6, 6, 6) }`;
    \\globalThis.page = (at = '') => { document.head.innerHTML = '<style></style>'; document.head.firstChild.textContent = sheet; document.documentElement.removeAttribute('style');
    \\  document.body.innerHTML = `<div id=a class="${at}"><p id=b class=reads>x<i id=c>y</i></p><x-box id=d><b id=e>z</b></x-box></div>`; const tree = document.getElementById('d').attachShadow({ mode: 'open', clonable: true }); tree.innerHTML = '<u><slot></slot></u>'; };
    \\globalThis.q = (id) => document.getElementById(id);
    \\const one = (e) => ['::selection', '::highlight(one)'].map((p) => { const s = getComputedStyle(e, p); return s.color + ' on ' + s.backgroundColor; }).join(', ');
    \\globalThis.all = () => ['a', 'b', 'c', 'd', 'e'].map((id) => id + ': ' + one(q(id))).join('\n') + '\nin d: ' + one(q('d').shadowRoot.firstChild);
    \\// Which of them a page has read before the change: all, the innermost, or some that are not beside one another.
    \\globalThis.before = { all, 'the innermost': () => one(q('c')), 'the one in a slot': () => one(q('e')), 'the outermost, and the innermost': () => one(q('a')) + one(q('c')), nobody: () => {} };
    \\globalThis.changes = {
    \\  'a class that comes': ['', () => q('a').classList.add('marked')], 'a class that goes': ['marked', () => q('a').classList.remove('marked')],
    \\  'a class that comes and goes': ['', () => { q('a').classList.add('marked'); one(q('c')); q('a').classList.remove('marked'); }],
    \\  'an ID': ['', () => { q('a').id = 'named'; globalThis.q = (id) => document.getElementById(id === 'a' ? 'named' : id); }],
    \\  'a class for one of two highlights': ['marked', () => q('a').classList.add('more')],
    \\  'a class that gives the element a style too': ['', () => q('a').classList.add('both')],
    \\  'a class of the root, for a rule with two': ['near', () => document.documentElement.classList.toggle('far')],
    \\  'a property that the highlight above reads': ['from', () => document.documentElement.style.setProperty('--x', 'rgb(8, 8, 8)')],
    \\  'a class of the one between': ['marked', () => q('b').classList.add('own')],
    \\  'a rule that comes': ['', () => document.styleSheets[0].insertRule('#a::selection { color: rgb(2, 2, 2) }')],
    \\  'another parent': ['marked', () => document.body.append(q('b'))],
    \\  'a parent that has one': ['', () => { const to = document.createElement('div'); to.className = 'marked'; document.body.append(to); to.append(q('a')); }],
    \\};
    \\globalThis.bad = [];
    \\for (const [who, read] of Object.entries(before)) for (const [what, [at, change]] of Object.entries(changes)) {
    \\  globalThis.q = (id) => document.getElementById(id); document.documentElement.className = ''; page(at); read(); change(); const kept = all();
    \\  document.body.replaceChildren(...[...document.body.childNodes].map((n) => n.cloneNode(true))); const anew = all();
    \\  if (kept !== anew) bad.push(`${what}, ${who} read before:\n${kept}\nand in a copy\n${anew}`);
    \\}
;

fn asInACopy() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_script);
    const said = try page.evaluate("bad.length + ' of ' + Object.keys(before).length * Object.keys(changes).length + ' differ' + bad.slice(0, 2).map((b) => '\\n' + b).join('')");
    defer a.free(said);
    try std.testing.expectEqualStrings("0 of 60 differ", said);
}

test "each highlight is the one that a copy of the page has, whoever was read before a change of the one above (GitHub #2629)" {
    try helpers.onFreshThread(asInACopy);
}

fn colours() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(page_script);
    for ([_][2][]const u8{
        .{ "", "rgb(0, 0, 0) rgb(0, 0, 7) rgb(0, 0, 7) | rgb(0, 0, 9) rgb(0, 0, 9) rgb(0, 0, 9)" },
        .{ "marked", "rgb(0, 0, 9) rgb(0, 0, 9) rgb(0, 0, 9) | rgb(0, 0, 0) rgb(0, 0, 7) rgb(0, 0, 7)" },
    }) |case| {
        const source = try std.fmt.allocPrint(a, "page('{s}'); (() => {{ const of = () => ['a', 'b', 'c'].map((id) => getComputedStyle(document.getElementById(id), '::selection').color).join(' '); const was = of(); document.getElementById('a').classList.toggle('marked'); return was + ' | ' + of(); }})()", .{case[0]});
        defer a.free(source);
        const said = try page.evaluate(source);
        defer a.free(said);
        try std.testing.expectEqualStrings(case[1], said);
    }
}

test "the ::selection below an element that gets a class or loses one has the colour of the one above (GitHub #2629)" {
    try helpers.onFreshThread(colours);
}

/// How many styles were made in the page's document.
fn stylesMade(page: helpers.Page) !u64 {
    return dom.animations.effect_stack.nextStyleSerial((page.browser.current_context.?.document_instance orelse return error.NoDocument).ctx);
}

fn madeForNobody() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run("document.head.innerHTML = '<style>.marked::selection { color: red } .plain { opacity: .5 }</style>'; document.body.innerHTML = '<div>'.repeat(50) + '<i id=at>x</i>'; globalThis.look = () => getComputedStyle(at, '::selection').color; look();");
    const first = try stylesMade(page);
    try page.run("for (let i = 0; i < 10; i++) look();");
    const again = try stylesMade(page) - first;
    // (The count is asked of the source of the numbers, and takes one.)
    errdefer std.debug.print("{d} styles for ten reads of a highlight that is as it was\n", .{again});
    try std.testing.expectEqual(@as(u64, 1), again);
    // One in the middle: its own style, its highlight and the 25 below it, and none above.
    const before = try stylesMade(page);
    try page.run("let e = document.getElementById('at'); for (let i = 0; i < 25; i++) e = e.parentNode; e.className = 'marked'; if (look() !== 'rgb(255, 0, 0)') throw new Error(look());");
    const made = try stylesMade(page) - before;
    errdefer std.debug.print("{d} styles for a class of the 25th element above\n", .{made});
    try std.testing.expect(made <= 30);
}

test "a highlight that is as it was is not made again, and one above that is another has those below it made alone" {
    try helpers.onFreshThread(madeForNobody);
}

/// What a picture of the page is made of now.
fn pictureOf(page: helpers.Page) ![]u8 {
    const window = page.browser.traversableWindow(page.browser.hostTraversableId() orelse return error.NoPage) orelse return error.NoPage;
    var picture = (try html.page_picture.of(try interfaces.Window.get_document(window), .{ .width = 200, .height = 150 }, a)) orelse return error.NoPicture;
    defer picture.deinit();
    var out: std.Io.Writer.Allocating = .init(a);
    errdefer out.deinit();
    try platform.display_list.write(&picture.list.list, &out.writer);
    return out.toOwnedSlice();
}

fn picturesShowIt() !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>body { margin: 0; font: 20px/20px monospace } .marked::selection { background-color: rgb(0, 200, 0); color: rgb(0, 0, 9) }</style>';
        \\document.body.innerHTML = '<div id=a><p id=b>one <i>two</i></p><p>three</p></div>'; globalThis.select = () => getSelection().selectAllChildren(document.body); select();
    );
    // (Two of each: the second has what the first one found.)
    a.free(try pictureOf(page));
    const plain = try pictureOf(page);
    defer a.free(plain);
    for ([_][]const u8{ "document.getElementById('a').className = 'marked';", "document.getElementById('a').className = '';" }) |change| {
        try page.run(change);
        a.free(try pictureOf(page));
        const kept = try pictureOf(page);
        defer a.free(kept);
        try page.run("document.body.replaceChildren(document.body.firstChild.cloneNode(true)); select();");
        const anew = try pictureOf(page);
        defer a.free(anew);
        try std.testing.expectEqualStrings(anew, kept);
        try std.testing.expectEqual(std.mem.endsWith(u8, change, "'';"), std.mem.eql(u8, plain, kept));
    }
}

test "the picture of a selection has the colours of a class that comes to an element around it, and goes" {
    try helpers.onFreshThread(picturesShowIt);
}
