//! A custom property that a script writes on `:root`, or on a container, reaches the styles that read it (GitHub #428): an element
//! whose rules, var()s, style() queries and transitions ask for none of the names that changed keeps its style, and answers its parent's
//! new value of each of them. Held here: how many styles a write resolves, and that every element, pseudo-element, shadow tree and slot
//! answers what a copy of it, made after the write, answers.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const browser_mod = @import("browser");
const dom = @import("dom");
const give_up = @import("give_up");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const styles_oracle = @import("styles_oracle.zig");
const own_seeds = @import("own_seeds.zig");
const Browser = browser_mod.Browser;

const base_url = "https://bst598-root-variable.test/page.html";

const Page = struct {
    browser: *Browser,

    fn open(markup: []const u8) !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigateWithOptions(base_url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoContext;
        try context.loadHTML(markup, .{ .base_url = base_url });
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn text(self: Page, source: []const u8) ![]u8 {
        return self.browser.current_context.?.evaluateScriptToString(source, testing.allocator);
    }

    fn expect(self: Page, source: []const u8, want: []const u8) !void {
        const got = try self.text(source);
        defer testing.allocator.free(got);
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expectEqualStrings(want, got);
    }

    /// How many elements' styles were resolved since the page was made (Debug builds: the engine's Rare).
    fn resolved(self: Page) !usize {
        const document = self.browser.current_context.?.document_instance orelse return error.NoDocument;
        const engine = dom.style.engine.engineOf(document) orelse return error.NoStyleEngine;
        const rare = engine.rare orelse return error.NoRareState;
        return if (builtin.mode == .debug) rare.resolutions else 0;
    }

    /// How many styles took a value and were not resolved for it (Debug builds).
    fn carried(self: Page) !usize {
        const document = self.browser.current_context.?.document_instance orelse return error.NoDocument;
        const engine = dom.style.engine.engineOf(document) orelse return error.NoStyleEngine;
        const rare = engine.rare orelse return error.NoRareState;
        return if (builtin.mode == .debug) rare.carried_styles else 0;
    }

    /// `source` answers `want`, and resolves `count` elements' styles.
    fn expectResolved(self: Page, source: []const u8, want: []const u8, count: usize) !void {
        const before = try self.resolved();
        try self.expect(source, want);
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expectEqual(count, try self.resolved() - before);
    }
};

const list =
    \\<!doctype html><style>
    \\  body { font: 14px sans-serif; color: rgb(0, 0, 0) } .t { transition: opacity 0.2s }
    \\  * { --given: 1; --also: 2 }
    \\  .own { --d: calc(var(--i) * 2); --e: var(--d); padding-left: var(--d) }
    \\  .reads { color: var(--read, rgb(0, 0, 0)) } .passes { --passed: var(--read) } .takes { margin-left: var(--passed, 0px) }
    \\</style>
    \\<body><div id=rows></div><p id=reader class=reads><b id=inside><i id=deep></i></b></p><div id=passer class=passes><u id=between><i id=taker class=takes></i></u></div>
    \\<script>
    \\  let html = ''; for (let i = 0; i < 100; i++) html += '<div class=t style="--i: ' + i + 'px"><span class="own t">a</span></div><p>b</p>';
    \\  rows.innerHTML = html;
    \\  const everything = Array.from(document.querySelectorAll('*'));
    \\  // Every element's style, read one by one as a page does.
    \\  const look = () => { let said = new Set(); for (const e of everything) said.add(getComputedStyle(e).getPropertyValue('--write')); return Array.from(said).join(); };
    \\  const root = document.documentElement;
    \\  look();
    \\</script>
;

test "bst598 root variable: a custom property that no element reads resolves the element it is written on, and every element answers it" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try Page.open(list);
    defer page.close();
    // The first one that the root has, the next values of it, and its end.
    try page.expectResolved("root.style.setProperty('--write', 'a'); look()", "a", 1);
    try page.expectResolved("root.style.setProperty('--write', 'b'); look()", "b", 1);
    try page.expectResolved("root.style.setProperty('--other', 'b'); root.style.setProperty('--write', 'c'); look() + getComputedStyle(deep).getPropertyValue('--other')", "cb", 1);
    try page.expectResolved("root.style.removeProperty('--write'); look()", "", 1);
    // A container's, for what is in it.
    try page.expectResolved("rows.style.setProperty('--write', 'in'); look()", ",in", 1);
    try page.expectResolved("rows.style.setProperty('--write', 'on'); look()", ",on", 1);
    // An element in between that declares it: what is below it has that one's.
    try page.expectResolved("rows.firstChild.style.setProperty('--write', 'mine'); look()", ",on,mine", 1);
    try page.expectResolved("rows.style.setProperty('--write', 'an'); getComputedStyle(rows.firstChild.firstChild).getPropertyValue('--write') + look()", "mine,an,mine", 1);
    // The same as that one's for a while, which is still its own: it is resolved when the two become the same and when they part.
    try page.expectResolved("rows.style.setProperty('--write', 'mine'); look()", ",mine", 2);
    try page.expectResolved("rows.style.setProperty('--write', 'on'); getComputedStyle(rows.firstChild.firstChild).getPropertyValue('--write') + look()", "mine,on,mine", 2);
    // What the elements read of their own is as it was.
    try page.expect("getComputedStyle(rows.lastChild.previousSibling.firstChild).paddingLeft + getComputedStyle(rows.lastChild.previousSibling.firstChild).getPropertyValue('--e')", "198pxcalc(99px * 2)");
}

