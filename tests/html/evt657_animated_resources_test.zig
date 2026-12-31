//! The images, the SVG documents and the web fonts that an animation brings to a style are asked for as its value comes to use them, and
//! an animation that can bring none has no style read for it (GitHub #1327, #1322).
//!
//! CSS Values 4, 4.5.4 fetches a style image when a style that uses it applies, and Web Animations 1, 5.4.5 makes the value of the
//! effect stack the property's value for as long as an effect is in effect. Chrome 160 and Firefox 162 ask for both images of a
//! `@keyframes { from { background-image: url(a.png) } to { background-image: url(b.png) } }`; Crane asked for neither: an
//! animation's progress was no change that a selection looks for, and the values of keyframes were parsed with no base URL. And at
//! each frame that something else brought, it resolved the style of every animated element of the tab to look for images in it, of
//! 226 that turned and faded without end on one page.
//!
//! What this file pins:
//! - each property that can name one, in a sheet's keyframes and in a script's, at the time that the value has it and not before;
//! - what is below an animated element, where the value is inherited or the element is displayed by it;
//! - the image of the style under an animation, once that is over;
//! - the base URL: a sheet's own for its keyframes, the document's for animate();
//! - what one selection reads beside two hundred animated elements that can bring nothing;
//! - 300 random changes of animations and of the tree: a Debug build looks at every element after each selection, and fails at one
//!   whose image or face was not asked for.
//!
//! Every animation here is paused and moved by hand, so no order depends on how long a machine takes.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const dom = @import("dom");
const helpers = @import("edges_node_holders_helpers.zig");
const resource_loading = dom.style.engine.resource_loading;

const Page = helpers.Page;

fn documentOf(page: Page) *runtime.Instance {
    return page.browser.current_context.?.document_instance.?;
}

fn stateOf(page: Page) !?*resource_loading.State {
    return (dom.style.hooks.engineOf(documentOf(page)) orelse return error.NoStyleEngine).resourceState();
}

/// The letters that the addresses of what the page's styles asked for end with, each once, in order.
fn asked(page: Page, buffer: *[26]u8) ![]const u8 {
    var seen: [26]bool = @splat(false);
    if (try stateOf(page)) |state| {
        var images = state.cache.entries.keyIterator();
        while (images.next()) |key| seen[key.url[key.url.len - 1] - 'A'] = true;
        var documents = state.svg.entries.keyIterator();
        while (documents.next()) |key| seen[key.url[key.url.len - 1] - 'A'] = true;
    }
    var len: usize = 0;
    for (seen, 'A'..) |is, letter| if (is) {
        buffer[len] = @intCast(letter);
        len += 1;
    };
    return buffer[0..len];
}

fn expectAsked(page: Page, want: []const u8, name: []const u8, when: []const u8) !void {
    var buffer: [26]u8 = undefined;
    const got = try asked(page, &buffer);
    if (std.mem.eql(u8, want, got)) return;
    std.debug.print("{s}, {s}: asked for \"{s}\", not \"{s}\"\n", .{ name, when, got, want });
    return error.TestExpectedEqual;
}

