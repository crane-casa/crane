//! The layout that is kept beside one made anew, while the mouse, the focus, the address and
//! the top layer go about a page whose rules read them (GitHub #1053), and what a move of the
//! mouse costs it.
//!
//! The kept layout hears of an element by a report (dom/style/designations.zig). One that
//! nobody makes leaves the boxes as they were, and nothing in the layout can tell: so the
//! same question is asked twice, the second time after a change of a sheet, which has every
//! style read again.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const platform = @import("platform");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

fn documentOf(page: helpers.Page) *runtime.Instance {
    return page.browser.current_context.?.document_instance.?;
}

fn byId(page: helpers.Page, id: []const u8) !?*runtime.Instance {
    return interfaces.Document.call_getElementById(documentOf(page), runtime.DOMString.initInterned(id));
}

/// `e3`, or in the shadow tree of `e3` the element `e3a` or `e3b`.
fn target(page: helpers.Page, id: []const u8) !?*runtime.Instance {
    if (id.len == 0 or std.ascii.isDigit(id[id.len - 1])) return byId(page, id);
    const host = (try byId(page, id[0 .. id.len - 1])) orelse return byId(page, id);
    const root = (try interfaces.Element.get_shadowRoot(host)) orelse return null;
    return interfaces.DocumentFragment.call_getElementById(root, runtime.DOMString.initInterned(id));
}

/// A page of nested boxes, and a sheet of rules that read the states, `seed`'s choice. In a `wide` one some of the boxes
/// have shadow trees, whose slots show what is in them, and what moves may be moved by moveBefore(), which keeps the
/// focus and the press that are in it.
const world =
    \\const rand = () => { seed = (seed + 0x6D2B79F5) | 0; let t = Math.imul(seed ^ (seed >>> 15), 1 | seed); t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t; return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };
    \\const pick = list => list[Math.floor(rand() * list.length)];
    \\const states = [':hover', ':active', ':focus', ':focus-within', ':focus-visible', ':target', ':popover-open', ':modal', ':is(:hover, :focus)', ':not(:hover)', ':not(:focus-within)', ':where(.a, .b):hover'];
    \\const names = ['.a', '.b', '.c', 'i', 'label', '#e3', '[tabindex]', '[popover]', 'dialog', 'input', ''];
    \\const made = {
    \\  own: s => s, below: s => s + ' ' + pick(names.slice(0, 5)), child: s => s + ' > ' + pick(names.slice(0, 5)), next: s => s + ' + ' + pick(names.slice(0, 5)), later: s => s + ' ~ ' + pick(names.slice(0, 5)),
    \\  nextBelow: s => s + ' + * ' + pick(names.slice(0, 5)), has: s => pick(names.slice(0, 4)) + ':has(' + s + ')', hasChild: s => '.c:has(> ' + s + ') > .a', nth: s => ':nth-child(2 of ' + s + ')', before: s => s + '::before', belowBefore: s => s + ' .b::before',
    \\};
    \\const values = ['display: none', 'display: block', 'display: inline-block', 'width: 70px', 'padding: 3px', 'float: left', 'font-size: 19px', 'height: 11px', 'position: absolute', 'content: "xx"', 'margin-top: 5px', 'color: red', 'visibility: hidden'];
    \\const rule = () => made[pick(Object.keys(made))](pick(names) + pick(states)) + ' { ' + pick(values) + '; ' + pick(values) + ' }';
    \\const rules = []; for (let i = 0; i < 9; i++) rules.push(rule());
    \\let count = 0;
    \\const shadow = e => {
    \\  const inside = [':host', '.a', '.b', 'slot', '::slotted(*)', '.b'], rule = () => { const at = pick(inside), s = pick(states.slice(0, 5)); return (at === ':host' ? `:host(${s})` : at === '::slotted(*)' ? `::slotted(${s})` : at + s) + pick(['', '', ' > .b', ' + .b', ' ~ slot']) + ' { ' + pick(values) + '; ' + pick(values) + ' }'; };
    \\  e.attachShadow({ mode: 'open' }).innerHTML = `<style>${[0, 1, 2].map(rule).join('\n')}</style><div class=a id=${e.id}a><slot></slot></div><i class=b id=${e.id}b><slot name=s></slot></i>`;
    \\};
    \\const element = () => { const e = document.createElement(pick(['div', 'div', 'i', 'label', 'input'])); e.id = 'e' + count++; if (wide && e.localName === 'div' && rand() < 0.4) shadow(e); if (wide && rand() < 0.3) e.slot = 's'; for (const c of 'abc') if (rand() < 0.4) e.classList.add(c); if (rand() < 0.4) e.tabIndex = 0; if (e.localName === 'label') e.htmlFor = 'e' + Math.floor(rand() * 24); else if (e.localName !== 'input') e.append(pick(['x', 'two words', ''])); return e; };
    \\document.head.innerHTML = '<style>body { margin: 4px; font: 10px sans-serif } input { width: 40px } [popover], dialog { inset: auto; left: 0; top: 100px }</style><style>' + rules.join('\n') + '</style><style id=other>nothing { color: red }</style>';
    \\document.body.innerHTML = '<div id=root></div><div id=pop popover>pop<div class="a b" id=p1 tabindex=0>in it</div></div><dialog id=dialog>dialog<input id=d1></dialog>';
    \\const nodes = () => [...root.querySelectorAll('*')];
    \\for (let i = 0; i < 24; i++) { const at = pick([root, ...nodes().filter(e => e.localName !== 'input')]); at.append(element()); }
    \\const does = script => { (0, eval)(script); return script; };
    \\globalThis.next = () => {
    \\  const all = nodes(), at = pick(rand() < 0.2 ? [pop, p1, dialog, d1] : all.length ? all : [root]), r = rand();
    \\  const place = () => pick([root, ...all.filter(e => e.localName !== 'input' && !at.contains(e))]).id;
    \\  if (wide && all.includes(at) && rand() < 0.2) {
    \\    if (rand() < 0.4) return does(`${at.id}.slot = '${at.slot ? '' : 's'}'`);
    \\    const to = place(); return does(`${to}.moveBefore(${at.id}, ${to}.firstChild)`);
    \\  }
    \\  const part = wide && at.shadowRoot && rand() < 0.5 ? pick('ab') : '';
    \\  if (r < 0.34) return 'hover ' + at.id + part;
    \\  if (r < 0.42) return 'press ' + at.id + part;
    \\  if (r < 0.5) return 'release';
    \\  if (r < 0.54) return 'key';
    \\  if (r < 0.66) return does(`${at.id}.focus()`);
    \\  if (r < 0.7) return does('document.activeElement.blur()');
    \\  if (r < 0.77) return does(`location.hash = '${at.id}'`);
    \\  if (r < 0.82) return does('pop.togglePopover()');
    \\  if (r < 0.87) return does('dialog.open ? dialog.close() : dialog.showModal()');
    \\  if (r < 0.92) return does(`${at.id}.classList.toggle('${pick(['a', 'b', 'c'])}')`);
    \\  if (!all.includes(at)) return 'nothing';
    \\  if (r < 0.95) return does(`${at.id}.remove()`);
    \\  return does(`${place()}.prepend(${at.id})`);
    \\};
    \\globalThis.boxes = () => [...document.querySelectorAll('body *')].flatMap(e => e.shadowRoot ? [e, ...e.shadowRoot.querySelectorAll('div, i, slot')] : e).map(e => { const r = e.getBoundingClientRect(); return e.id + ' ' + [r.x, r.y, r.width, r.height].map(v => Math.round(v * 100) / 100).join() + (wide ? ' ' + getComputedStyle(e).color : ''); });
    \\// What the kept layout says, and in a wide page the kept styles, and how those made anew differ.
    \\globalThis.differs = () => {
    \\  const kept = boxes(); other.sheet.insertRule('nothing { color: blue }'); const anew = boxes(); other.sheet.deleteRule(0);
    \\  return kept.map((box, i) => box === anew[i] ? '' : 'kept ' + box + ', anew ' + anew[i]).filter(line => line).slice(0, 4).join('; ');
    \\};
    \\globalThis.told = () => rules.join('\n') + '\n' + root.innerHTML + '\n' + nodes().filter(e => e.shadowRoot).map(e => e.id + ' ' + e.shadowRoot.innerHTML).join('\n');
    \\boxes();
