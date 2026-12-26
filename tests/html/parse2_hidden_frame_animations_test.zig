//! Nothing runs where nothing can show it (GitHub #1158): a document whose frame has no box - the frame is `display: none`, or below one that
//! is, or in no slot of its host, or in a frame of that kind - has no CSS animation and no CSS transition. They end with the box, and begin anew
//! with it; what a script made with `animate()` goes on. So it is with what a slot does not show, since the slot has a node assigned to it.
//!
//! CSS Animations 1 section 3: "setting the display property to none will terminate any running animation applied to the element and its
//! descendants"; CSS Transitions 2 section 3 says the same of an element that is not being rendered. Every answer here is Chrome 159's to the
//! same page, and Firefox 162's but for two: Firefox tells a hidden frame of nothing until it is shown, and has the animations of a frame in a
//! closed `<details>` (wpt-results/lanes/parse2/evidence/hidden-frames-*.txt).
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const helpers = @import("edges_node_holders_helpers.zig");

const setup =
    \\globalThis.css = '@keyframes k { to { left: 9px } } p, b { position: relative; left: 0 } p { animation: k 100s infinite } b { transition: left 100s } b.on { left: 90px }';
    \\globalThis.inner = `<!doctype html><style>${css}</style><p>x</p><b>y</b>`; globalThis.loaded = 0;
    \\globalThis.make = (where, style, srcdoc = inner) => {
    \\  const f = document.createElement('iframe'); f.style.cssText = style; f.srcdoc = srcdoc; f.onload = () => loaded++; where.append(f); return f;
    \\};
    \\globalThis.put = (name) => document.body.appendChild(document.createElement(name));
;

const page_script =
    \\const say = (what, got, wanted) => { if (String(got) !== String(wanted)) throw new Error(`${what}: ${got}, not ${wanted}`); };
    \\const count = (f) => f.contentDocument.getAnimations().length, of = (f, s) => f.contentDocument.querySelector(s), left = (f, s) => f.contentWindow.getComputedStyle(of(f, s)).left;
;

fn expectOk(page: helpers.Page, comptime source: []const u8) !void {
    const said = try page.evaluate("(() => { try {\n" ++ page_script ++ source ++ "\nreturn 'ok'; } catch (error) { return String(error); } })()");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("ok", said);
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
    const value = try page.evaluate("String(loaded) + ' loaded; ' + (globalThis.events || []).join()");
    defer testing.allocator.free(value);
    std.debug.print("never so: {s}; {s}\n", .{ condition, value });
    return error.NeverSo;
}

fn asked() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup ++
        \\globalThis.f = make(document.body, 'display: none'); globalThis.g = make(globalThis.div = put('div'), ''); globalThis.h = make(globalThis.details = put('details'), '');
        \\globalThis.i = make(globalThis.host = put('div'), ''); globalThis.outer = make(document.body, '', `<!doctype html><style>${css}</style><p>o</p>`);
    );
    try pumpUntil(page, "loaded === 5");
    try page.run("globalThis.nested = outer.contentDocument.createElement('iframe'); nested.srcdoc = inner; nested.onload = () => loaded++; outer.contentDocument.body.append(nested);");
    try pumpUntil(page, "loaded === 6");
    try expectOk(page,
        \\say('a frame that was never shown', count(f), 0); say('its style', JSON.stringify(left(f, 'p')), '""');
        \\f.style.display = ''; say('it is shown', count(f), 1); const first = f.contentDocument.getAnimations()[0]; first.currentTime = 5000;
        \\f.style.display = 'none'; say('it is hidden: the state', first.playState, 'idle'); say('it is hidden', count(f), 0);
        \\f.style.display = ''; say('it is shown again', count(f), 1); const second = f.contentDocument.getAnimations()[0]; say('another animation', second !== first, true); say('from its beginning', second.currentTime, 0);
        \\f.style.display = 'none'; f.style.display = ''; say('hidden and shown, and nobody asked between', f.contentDocument.getAnimations()[0] === second, true);
        \\// A transition.
        \\const b = of(f, 'b'); left(f, 'b'); b.className = 'on'; left(f, 'b'); say('a transition', b.getAnimations().length, 1); const run = b.getAnimations()[0];
        \\f.style.display = 'none'; say('its state in a hidden frame', run.playState, 'idle'); say('none in a hidden frame', b.getAnimations().length, 0);
        \\f.style.display = ''; say('it does not come back', b.getAnimations().length, 0); say('but the value is there', left(f, 'b'), '90px');
        \\f.style.display = 'none'; count(f); b.className = ''; count(f); f.style.display = ''; say('a change in a hidden frame begins none', b.getAnimations().length, 0); say('and the value is there', left(f, 'b'), '0px');
        \\// A script's.
        \\const made = b.animate({ left: ['0px', '50px'] }, 100000); f.style.display = 'none'; say('what a script made', count(f), 1); say('runs', made.playState, 'running');
        \\const later = b.animate({ left: ['0px', '50px'] }, 100000); say('and what it makes there', count(f), 2); later.cancel(); f.style.display = ''; say('with the others', count(f), 2); made.cancel();
    );
    try expectOk(page,
        \\// What keeps a frame from having a box, and what does not.
        \\say('in a div', count(g), 1);
        \\div.style.display = 'none'; say('that is not displayed', count(g), 0); div.style.display = ''; say('and is again', count(g), 1);
        \\div.style.visibility = 'hidden'; say('that is not visible', count(g), 1); div.style.visibility = '';
        \\div.style.contentVisibility = 'hidden'; say('whose contents are skipped', count(g), 1); div.style.contentVisibility = '';
        \\g.style.cssText = 'width: 0; height: 0; border: 0'; say('0 by 0', count(g), 1);
        \\g.style.cssText = 'display: contents'; say('with no box of its own', count(g), 0); g.style.cssText = '';
        \\say('in a closed details', count(h), 0); details.open = true; say('that is opened', count(h), 1); details.open = false; say('and closed again', count(h), 1);
        \\say('in a host', count(i), 1); const root = host.attachShadow({ mode: 'open' }); say('that shows its shadow tree', count(i), 0);
        \\root.innerHTML = '<slot></slot>'; say('and has a slot for it', count(i), 1);
        \\// A frame in a frame.
        \\say('a frame in a frame', count(nested), 1); outer.style.display = 'none'; say('the outer one is hidden', count(outer), 0); say('and so is the inner one', count(nested), 0);
        \\say('which has no style', JSON.stringify(left(nested, 'p')), '""'); outer.style.display = ''; say('shown again', count(outer) + ' ' + count(nested), '1 1');
        \\// Its document goes on without it.
        \\const gone = f.contentDocument, last = gone.getAnimations()[0]; f.remove(); say('the frame is taken out', gone.getAnimations().length, 0); say('and what ran', last.playState, 'idle');
    );
}