/// url(A) is a picture and url(A#f) an element of an SVG document; `show` gives the page a sheet and a body, and `at` moves every
/// animation of it to a time, in a task of its own.
const given =
    \\globalThis.linked = (text) => text.replace(/url\(([A-Z])(#f)?\)/g, (_, name, f) => f ? `url(data:image/svg+xml,${name}#f)` : `url(data:image/png;base64,AAA${name})`);
    \\globalThis.show = (sheet, body) => { document.head.innerHTML = sheet && '<style>' + linked(sheet) + '</style>'; document.body.innerHTML = linked(body); };
    \\globalThis.all = () => document.getAnimations();
    \\globalThis.at = (time) => setTimeout(() => { for (const a of all()) { a.pause(); a.currentTime = time; } }, 0);
    \\globalThis.two = (property, a = 'url(A)', b = 'url(B)') => `@keyframes k { 0%, 49% { ${property}: ${a} } 50%, 100% { ${property}: ${b} } }`;
;

const Case = struct {
    name: []const u8,
    /// What makes the page: `show(...)`, and an animation of one second.
    page: []const u8,
    /// Asked for at the start, and once the animation is at three quarters of its time.
    first: []const u8 = "A",
    then: []const u8 = "AB",
};

const plain = "#t { animation: k 1s paused }";
const box = "'<div id=t>x</div>'";

const of_sheets = [_]Case{
    .{ .name = "background-image", .page = "show(two('background-image') + '" ++ plain ++ "', " ++ box ++ ")" },
    .{ .name = "background", .page = "show(two('background') + '" ++ plain ++ "', " ++ box ++ ")" },
    .{ .name = "border-image-source", .page = "show(two('border-image-source') + '" ++ plain ++ "', " ++ box ++ ")" },
    .{ .name = "shape-outside", .page = "show(two('shape-outside') + '#t { float: left; animation: k 1s paused }', " ++ box ++ ")" },
    .{ .name = "mask-image", .page = "show(two('mask-image') + '" ++ plain ++ "', " ++ box ++ ")" },
    .{ .name = "filter", .page = "show(two('filter', 'url(A#f)', 'url(B#f)') + '" ++ plain ++ "', " ++ box ++ ")" },
    .{ .name = "clip-path", .page = "show(two('clip-path', 'url(A#f)', 'url(B#f)') + '" ++ plain ++ "', " ++ box ++ ")" },
    .{ .name = "cursor", .page = "show(two('cursor', 'url(A), auto', 'url(B), auto') + '" ++ plain ++ "', " ++ box ++ ")" },
    .{ .name = "list-style-image of a list item", .page = "show(two('list-style-image') + '" ++ plain ++ "', '<ul><li id=t>x</li></ul>')" },
    .{ .name = "fill of a shape", .page = "show(two('fill', 'url(A#f)', 'url(B#f)') + '" ++ plain ++ "', '<svg><rect id=t width=9 height=9 /></svg>')" },
    .{ .name = "marker-start of a path", .page = "show(two('marker-start', 'url(A#f)', 'url(B#f)') + '" ++ plain ++ "', '<svg><path id=t d=\"M0 0L9 9\"/></svg>')" },
    .{ .name = "a custom property", .page = "show(two('--x') + '#t { background-image: var(--x); animation: k 1s paused }', " ++ box ++ ")" },
    .{ .name = "content of a ::before", .page = "show(two('content') + '#t::before { content: \"x\"; animation: k 1s paused }', " ++ box ++ ")" },
    .{ .name = "background-image of an ::after", .page = "show(two('background-image') + '#t::after { content: \"x\"; animation: k 1s paused }', " ++ box ++ ")" },
    .{ .name = "display from none to block", .page = "show(two('display', 'none', 'block') + '#t { background-image: url(A); animation: k 1s paused }', " ++ box ++ ")", .first = "", .then = "A" },
    .{ .name = "display from contents to block", .page = "show(two('display', 'contents', 'block') + '#t { background-image: url(A); animation: k 1s paused }', " ++ box ++ ")", .first = "", .then = "A" },
};

const of_scripts = [_]Case{
    .{ .name = "animate() on a page with no sheet", .page = "show('', " ++ box ++ "); t.animate({ backgroundImage: [linked('url(A)'), linked('url(B)')] }, 1000)" },
    .{ .name = "animate(), keyframe by keyframe", .page = "show('p { color: red }', " ++ box ++ "); t.animate([{ background: linked('url(A)') }, { background: linked('url(B)') }], 1000)" },
    .{ .name = "animate() of a pseudo-element", .page = "show('#t::before { content: \"x\" }', " ++ box ++ "); t.animate({ backgroundImage: [linked('url(A)'), linked('url(B)')] }, { duration: 1000, pseudoElement: '::before' })" },
    .{ .name = "setKeyframes()", .page = "show('', " ++ box ++ "); t.animate({ opacity: [0, 1] }, 1000).effect.setKeyframes({ backgroundImage: [linked('url(A)'), linked('url(B)')] })" },
    .{ .name = "a new KeyframeEffect", .page = "show('', " ++ box ++ "); new Animation(new KeyframeEffect(t, { backgroundImage: [linked('url(A)'), linked('url(B)')] }, 1000)).play()" },
    .{
        .name = "a transition",
        .page = "show('#t { background-image: url(A); transition: background-image 1s allow-discrete } #t.o { background-image: url(B) }', " ++ box ++ "); getComputedStyle(t).color; t.className = 'o'; getComputedStyle(t).color",
    },
};

/// An image that a var() of a keyframe stands for: the page is looked at in each frame for as long as one may, and for no longer (GitHub #1269).
const of_names = [_]Case{
    .{ .name = "a var() that stands for an image", .page = "show(two('background', 'var(--a)', 'var(--b)') + '#t { --a: url(A); --b: url(B); animation: k 1s paused }', " ++ box ++ ")" },
    .{ .name = "one of the root's", .page = "show(two('background', 'var(--a)', 'var(--b)') + ':root { --a: red; --b: url(B) } #t { animation: k 1s paused }', " ++ box ++ ")", .first = "", .then = "B" },
    .{ .name = "a var() with an image in place of it", .page = "show(two('background', 'red', 'var(--none, url(B))') + '" ++ plain ++ "', " ++ box ++ ")", .first = "", .then = "B" },
    .{ .name = "a var() in the place of another", .page = "show(two('background', 'red', 'var(--none, var(--b))') + ':root { --b: url(B) } " ++ plain ++ "', " ++ box ++ ")", .first = "", .then = "B" },
    .{ .name = "a var() of a colour, and what the parent has in place of it", .page = "show(two('background-image', 'none', 'var(--none, inherit)') + 'body { background-image: url(B) } " ++ plain ++ "', " ++ box ++ ")", .first = "B", .then = "B" },
    .{ .name = "a name that comes to stand for an image", .page = "show(two('background', 'red', 'var(--b)') + ':root { --b: blue } " ++ plain ++ "', " ++ box ++ "); at(600); requestAnimationFrame(() => requestAnimationFrame(() => { document.documentElement.style.setProperty('--b', linked('url(B)')) }))", .first = "B", .then = "B" },
    .{ .name = "a name that another animation moves", .page = "show(two('background', 'red', 'var(--b)') + '@keyframes m { 0%, 49% { --b: blue } 50%, 100% { --b: url(B) } } body { animation: m 1s paused } " ++ plain ++ "', " ++ box ++ ")", .first = "", .then = "B" },
    .{ .name = "a name of a pseudo-element's own", .page = "show(two('background', 'red', 'var(--b)') + '#t { --b: blue } #t::before { content: \"x\"; --b: url(B); animation: k 1s paused }', " ++ box ++ ")", .first = "", .then = "B" },
};

/// What is below the element that is animated.
const of_descendants = [_]Case{
    .{ .name = "list-style-image of a list", .page = "show(two('list-style-image') + '" ++ plain ++ "', '<ul id=t><li>x</li></ul>')" },
    .{ .name = "fill of a group", .page = "show(two('fill', 'url(A#f)', 'url(B#f)') + '" ++ plain ++ "', '<svg><g id=t><rect width=9 height=9 /></g></svg>')" },
    .{ .name = "a custom property above", .page = "show(two('--x') + '" ++ plain ++ " b { display: block; background-image: var(--x) }', '<div id=t><i><b>x</b></i></div>')" },
    .{ .name = "display above", .page = "show(two('display', 'none', 'block') + '" ++ plain ++ " b { display: block; background-image: url(A) }', '<div id=t><i><b>x</b></i></div>')", .first = "", .then = "A" },
    .{ .name = "a custom property above a slot", .page = "show(two('--x') + '#t { animation: k 1s paused } b { background-image: var(--x) }', '<div id=t></div>'); t.innerHTML = '<div id=host><b>x</b></div>'; host.attachShadow({ mode: 'open' }).innerHTML = '<p><slot></slot></p>'" },
    .{ .name = "a custom property inside a shadow tree", .page = "show('', '<div id=host><b>x</b></div>'); host.attachShadow({ mode: 'open' }).innerHTML = linked('<style>' + two('--x') + 'p { animation: k 1s paused } ::slotted(b) { display: block; background-image: var(--x) }</style><p><slot></slot></p>'); all = () => host.shadowRoot.getAnimations()" },
};

fn run(cases: []const Case) !void {
    var failed: usize = 0;
    for (cases) |case| {
        const page = try Page.open();
        defer page.close();
        try page.run(given);
        var buffer: [2048]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "{s}; for (const a of all()) {{ a.pause(); a.currentTime = 0; }}", .{case.page}));
        try page.settle();
        expectAsked(page, case.first, case.name, "at its start") catch {
            failed += 1;
        };
        try page.run("at(750)");
        try page.settle();
        expectAsked(page, case.then, case.name, "at three quarters") catch {
            failed += 1;
        };
    }
    try testing.expectEqual(@as(usize, 0), failed);
}

fn sheets() !void {
    try run(&of_sheets);
}

test "evt657 animated resources: an image or an SVG document that a sheet's keyframes name is asked for when the value has it, property by property" {
    try helpers.onFreshThread(sheets);
}

fn scripts() !void {
    try run(&of_scripts);
}

test "evt657 animated resources: the same for animate(), setKeyframes(), a KeyframeEffect and a transition, on a page with a sheet or without" {
    try helpers.onFreshThread(scripts);
}

fn names() !void {
    try run(&of_names);
}

test "evt657 animated resources: an image that a var() of a keyframe stands for is asked for, wherever the custom property comes from" {
    try helpers.onFreshThread(names);
}

fn descendants() !void {
    try run(&of_descendants);
}

test "evt657 animated resources: what an animated value brings to the elements below it is asked for too" {
    try helpers.onFreshThread(descendants);
}

fn ends() !void {
    inline for (.{ "a.cancel()", "a.effect = null", "a.effect.target = null", "a.effect.setKeyframes({ opacity: [0, 1] })", "t.style.animation = 'none'" }) |end| {
        const page = try Page.open();
        defer page.close();
        try page.run(given);
        try page.run("show(two('background-image') + '#t { background-image: url(C); animation: k 1s paused }', " ++ box ++ "); globalThis.a = t.getAnimations()[0];");
        try page.settle();
        try expectAsked(page, "A", end, "before");
        try page.run("setTimeout(() => { " ++ end ++ " }, 0)");
        try page.settle();
        try expectAsked(page, "AC", end, "after");
    }
}

test "evt657 animated resources: the image of the style under an animation is asked for once the animation is over or is for something else" {
    try helpers.onFreshThread(ends);
}

/// The page's styles asked for `url`.
fn expectAskedFor(page: Page, url: []const u8) !void {
    const state = (try stateOf(page)) orelse return error.NoSelection;
    var images = state.cache.entries.keyIterator();
    while (images.next()) |key| if (std.mem.eql(u8, key.url, url)) return;
    std.debug.print("{s} was not asked for; these were:\n", .{url});
    images = state.cache.entries.keyIterator();
    while (images.next()) |key| std.debug.print("  {s}\n", .{key.url});
    return error.TestExpectedEqual;
}

/// Port 1 of this machine answers nobody: what is asked for there fails at once.
fn bases() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(given);
    try page.run(
        \\document.head.innerHTML = '<base href="http://127.0.0.1:1/page/">';
        \\document.body.innerHTML = '<div id=t>x</div><div id=u>x</div>';
        \\const sheet = new CSSStyleSheet({ baseURL: 'http://127.0.0.1:1/css/' });
        \\sheet.replaceSync('@keyframes k { from { background-image: url(from.png) } to { background-image: url(to.png) } } #t { animation: k 1s paused }');
        \\document.adoptedStyleSheets = [sheet];
        \\const a = u.animate({ backgroundImage: ['url(from.png)', 'url(to.png)'] }, 1000); a.pause(); a.currentTime = 0;
        \\// It is the base of when the keyframes were given.
        \\document.querySelector('base').href = 'http://127.0.0.1:1/other/';
    );
    try page.settle();
    try expectAskedFor(page, "http://127.0.0.1:1/css/from.png");
    try expectAskedFor(page, "http://127.0.0.1:1/page/from.png");
    try page.run("at(750)");
    try page.settle();
    try expectAskedFor(page, "http://127.0.0.1:1/css/to.png");
}