;

/// Goes about the page that `seed` makes, by steps that are its choice too. In one that is `asked`, the layout is asked for
/// after each step; in the others every third time, and what the pointer moved until then is told together.
fn walkIn(seed: u32, asked: bool, wide: bool) !void {
    const allocator = testing.allocator;
    const page = try helpers.Page.open();
    defer page.close();
    const script = try std.fmt.allocPrint(allocator, "{{ let seed = {d} | 0; const wide = {};\n{s} }}", .{ seed, wide, world });
    defer allocator.free(script);
    try page.run(script);
    var mouse: user_input.Pointer = .{};
    var keyboard: user_input.Keyboard = .{};
    var done: std.ArrayList(u8) = .empty;
    defer done.deinit(allocator);
    for (1..91) |step| {
        const action = try page.evaluate("next()");
        defer allocator.free(action);
        try done.print(allocator, "{s}\n", .{action});
        const space = std.mem.indexOfScalar(u8, action, ' ') orelse action.len;
        const what = action[0..space];
        if (std.mem.eql(u8, what, "hover") or std.mem.eql(u8, what, "press")) {
            if (try target(page, action[space + 1 ..])) |element| {
                user_input.pointerMove(&mouse, element, .{});
                if (what[0] == 'p') user_input.pointerDown(&mouse, 0, .{});
            }
        } else if (std.mem.eql(u8, what, "release")) {
            user_input.pointerUp(&mouse, 0, .{});
        } else if (std.mem.eql(u8, what, "key")) {
            const key: user_input.Key = .{ .key = "Shift", .code = "ShiftLeft", .key_code = 16 };
            user_input.keyDown(&keyboard, documentOf(page), key, .{ .shift = true });
            user_input.keyUp(&keyboard, documentOf(page), key, .{});
        }
        // Two steps in the layout as it was kept through the one before, and the third
        // beside one made anew.
        if (step % 3 != 0) {
            if (asked) try page.run("boxes()");
            continue;
        }
        const wrong = try page.evaluate("differs()");
        defer allocator.free(wrong);
        if (wrong.len == 0) continue;
        const told = try page.evaluate("told()");
        defer allocator.free(told);
        std.debug.print("seed {d}{s}{s}: {s}\nafter\n{s}{s}\n", .{ seed, if (asked) ", asked" else "", if (wide) ", wide" else "", wrong, done.items, told });
        return error.KeptLayoutIsStale;
    }
}