test "bst598 root variable: a custom property that some elements read resolves those, and what inherits another value from them" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try Page.open(list);
    defer page.close();
    // The root, the paragraph whose colour it is with the two below it that inherit the colour, the one that passes it on under another
    // name, and the one that takes that; the one between those two has it from its parent.
    try page.expectResolved("root.style.setProperty('--read', 'rgb(1, 2, 3)'); look(); getComputedStyle(deep).color", "rgb(1, 2, 3)", 6);
    try page.expectResolved("root.style.setProperty('--read', '4px'); look(); getComputedStyle(taker).marginLeft + getComputedStyle(between).getPropertyValue('--passed') + getComputedStyle(deep).color", "4px4pxrgb(0, 0, 0)", 6);
    // The same colour as before: what inherits it stays.
    try page.expectResolved("root.style.setProperty('--read', 'rgb(0, 0, 0)'); look(); getComputedStyle(deep).color", "rgb(0, 0, 0)", 4);
}

test "bst598 root variable: a registered property that is not inherited resolves the element it is written on" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try Page.open(list);
    defer page.close();
    try page.expect("CSS.registerProperty({ name: '--alone', syntax: '<length>', inherits: false, initialValue: '0px' }); look(); 'made'", "made");
    try page.expectResolved("root.style.setProperty('--alone', '5px'); look(); getComputedStyle(root).getPropertyValue('--alone') + getComputedStyle(deep).getPropertyValue('--alone')", "5px0px", 1);
    // A child that asks for its parent's.
    try page.expect("deep.style.setProperty('--alone', 'inherit'); inside.style.setProperty('--alone', '6px'); getComputedStyle(deep).getPropertyValue('--alone')", "6px");
    try page.expect("inside.style.setProperty('--alone', '7px'); getComputedStyle(deep).getPropertyValue('--alone')", "7px");
}

test "bst598 root variable: a geometry read after it resolves no more than a style read does" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try Page.open(list);
    defer page.close();
    try page.expect("rows.lastChild.clientHeight; 'laid out'", "laid out");
    try page.expectResolved("root.style.setProperty('--write', 'a'); rows.lastChild.clientHeight; 'read'", "read", 1);
    // One that moves a box.
    try page.expectResolved("const at = taker.offsetLeft; root.style.setProperty('--read', '30px'); taker.style.display = 'block'; const to = taker.offsetLeft; taker.style.display = ''; to - at", "30", 4);
}