test "evt657 animated resources: a url() in a sheet's keyframes is resolved against the sheet, and one given to animate() against the document" {
    try helpers.onFreshThread(bases);
}

fn faces() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(given);
    try page.run(
        \\const face = (name) => `@font-face { font-family: ${name}; src: url(data:font/woff2;base64,AAAA) } `;
        \\show(face('Own') + face('Below') + face('Made') + face('Never') +
        \\  '@keyframes own { 0%, 49% { font-family: serif } 50%, 100% { font-family: Own } } @keyframes below { 0%, 49% { font-family: serif } 50%, 100% { font-family: Below } }' +
        \\  '@keyframes made { 0%, 49% { content: "" } 50%, 100% { content: "x" } } @keyframes fade { to { opacity: 0; font-size: 9px } }' +
        \\  '#own { animation: own 1s paused } #below { animation: below 1s paused } #made::before { content: ""; font-family: Made; animation: made 1s paused } #never { animation: fade 1s paused }',
        \\  '<p id=own>x</p><div id=below><i><b>x</b></i></div><p id=made></p><p id=never>x</p>');
        \\globalThis.asked = () => [...document.fonts].filter((f) => f.status !== 'unloaded').map((f) => f.family).join();
    );
    try page.settle();
    try expectAnswer(page, "asked()", "");
    try page.run("at(750)");
    try page.settle();
    try expectAnswer(page, "asked()", "Own,Below,Made");
}

