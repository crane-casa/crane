//! Lane bst598 (GitHub #981, #1158): what is in no flat tree has no style.
//!
//! A slot's own children are its fallback content: they are in the flat tree while no node is assigned to the slot (CSS Scoping 1 4.2
//! "flattening slottables"), and `getComputedStyle()` has no declarations for an element that is not (CSSOM 1 9, step 5). Crane gave them
//! the style that they would have, whatever the slot showed; and an animation that such an element's style names ran, and told of itself.
//!
//! Held here: the fallback of a slot that shows other nodes, and everything in it, has no computed style, read before or not; it has one again
//! when the last assigned node goes; and its CSS animations and transitions end and begin with that, as those of a host's child do that no
//! slot takes, while an animation that script made goes on.
//!
//! What the browsers do (this file's own scripts, run in them): Firefox 162 lists no declaration, as here and as the specification says;
//! Chrome 160 lists the names, each with an empty value. The animations are Chrome's; Firefox lets them run. WebKit takes the slot for the
//! parent of its fallback whatever it shows (Node::parentElementInComposedTree), so Safari gives a style (read in its code).
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");

const page_script =
    \\const say = (what, got, wanted) => { if (String(got) !== String(wanted)) throw new Error(`${what}: ${got}, not ${wanted}`); };
    \\const of = (element) => { const style = getComputedStyle(element); return [style.length > 300 ? 'all' : style.length, style.color, style.getPropertyValue('--own'), getComputedStyle(element, '::before').content].join('|'); };
    \\const none = '0|||';
    \\const component = (html, options = {}) => {
    \\  const host = document.body.appendChild(document.createElement('div')), root = host.attachShadow({ mode: 'open', ...options });
    \\  root.innerHTML = '<style>b { color: rgb(1, 2, 3); --own: 7 } b::before { content: "x" }</style>' + html;
    \\  return { host, root, b: root.querySelector('b'), u: root.querySelector('u'), slot: root.querySelector('slot') };
    \\};
    \\const own = 'all|rgb(1, 2, 3)|7|"x"', below = 'all|rgb(1, 2, 3)|7|none', plain = 'all|rgb(0, 0, 0)||none';
;

fn expectOk(page: helpers.Page, comptime source: []const u8) !void {
    const said = try page.evaluate("(() => { try {\n" ++ page_script ++ source ++ "\nreturn 'ok'; } catch (error) { return String(error); } })()");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("ok", said);
}

fn fallback() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try expectOk(page,
        \\{ // Never read before.
        \\  const { host, b, u } = component('<slot><b><i>fallback</i></b></slot><slot name="n"><u>other</u></slot>');
        \\  host.textContent = 'text';
        \\  say('beside a text', of(b), none); say('and what is in it', of(b.firstChild), none); say('of the other slot', of(u), plain);
        \\  say('its map', b.computedStyleMap().size, 0);
        \\  host.textContent = '';
        \\  say('when the text is gone', of(b), own); say('and in it', of(b.firstChild), below);
        \\  // Read before, and then again and again.
        \\  const p = document.createElement('p'); host.append(p);
        \\  say('beside an element', of(b), none); say('and what is in it then', of(b.firstChild), none); say('the element', of(p), plain);
        \\  p.slot = 'n'; say('its slot is empty', of(b), own); say('the other one is not', of(u), none);
        \\  p.slot = 'nowhere'; say('neither is', of(b) + of(u), own + plain); say('the element has none now', of(p), none);
        \\  p.slot = ''; say('back', of(b) + of(u) + of(p), none + plain + plain);
        \\  p.remove(); say('the element is gone', of(b), own);
        \\}
        \\{ // A slot's name.
        \\  const { host, b, slot } = component('<slot name="a"><b></b></slot>');
        \\  host.innerHTML = '<p slot="z"></p>'; say('another name', of(b), own);
        \\  slot.name = 'z'; say('its name', of(b), none);
        \\  slot.name = 'a'; say('another name again', of(b), own);
        \\}
        \\{ // Assigned by script.
        \\  const { host, b, slot } = component('<slot><b></b></slot>', { slotAssignment: 'manual' });
        \\  const p = host.appendChild(document.createElement('p')); say('nothing is assigned', of(b), own);
        \\  slot.assign(p); say('one is', of(b), none);
        \\  slot.assign(); say('none is', of(b), own);
        \\}
        \\{ // A slot in a slot's fallback, and one that an inner host's slot shows.
        \\  const outer = component('<slot><slot name="n"><b></b></slot></slot>');
        \\  say('both are empty', of(outer.b), own); outer.host.innerHTML = '<p slot="n"></p>'; say('the inner one shows', of(outer.b), none);
        \\  outer.host.innerHTML = '<p></p>'; say('the outer one does', of(outer.b), none); outer.host.innerHTML = ''; say('neither does', of(outer.b), own);
        \\  const through = component('<div id="inner"><slot><b></b></slot></div>'), inner = through.root.getElementById('inner').attachShadow({ mode: 'open' });
        \\  inner.innerHTML = '<slot><u></u></slot>'; const u = inner.querySelector('u');
        \\  say('a slot is assigned', of(u), none); say('and shows its fallback', of(through.b), own);
        \\  through.host.textContent = 'text'; say('and then a text', of(u) + of(through.b), none + none);
        \\}
        \\{ // A slot in no shadow tree is an element like another.
        \\  const div = document.body.appendChild(document.createElement('div')); div.innerHTML = '<slot><i>x</i></slot>'; say('in the document', of(div.querySelector('i')), plain);
        \\}
    );
}