/// A tree of every kind of element that can read a variable or have one of its own, with shadow trees and slots in it, played at from a
/// seed. After each step a copy of it is made and both are read: the copy's elements have no style yet, so what it answers is worked out
/// from nothing.
const forest =
    \\<!doctype html><style>
    \\  .reads { color: var(--x, rgb(0, 0, 7)) } .pads { padding-left: var(--y, 1px) } .falls { margin-left: var(--none, var(--y, 2px)) }
    \\  .passes { --d: calc(var(--y, 1px) * 2); --e: var(--d) } .takes { padding-top: var(--e, 3px); width: var(--d, 4px) }
    \\  .same { --y: 3px } .other { --x: rgb(9, 9, 9); --z: own } .reset { --x: initial; --y: inherit } .many { --a1: 1; --a2: 2; --a3: 3; --a4: 4; --a5: 5; --a6: 6; --a7: 7; --a8: 8; --a9: 9; --y: 5px }
    \\  .asks { height: if(style(--y: 5px): 50px; else: 5px); --f: if(style(--z): yes; else: no) } .above { --up: inherit(--y, 6px); margin-top: var(--up) }
    \\  .boxed::before { content: var(--c, 'b'); color: var(--x, rgb(0, 0, 8)); --own: var(--y) } .boxed::after { content: 'a'; padding-left: var(--y, 7px) }
    \\  .marked::selection { color: var(--x, rgb(0, 0, 9)); --s: var(--y) }
    \\  .typed { width: calc(var(--len, 1px) + 1px) } .set { --len: calc(1em + 1px) } .big { font-size: 20px }
    \\  .hidden { display: none } .flex { display: flex }
    \\</style>
    \\<body><main id=live></main>
    \\<script>
    \\  CSS.registerProperty({ name: '--len', syntax: '<length>', inherits: true, initialValue: '0px' });
    \\  CSS.registerProperty({ name: '--alone', syntax: '<length>', inherits: false, initialValue: '0px' });
    \\  let seed = 1; const next = (n) => { seed = (seed * 48271) % 2147483647; return seed % n; }, one = (of) => of[next(of.length)];
    \\  const classes = ['reads', 'pads', 'falls', 'passes', 'takes', 'same', 'other', 'reset', 'many', 'asks', 'above', 'query', 'boxed', 'marked', 'typed', 'set', 'big', 'hidden', 'flex', 'plain', 'plain', 'plain', 'plain', 'plain', 'plain'];
    \\  const names = ['--x', '--y', '--z', '--w', '--c', '--none', '--len', '--alone', '--d'];
    \\  const values = ['rgb(1, 0, 0)', '3px', '5px', '10px', 'var(--y)', 'var(--w)', 'inherit', 'initial', "'c'", '', 'unset', '2em'];
    \\  const grow = (into, depth) => { for (let i = 1 + next(3); i > 0; i--) { const e = document.createElement(one(['div', 'span', 'p', 'select', 'legend'])); e.className = one(classes) + ' ' + one(classes); if (next(5) === 0) e.style.setProperty(one(names), one(values));
    \\    if (depth > 0) { if (e.localName !== 'select' && e.localName !== 'legend' && next(6) === 0) { const tree = e.attachShadow({ mode: 'open', clonable: true }); const sheet = document.createElement('style'); sheet.textContent = document.querySelector('style').textContent + ' :host { --h: var(--y) } ::slotted(*) { --slotted: var(--x) }'; tree.append(sheet); grow(tree, 1); tree.append(document.createElement('slot')); } grow(e, depth - 1); } into.append(e); } };
    \\  const every = (from, out = []) => { for (const e of from.children) { out.push(e); every(e, out); if (e.shadowRoot) every(e.shadowRoot, out); } return out; };
    \\  const asked = ['color', 'padding-left', 'margin-left', 'margin-right', 'margin-top', 'padding-top', 'width', 'height', 'font-size', '--x', '--y', '--z', '--w', '--c', '--none', '--len', '--alone', '--d', '--e', '--f', '--up', '--h', '--slotted', '--a1'];
    \\  const ofBoxes = ['color', 'content', 'padding-left', '--x', '--y', '--own', '--s'];
    \\  const say = (e) => boxes.map((p) => { const s = getComputedStyle(e, p); return (p ? ofBoxes : asked).map((name) => s.getPropertyValue(name)).join('|'); });
    \\  // Rules that ask an element's container, which decide by some of the names what every element below has.
    \\  const ask = () => { const sheet = document.createElement('style'); sheet.textContent = "@container style(--y: 5px) { .query { margin-right: 5px } } @container style(--z) { .query::after { content: 'z' } }"; document.head.append(sheet); return 'asked'; };
    \\  // The pseudo-elements that are read: with a highlight among them every new value resolves what is below it.
    \\  let boxes = [null, '::before', '::after'];
    \\  const root = document.documentElement;
    \\  // What a step changes, and which elements were read before it: a page reads some of them, or none, or lays them out.
    \\  const step = () => {
    \\    const all = every(live), e = one(all), name = one(names), value = one(values);
    \\    switch (next(10)) {
    \\      case 0: case 1: case 2: root.style.setProperty(name, value); return 'root ' + name + ': ' + value;
    \\      case 3: live.style.setProperty(name, value); return 'live ' + name + ': ' + value;
    \\      case 4: case 5: e.style.setProperty(name, value); return all.indexOf(e) + ' ' + name + ': ' + value;
    \\      case 6: root.style.removeProperty(name); return 'root without ' + name;
    \\      case 7: { const c = one(classes); e.classList.toggle(c); return all.indexOf(e) + ' ' + c; }
    \\      case 8: { const to = one(all); if (e.contains(to) || to.getRootNode().host && e.contains(to.getRootNode().host)) return 'nothing'; if (e.localName === 'style' || to.localName === 'style') return 'nothing'; try { to.append(e); } catch {} return all.indexOf(e) + ' into ' + all.indexOf(to); }
    \\      default: root.style.setProperty('--x', value); root.style.setProperty('--y', one(values)); return 'root, two';
    \\    }
    \\  };
    \\  let copy;
    \\  const begin = (from) => { seed = from; root.removeAttribute('style'); live.removeAttribute('style'); live.textContent = ''; grow(live, 3); };
    \\  const change = () => {
    \\    const all = every(live), did = [];
    \\    if (next(5) > 0) for (const e of all) { getComputedStyle(e).color; getComputedStyle(e, one(boxes)).color; }
    \\    for (let k = 1 + next(3); k > 0; k--) { did.push(step()); switch (next(4)) { case 0: say(one(all)); break; case 1: one(all).offsetWidth; } }
    \\    return did.join('; ');
    \\  };
    \\</script>