fn expectAnswer(page: Page, source: []const u8, want: []const u8) !void {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

test "evt657 animated resources: a web font that an animated value brings is asked for" {
    try helpers.onFreshThread(faces);
}

/// Two hundred elements that are animated, and none of the animations can bring an image or a font.
const animated =
    \\document.head.innerHTML = '<style>@font-face { font-family: F; src: url(data:font/woff2;base64,AAAA); unicode-range: U+3040 } body { font-family: F, serif }' +
    \\  '.pic { background-image: url(data:image/png;base64,AAAA) } .under { background-image: url(data:image/png;base64,AAAB) }' +
    \\  '@keyframes turn { to { transform: rotate(360deg); fill: red } } .turns { animation: turn 1s paused -500ms }</style>';
    \\for (let i = 0; i < 200; i++) {
    \\  const d = document.createElement('div'); d.textContent = 't'; document.body.append(d);
    \\  if (i % 2) d.className = 'turns';
    \\  else { const a = d.animate([{ opacity: [0, 1], width: ['1px', '90px'] }, [{ color: 'red', backgroundColor: 'rgb(1 2 3)' }, { color: 'blue', backgroundPosition: '3px' }], { '--angle': ['0deg', 'calc(1deg * 90)'] }][i / 2 % 3], 1000); a.pause(); a.currentTime = 500; }
    \\}
    \\document.body.insertAdjacentHTML('beforeend', '<p id=line>one</p>');
    \\// (Asked for here: getAnimations() brings every style up to date.)
    \\globalThis.moving = document.getAnimations();
;

fn nothingRead() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(animated);
    try page.settle();
    inline for (.{
        "line.className = 'pic'",
        "line.style.cursor = 'pointer'",
        // Its own animations have moved with it.
        "for (const a of moving) a.currentTime = 250; line.className = ''",
    }) |change| {
        try page.run("setTimeout(() => { " ++ change ++ " }, 0)");
        try page.settle();
        const read = resource_loading.lastSelectionReadsForTest(documentOf(page)) orelse return error.NoSelection;
        // The style of the one that changed, and those of its ancestors, which may hide it, for its image and for its font.
        if (read == 0 or read > 24) {
            std.debug.print("after {s}: {d} styles were read\n", .{ change, read });
            return error.TestExpectedEqual;
        }
    }
    try expectAsked(page, "A", "a class", "beside two hundred animations");
    // And one of the two hundred that its class gives an image has it asked for, as any other.
    try page.run("setTimeout(() => { document.body.children[7].classList.add('under') }, 0)");
    try page.settle();
    try expectAsked(page, "AB", "a class of an animated element", "with the animation beside it");
}