test "parse2 hidden frame: what is in a frame that has no box has no CSS animation and no transition, and has them when the frame is shown" {
    try helpers.onFreshThread(asked);
}

fn heard() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // The page around has no animation, and no script asks for one after this: the page's own frames find what is shown.
    try page.run(setup ++
        \\globalThis.events = []; globalThis.f = make(document.body, 'display: none');
        \\globalThis.listen = (d) => { for (const type of ['animationstart', 'animationcancel', 'transitionrun', 'transitioncancel']) d.addEventListener(type, (e) => events.push(type + ' ' + e.target.localName)); };
    );
    try pumpUntil(page, "loaded === 1");
    try page.run("listen(f.contentDocument); f.style.display = '';");
    try pumpUntil(page, "events.length >= 1");
    try page.run("const b = f.contentDocument.querySelector('b'); f.contentWindow.getComputedStyle(b).left; b.className = 'on';");
    try pumpUntil(page, "events.length >= 2");
    try page.run("f.style.display = 'none';");
    try pumpUntil(page, "events.length >= 4");
    try page.run("f.style.display = '';");
    try pumpUntil(page, "events.length >= 5");
    const all = try page.evaluate("[events.slice(0, 2), events.slice(2, 4).sort(), events.slice(4)].join('; ')");
    defer testing.allocator.free(all);
    try testing.expectEqualStrings("animationstart p,transitionrun b; animationcancel p,transitioncancel b; animationstart p", all);
}

test "parse2 hidden frame: a frame hears that what ran in it was cancelled when it was hidden, and that it began when it was shown" {
    try helpers.onFreshThread(heard);
}

/// Chrome 160 the same. Firefox 162 runs on what the slot shows no longer, but for what never was shown.
fn inASlot() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try expectOk(page,
        \\const inner = '<style>@keyframes k { to { left: 9px } } p { position: relative; animation: k 100s infinite } b { position: relative; left: 0; transition: left 100s } b.on { left: 90px }</style><slot><p>x</p><b>y</b></slot>';
        \\const make = (text) => { const host = document.body.appendChild(document.createElement('div')); host.append(...text); const root = host.attachShadow({ mode: 'open' }); root.innerHTML = inner; return root; };
        \\const root = make([]), p = root.querySelector('p'), b = root.querySelector('b'), runs = (e) => e.getAnimations().length;
        \\say('what a slot shows of its own', runs(p), 1); getComputedStyle(b).left; b.className = 'on'; getComputedStyle(b).left; say('a transition', runs(b), 1);
        \\const [first] = p.getAnimations(), [moving] = b.getAnimations(), made = p.animate({ opacity: [0, 1] }, 100000);
        \\const given = root.host.appendChild(document.createElement('i')); say('the slot has a node', runs(p), 1); say('what is left', p.getAnimations()[0] === made, true); say('its state', made.playState, 'running');
        \\say('the animation', first.playState, 'idle'); say('no transition', runs(b), 0); say('and its state', moving.playState, 'idle');
        \\given.remove(); say('the node goes', runs(p), 2); say('another animation', p.getAnimations().includes(first), false); say('the transition does not come back', runs(b), 0); say('its value is there', getComputedStyle(b).left, '90px');
        \\const never = make(['text']); say('never shown', runs(never.querySelector('p')), 0); say('in the whole tree', never.getAnimations().length, 0);
    );
}

test "parse2 hidden frame: what a slot does not show, since it has a node, has no CSS animation and no transition" {
    try helpers.onFreshThread(inASlot);
}