;

fn elementOf(page: Page, id: []const u8) !*runtime.Instance {
    const document = page.browser.current_context.?.document_instance orelse return error.NoDocument;
    return (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned(id))) orelse error.NoElement;
}

/// `turns` turns from `seed`. After each, every element and pseudo-element of the page's part that is played at has the style that the same
/// one of the part's copy has.
fn play(page: Page, seed: u64, turns: usize, pseudos: []const ?[]const u8) !void {
    var source: [64]u8 = undefined;
    try page.expect(try std.fmt.bufPrint(&source, "begin({d}); 'begun'", .{seed}), "begun");
    for (0..turns) |turn| {
        const did = try page.text("change()");
        defer testing.allocator.free(did);
        // The live elements first: a copy with a shadow tree brings sheets, after which nothing is as it was.
        var own = try styles_oracle.Styles.read(try elementOf(page, "live"), pseudos);
        defer own.deinit();
        try page.expect("copy = live.cloneNode(true); copy.id = 'copy'; live.after(copy); 'copied'", "copied");
        var anew = try styles_oracle.Styles.read(try elementOf(page, "copy"), pseudos);
        defer anew.deinit();
        errdefer std.debug.print("that was seed {d}, turn {d}, after {s}\n", .{ seed, turn, did });
        if (try own.othersThan(&anew, &.{}, "the copy") != 0) return error.StaleStyle;
        try page.expect("copy.remove(); 'removed'", "removed");
    }
}

test "bst598 root variable: every element answers what a copy of it made after the write answers" {
    const page = try Page.open(forest);
    defer page.close();
    const boxes = [_]?[]const u8{ null, "before", "after" };
    // (Each run has pages of its own, nine of them: three thousand a day.)
    const first = own_seeds.first(0x40);
    for (first..first + 5) |seed| try play(page, seed * 7919, 10, &boxes);
    // The steps are of the kind that this is about.
    const carried = try page.carried();
    errdefer std.debug.print("{d} styles took a value\n", .{carried});
    if (builtin.mode == .debug) try testing.expect(carried > 100);
    try page.expect("ask()", "asked");
    for (first..first + 2) |seed| try play(page, seed * 104729, 10, &boxes);
    if (builtin.mode == .debug) try testing.expect(try page.carried() > carried);
    // With the highlights, which inherit from one another.
    const highlights = [_]?[]const u8{ null, "selection" };
    try page.expect("boxes = [null, '::selection']; 'read'", "read");
    try play(page, 7, 1, &highlights);
    const before = try page.carried();
    for (first..first + 2) |seed| try play(page, seed * 15485863 % 2147483647, 10, &highlights);
    try testing.expectEqual(before, try page.carried());
}