test "evt657 animated resources: a selection reads no style of an element whose animation can bring neither an image nor a font" {
    try helpers.onFreshThread(nothingRead);
}

fn atRandom() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\let state = 20261225; globalThis.rand = (n) => { state = (Math.imul(state, 1664525) + 1013904223) >>> 0; return (state >>> 8) % n; };
        \\const letters = 'ABCDEFGH', url = (k) => `url(data:image/png;base64,AA${k}${letters[rand(8)]})`, faces = letters.split('').map((f) => 'F' + f);
        \\const keyed = (name, a, b) => `@keyframes ${name} { from { ${a} } to { ${b} } } .${name} { animation: ${name} 1s paused }`;
        \\document.head.innerHTML = '<style>' + faces.map((f) => `@font-face { font-family: ${f}; src: url(data:font/woff2;base64,AAA${f}) }`).join('') + [
        \\  keyed('kbg', 'background-image: ' + url('K'), 'background-image: ' + url('L')), keyed('kvar', '--x: ' + url('M'), '--x: ' + url('N')), keyed('kfade', 'opacity: 0', 'opacity: 1; width: 3px'),
        \\  keyed('kshow', 'display: none', 'display: block'), keyed('klist', 'list-style-image: ' + url('O'), 'list-style-image: ' + url('P')), keyed('kfont', 'font-family: serif', 'font-family: FA'),
        \\  keyed('kvarfont', '--f: FB', '--f: FC'), '.gen::before { content: "g"; background-image: var(--x); font-family: var(--f) } .gen.kbg::before { animation: kbg 1s paused }',
        \\  '.uses { background-image: var(--x); font-family: var(--f) } .item { display: list-item } .pic { background-image: ' + url('Q') + ' } .none { display: none } .contents { display: contents }',
        \\  '.moves { transition: background-image 1s allow-discrete, display 1s allow-discrete }' ].join('') + '</style>';
        \\const classes = ['kbg', 'kvar', 'kfade', 'kshow', 'klist', 'kfont', 'kvarfont', 'gen', 'uses', 'uses', 'item', 'pic', 'none', 'contents', 'moves'];
        \\const some = () => { const e = document.createElement(['p', 'div', 'span', 'li'][rand(4)]); if (rand(2)) e.className = classes[rand(classes.length)]; e.append('t'); return e; };
        \\const every = () => { const found = [...document.body.querySelectorAll('*')]; for (const h of [...found]) if (h.shadowRoot) found.push(...h.shadowRoot.querySelectorAll('*')); return found; };
        \\const running = () => { const found = document.getAnimations(); for (const h of every()) if (h.shadowRoot) found.push(...h.shadowRoot.getAnimations()); return found; };
        \\globalThis.step = () => {
        \\  const list = every(), e = list.length && rand(12) ? list[rand(list.length)] : document.body, moving = running(), a = moving[rand(moving.length || 1)];
        \\  switch (rand(16)) {
        \\    case 0: case 1: e.append(some()); break;
        \\    case 2: if (e !== document.body) e.remove(); break;
        \\    case 3: case 4: case 5: if (e !== document.body) e.classList.toggle(classes[rand(classes.length)]); break;
        \\    case 6: case 7: for (const m of moving) if (rand(2)) { m.pause(); m.currentTime = rand(1000); } break;
        \\    case 8: e.animate({ backgroundImage: [url('R'), url('S')] }, 1000).pause(); break;
        \\    case 9: e.animate(rand(2) ? { opacity: [0, 1] } : { '--x': [url('T'), url('U')], '--f': ['FD', 'FE'] }, 1000).pause(); break;
        \\    case 10: e.animate([{ cursor: url('V') + ', auto' }, { fontFamily: faces[rand(8)], listStyleImage: url('W') }], { duration: 1000, fill: 'both' }).pause(); break;
        \\    case 11: a?.cancel(); break;
        \\    case 12: if (a?.effect) a.effect.setKeyframes(rand(2) ? { transform: ['none', 'scale(2)'] } : { background: [url('X'), 'red'] }); break;
        \\    case 13: if (a?.effect && list.length) a.effect.target = list[rand(list.length)]; break;
        \\    case 14: if (!e.shadowRoot && ['p', 'div', 'span'].includes(e.localName)) e.attachShadow({ mode: 'open' }).innerHTML = '<style>.uses { background-image: var(--x) }</style><p class=uses><slot></slot>x</p>'; break;
        \\    case 15: if (rand(2)) getComputedStyle(e).color; else a?.finish(); break;
        \\  }
        \\};
    );
    try page.settle();
    for (0..300) |_| {
        try page.run("setTimeout(() => { for (let k = rand(3); k >= 0; k--) step() }, 0)");
        try page.settle();
    }
    const state = (try stateOf(page)) orelse return error.NoSelection;
    try testing.expect(state.cache.count() > 20);
}

test "evt657 animated resources: 300 random changes of animations and of the tree leave no image and no face unasked for" {
    try helpers.onFreshThread(atRandom);
}