test "bst598 fallback: the contents of a slot that shows other nodes have no computed style" {
    try helpers.onFreshThread(fallback);
}

fn animations() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try expectOk(page,
        \\const count = (element) => element.getAnimations().length + ' ' + element.getRootNode().getAnimations().length;
        \\const { host, b } = component('<style>@keyframes k { to { left: 9px } } b { animation: k 100s infinite } i { transition: opacity 100s }</style><slot><b><i></i></b></slot>');
        \\say('shown', count(b), '1 1');
        \\const first = b.getAnimations()[0]; first.currentTime = 5000;
        \\host.textContent = 'text'; say('beside a text', count(b), '0 0'); say('it has ended', first.playState, 'idle');
        \\host.textContent = ''; say('shown again', count(b), '1 1'); say('from its beginning', b.getAnimations()[0] !== first && b.getAnimations()[0].currentTime, 0);
        \\// A transition in it.
        \\const i = b.firstChild; getComputedStyle(i).opacity; i.style.opacity = '0.5'; getComputedStyle(i).opacity; say('a transition', i.getAnimations().length, 1);
        \\host.append(document.createElement('p')); say('it ended too', count(i), '0 0');
        \\host.textContent = ''; say('and does not come back', i.getAnimations().length, 0); say('but the value is there', getComputedStyle(i).opacity, '0.5');
        \\// What script made goes on.
        \\const made = b.animate({ top: ['0px', '9px'] }, 100000);
        \\host.textContent = 'text'; say('the one that script made', count(b), '1 1'); say('runs', made.playState, 'running');
        \\made.cancel(); host.textContent = '';
        \\// A child of a host that no slot takes.
        \\document.head.append(Object.assign(document.createElement('style'), { textContent: '@keyframes d { to { left: 9px } } p { animation: d 100s }' }));
        \\const p = host.appendChild(document.createElement('p')); say('in the slot', count(p), '1 1');
        \\p.slot = 'nowhere'; say('in none', p.getAnimations().length, 0);
        \\p.slot = ''; say('in it again', count(p), '1 1');
    );
}

test "bst598 fallback: the CSS animations of what is in no flat tree end, and begin when it is in one" {
    try helpers.onFreshThread(animations);
}

/// Turn the page's loop until `condition` holds.
fn pumpUntil(page: helpers.Page, condition: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(condition)) {
        _ = try page.browser.runEventLoopBlocking(5);
        const value = try page.evaluate(condition);
        defer testing.allocator.free(value);
        if (std.mem.eql(u8, value, "true")) return;
    }
    const value = try page.evaluate("events.join()");
    defer testing.allocator.free(value);
    std.debug.print("never so: {s}; the events: {s}\n", .{ condition, value });
    return error.NeverSo;
}

fn events() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // No script asks for a style or an animation after the first lines: the page's own frames find what the slot shows.
    try page.run(
        \\globalThis.events = []; globalThis.host = document.body.appendChild(document.createElement('div')); const root = host.attachShadow({ mode: 'open' });
        \\root.innerHTML = '<style>@keyframes k { to { left: 9px } } b { animation: k 100s infinite } i { transition: opacity 100s }</style><slot><b><i></i></b></slot>';
        \\for (const type of ['animationstart', 'animationcancel', 'transitionrun', 'transitioncancel']) root.addEventListener(type, (e) => events.push(type + ' ' + e.target.localName));
        \\const i = root.querySelector('i'); getComputedStyle(i).opacity; i.style.opacity = '0.5'; getComputedStyle(i).opacity;
    );
    try pumpUntil(page, "events.length >= 2");
    try page.run("host.textContent = 'text'");
    try pumpUntil(page, "events.length >= 4");
    try page.run("host.textContent = ''");
    try pumpUntil(page, "events.length >= 5");
    const all = try page.evaluate("[events.slice(0, 2).sort(), events.slice(2, 4).sort(), events.slice(4)].join('; ')");
    defer testing.allocator.free(all);
    try testing.expectEqualStrings("animationstart b,transitionrun i; animationcancel b,transitioncancel i; animationstart b", all);
}

test "bst598 fallback: the page hears that what ran in the fallback was cancelled, and that it began again" {
    try helpers.onFreshThread(events);
}