test "bst598 root variable: what is not a var() of an element's own follows the value too" {
    const page = try Page.open(
        \\<!doctype html><style>
        \\  :root { --word: a }
        \\  @property --n { syntax: '<number>'; inherits: true; initial-value: 0 }
        \\  @function --twice(--a) { result: calc(var(--a) * var(--by, 1)) }
        \\  @keyframes grows { from, to { padding-left: var(--read, 1px) } }
        \\  #moves { transition: --n 100s linear } #waits { transition: all 100s linear allow-discrete } #still { transition: all 100s linear }
        \\  #runs { animation: grows 10s paused } #calls { width: --twice(4px) }
        \\  #lights::selection { color: var(--read) } #tells { --pass: var(--read) }
        \\  #card { container-name: card } #between { --named: own } @container card style(--named: 1) { #far { opacity: 0.75 } }
        \\  @container style(--read: 5px) { #under { opacity: 0.5 } @container style(--n: 3) { #under { opacity: 0.25 } } }
        \\</style><body><p id=moves></p><p id=waits></p><p id=still></p><p id=runs></p><p id=calls></p><div id=lights><b id=lit></b></div><div id=tells><b><i id=told></i></b></div><div><b id=under></b></div><div id=card><p id=between><i><b id=far></b></i></p></div>
        \\<script>
        \\  const root = document.documentElement, set = (name, value) => root.style.setProperty(name, value), of = (e, p) => getComputedStyle(e, p);
        \\  for (const e of document.querySelectorAll('*')) { of(e).color; of(e, '::selection').color; }
        \\</script>
    );
    defer page.close();
    // A property that the element says is moved, whoever writes it, and one that any change of moves in the end.
    try page.expect("set('--n', '3'); [moves, waits, still].map((e) => e.getAnimations().map((a) => a.transitionProperty).join() + ' ' + of(e).getPropertyValue('--n')).join('; ')", "--n 0; --n 0; --n 0");
    try page.expect("set('--word', 'b'); waits.getAnimations().map((a) => a.transitionProperty).sort().join() + ' ' + of(waits).getPropertyValue('--word') + ' ' + of(still).getPropertyValue('--word') + ' ' + still.getAnimations().length", "--n,--word a b 1");
    // A keyframe, a function, a rule in a container's query, and one in another's.
    try page.expect("set('--read', '5px'); of(runs).paddingLeft + ' ' + of(under).opacity", "5px 0.25");
    try page.expect("set('--n', '4'); of(under).opacity", "0.5");
    try page.expect("set('--read', '6px'); of(runs).paddingLeft + ' ' + of(under).opacity", "6px 1");
    try page.expect("const was = of(calls).width; set('--by', '3'); was + ' ' + of(calls).width", "4px 12px");
    // A rule that asks a container by its name, below an element that has the property too.
    try page.expect("card.style.setProperty('--named', '1'); of(far).opacity + ' ' + of(far).getPropertyValue('--named')", "0.75 own");
    try page.expect("card.style.setProperty('--named', '2'); of(far).opacity", "1");
    // The highlight of an element is inherited from its parent's highlight.
    try page.expect("set('--read', 'rgb(1, 2, 3)'); of(lit, '::selection').color", "rgb(1, 2, 3)");
    try page.expect("set('--read', 'rgb(3, 2, 1)'); of(lit, '::selection').color + of(told).getPropertyValue('--pass')", "rgb(3, 2, 1)rgb(3, 2, 1)");
}

test "bst598 root variable: a transition that the value starts begins at the next frame, with no style read" {
    const page = try Page.open(
        \\<!doctype html><style>#slow { transition: margin-left 100s linear; margin-left: var(--at, 0px) }</style><body><section><div><p id=slow></p></div></section>
        \\<script>
        \\  const root = document.documentElement; slow.offsetWidth; globalThis.said = [];
        \\  const frames = (n, then) => requestAnimationFrame(() => n > 1 ? frames(n - 1, then) : then());
        \\  frames(2, () => { root.style.setProperty('--unread', '1'); root.style.setProperty('--at', '100px'); slow.addEventListener('transitionrun', (e) => said.push(e.propertyName)); frames(3, () => said.push('done')); });
        \\</script>
    );
    defer page.close();
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the page to say that it is done")) {
        const got = try page.text("said.join()");
        defer testing.allocator.free(got);
        if (std.mem.endsWith(u8, got, "done")) break;
        _ = try page.browser.runEventLoopBlocking(20);
    }
    try page.expect("said.join()", "margin-left,done");
}