fn walk() !void {
    // Each seed a page and a sheet of its own.
    for (0..8) |round| try walkIn(@as(u32, @truncate(testing.random_seed)) +% @as(u32, @intCast(round)) *% 7919, round % 2 == 0, round % 4 >= 2);
}

test "fuzz: whatever the mouse, the focus, the address and the top layer do, the kept layout is the one made anew" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(walk);
}

fn onceFailed(comptime seed: u32, comptime asked: bool, comptime wide: bool) !void {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(struct {
        fn run() !void {
            try walkIn(seed, asked, wide);
        }
    }.run);
}

test "a walk that once failed: a focus hides its element, and the mouse moves before the update that takes it away (GitHub #1090)" {
    try onceFailed(934038468, true, false);
}

test "a walk that once failed: a click on a label gives a field the focus that hides it, and a dialog opens before the update (GitHub #1090)" {
    try onceFailed(2886631211, false, false);
}

test "a walk that once failed: the html element is absolutely positioned, and the mouse leaves it for a popover (GitHub #1105)" {
    try onceFailed(2886592852, true, false);
}

test "a walk that once failed: the mouse comes again to an element that went into a label since (GitHub #2457)" {
    try onceFailed(466057279, false, false);
}

const Counts = struct {
    passes: u64,
    full: u64,
    boxes: u64,

    fn of(page: helpers.Page) !Counts {
        const browser = html.platform_state.of(page.browser.getRealm() orelse return error.NoRealm) orelse return error.NoBrowserPlatform;
        return .{ .passes = platform.adapter.layoutPasses(browser), .full = platform.adapter.layoutFullPasses(browser), .boxes = platform.adapter.layoutBoxLayouts(browser) };
    }
};

/// The mouse goes from card to card, of `cards`, and asks where it is each time, as a pointer's
/// hit test does.
fn overCards(cards: u32, rule: []const u8) !Counts {
    const page = try helpers.Page.open();
    defer page.close();
    const allocator = testing.allocator;
    const script = try std.fmt.allocPrint(allocator, "document.head.innerHTML = `<style>.card {{ margin: 4px }} {s}</style>`; document.body.innerHTML = '<div>' + Array.from({{ length: {d} }}, (_, i) => `<div class=card id=c${{i}}><a href=#x>headline</a><p class=text>some text</p></div>`).join('') + '</div>'; document.body.offsetHeight", .{ rule, cards });
    defer allocator.free(script);
    try page.run(script);
    var mouse: user_input.Pointer = .{};
    // The first of them comes in from nowhere.
    user_input.pointerMove(&mouse, (try byId(page, "c0")).?, .{});
    _ = html.pointer_point.elementAt(documentOf(page), .{ .x = 20, .y = 20 });
    const before = try Counts.of(page);
    for (1..21) |i| {
        var buffer: [8]u8 = undefined;
        user_input.pointerMove(&mouse, (try byId(page, try std.fmt.bufPrint(&buffer, "c{d}", .{i * 2}))).?, .{});
        _ = html.pointer_point.elementAt(documentOf(page), .{ .x = 20, .y = 20 });
    }
    const after = try Counts.of(page);
    return .{ .passes = after.passes - before.passes, .full = after.full - before.full, .boxes = after.boxes - before.boxes };
}

fn whatAMoveCosts() !void {
    // Rules that change a color, of the card and of what is in it: every card's style is
    // read again, and no box is laid out.
    const colors = try overCards(50, ".card:hover { background: red } .card:hover .text { color: red } a:hover { text-decoration: underline; color: blue }");
    try testing.expectEqual(0, colors.full);
    try testing.expectEqual(0, colors.boxes);
    // No rule for anything that the mouse is over: nobody is told.
    const none = try overCards(50, ".menu:hover > ul { display: block }");
    try testing.expectEqual(0, none.passes);
    // One that moves boxes: those of the two cards, and what is around them, however many
    // others move up and down with them.
    const rule = ".card:hover > .text { padding: 2px }";
    const few = try overCards(50, rule);
    try testing.expectEqual(0, few.full);
    try testing.expectEqual(20, few.passes);
    try testing.expect(few.boxes > 0);
    try testing.expectEqual(few, try overCards(200, rule));
}

test "a move of the mouse lays out what its rules move, and nothing for a color or for no rule" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    try helpers.onFreshThread(whatAMoveCosts);
}
