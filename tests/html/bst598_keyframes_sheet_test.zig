//! Lane bst598 (GitHub #1318): a style sheet with `@keyframes` that comes to the document, or goes, has the elements styled again that name them, and not all.
//!
//! The change of a sheet is scoped to what its selectors name, but for rules that reach further, and `@keyframes` in the document's own tree was taken for one of
//! those: a consent banner's sheet had 22,000 elements styled again and the page laid out whole. It changes the style of no element but one whose
//! animation-name says its name, and the engine keeps the names that some style had (engine.zig `AnimationNames`).
//!
//! - Counted: the styles that are resolved, and the layouts of the whole page.
//! - Guarded: the animations that begin, end and change with the keyframes, in the document, in shadow trees and for hosts and pseudo-elements, and on random
//!   pages against what every style says when all are made anew.
const std = @import("std");
const dom = @import("dom");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;

const Counts = struct {
    styles: u64,
    whole_layouts: u64,

    fn of(page: helpers.Page) !Counts {
        const realm = (page.browser.current_context.?.document_instance orelse return error.NoDocument).ctx;
        return .{ .styles = dom.animations.effect_stack.nextStyleSerial(realm), .whole_layouts = platform.adapter.layoutFullPasses(html.platform_state.of(realm) orelse return error.NoPlatform) };
    }
};

const counted = [_]struct { what: []const u8, script: []const u8 }{
    .{ .what = "a sheet with keyframes comes", .script = "put('@keyframes fresh { from { top: 0 } } .none { color: red }')" },
    .{ .what = "it goes", .script = "own.remove()" },
    .{ .what = "one with keyframes for an element of its own comes", .script = "put('@keyframes own { from { top: 0 } } .own { animation: own 1s infinite }'); box.innerHTML = '<p class=\"own\">x</p>'; if (box.firstChild.getAnimations().length !== 1) throw new Error('no animation')" },
    .{ .what = "a style element's text gets others", .script = "put('@keyframes first { from { top: 0 } }'); readAll(); own.textContent = '@keyframes other { to { top: 1px } } .none { top: 0 }'" },
};

fn countStyles() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // The page has an animation that runs, whose name nobody of these says.
    try page.run(
        \\document.head.innerHTML = '<style>@keyframes runs { from { left: 0 } } .runs { animation: runs 9s infinite }</style>';
        \\document.body.innerHTML = '<div id="box"></div><main>' + '<div><b>one</b> <i>two</i></div>'.repeat(300) + '</main><p class="runs">x</p>';
        \\globalThis.box = document.getElementById('box'); globalThis.put = (text) => { globalThis.own = document.createElement('style'); own.textContent = text; document.head.append(own); };
        \\globalThis.readAll = () => { for (const e of document.querySelectorAll('*')) getComputedStyle(e).color; document.body.offsetHeight; }; readAll();
    );
    var failed = false;
    for (counted) |step| {
        errdefer std.debug.print("{s}\n", .{step.what});
        const before: Counts = try .of(page);
        const script = try std.fmt.allocPrint(a, "{{ {s}; readAll(); }}", .{step.script});
        defer a.free(script);
        try page.run(script);
        const now: Counts = try .of(page);
        const styles = now.styles - before.styles;
        const layouts = now.whole_layouts - before.whole_layouts;
        if (styles > 60 or layouts != 0) std.debug.print("{s}: {d} styles of 900 elements, {d} layouts of the whole page\n", .{ step.what, styles, layouts });
        failed = failed or styles > 60 or layouts != 0;
    }
    try std.testing.expect(!failed);
}

test "a sheet with keyframes that no style names has no other element styled again" {
    try helpers.onFreshThread(countStyles);
}

/// `said()`: of each element with an id, the names of its animations, and what the first one's first keyframe says of `left`.
const tools =
    \\globalThis.sheet = (text, into = document.head) => { const s = document.createElement('style'); s.textContent = text; into.append(s); return s; };
    \\globalThis.trees = () => { const all = []; const walk = (n) => { for (const e of n.querySelectorAll('*')) { all.push(e); if (e.shadowRoot) walk(e.shadowRoot); } }; walk(document); return all; };
    \\globalThis.said = () => trees().filter((e) => e.id).map((e) => { const of = e.getAnimations({ subtree: false }), before = e.getAnimations({ subtree: true }).filter((x) => x.effect.pseudoElement); return e.id + ':' + of.map((x) => x.animationName + '/' + x.effect.getKeyframes()[0].left).join('+') + (before.length ? '(' + before.map((x) => x.effect.pseudoElement + x.animationName).join() + ')' : ''); }).join(' ');
    \\globalThis.frames_ = (name, left) => `@keyframes ${name} { from { left: ${left}px } }`;
;

/// Firefox 162 answers so but for the shadow tree's element, whose animation it begins only when the document has the keyframes first; Chrome 160 neither that
/// one's, nor a style attribute's, nor a host's. A name is looked for in the tree that says it and then in those around it (CSS Scoping 1, 3.5), whenever its
/// keyframes come.
const cases = [_]struct { what: []const u8, script: []const u8, want: []const u8 }{
    .{ .what = "keyframes that come after the element that names them", .want = "p: | p:a/1px | p:", .script = "sheet('.x { animation: a 9s }'); document.body.innerHTML = '<p id=p class=x></p>'; say(); const s = sheet(frames_('a', 1)); say(); s.remove(); say();" },
    .{ .what = "for a style attribute", .want = "p: | p:a/1px", .script = "document.body.innerHTML = '<p id=p style=\"animation: a 9s\"></p>'; say(); sheet(frames_('a', 1)); say();" },
    .{ .what = "the last ones of a name", .want = "p:a/1px | p:a/2px | p:a/1px", .script = "sheet(frames_('a', 1) + '.x { animation: a 9s }'); document.body.innerHTML = '<p id=p class=x></p>'; say(); const s = sheet(frames_('a', 2)); say(); s.remove(); say();" },
    .{ .what = "a second name of a list", .want = "p:a/1px | p:a/1px+b/2px | p:b/2px", .script = "const s = sheet(frames_('a', 1)); sheet('.x { animation: a 9s, b 9s }'); document.body.innerHTML = '<p id=p class=x></p>'; say(); sheet(frames_('b', 2)); say(); s.remove(); say();" },
    .{ .what = "a pseudo-element's", .want = "p: | p:(::beforea)", .script = "sheet('.x::before { content: \"y\"; animation: a 9s }'); document.body.innerHTML = '<p id=p class=x></p>'; say(); sheet(frames_('a', 1)); say();" },
    .{ .what = "a shadow tree's element finds the document's", .want = "h: q: | h: q:a/1px | h: q:", .script = "document.body.innerHTML = '<div id=h></div>'; const r = h.attachShadow({ mode: 'open' }); r.innerHTML = '<style>p { animation: a 9s }</style><p id=q></p>'; say(); const s = sheet(frames_('a', 1)); say(); s.remove(); say();" },
    .{ .what = "a host by its own tree's rule", .want = "h: | h:a/1px", .script = "document.body.innerHTML = '<div id=h></div>'; h.attachShadow({ mode: 'open' }).innerHTML = '<style>:host { animation: a 9s }</style>'; say(); sheet(frames_('a', 1)); say();" },
    .{ .what = "a tree's own keyframes go before the document's", .want = "h: q:a/3px | h: q:a/3px", .script = "document.body.innerHTML = '<div id=h></div>'; h.attachShadow({ mode: 'open' }).innerHTML = '<style>' + frames_('a', 3) + ' p { animation: a 9s }</style><p id=q></p>'; say(); sheet(frames_('a', 1)); say();" },
    .{ .what = "one that is not shown yet", .want = "p: | p: | p:a/1px", .script = "sheet('.x { animation: a 9s } .off { display: none }'); document.body.innerHTML = '<div class=off><p id=p class=x></p></div>'; say(); sheet(frames_('a', 1)); say(); document.body.firstChild.className = ''; say();" },
    .{ .what = "a class that names them comes with the sheet", .want = "p: | p:a/1px", .script = "sheet('p { color: red }'); document.body.innerHTML = '<p id=p class=x></p>'; say(); sheet(frames_('a', 1) + '.x { animation: a 9s }'); say();" },
    .{ .what = "a disabled sheet's", .want = "p: | p:a/1px | p:", .script = "sheet('.x { animation: a 9s }'); const s = sheet(frames_('a', 1)); s.sheet.disabled = true; document.body.innerHTML = '<p id=p class=x></p>'; say(); s.sheet.disabled = false; say(); s.sheet.disabled = true; say();" },
    .{ .what = "an adopted sheet's", .want = "p: | p:a/1px | p:", .script = "sheet('.x { animation: a 9s }'); document.body.innerHTML = '<p id=p class=x></p>'; say(); const s = new CSSStyleSheet(); s.replaceSync(frames_('a', 1)); document.adoptedStyleSheets = [s]; say(); document.adoptedStyleSheets = []; say();" },
    .{ .what = "a name in quotes, and one in another case", .want = "p: q: | p:a/1px q: | p:a/1px q:A/2px", .script = "document.body.innerHTML = '<p id=p style=\"animation: a 9s\"></p><p id=q style=\"animation: A 9s\"></p>'; say(); sheet('@keyframes \"a\" { from { left: 1px } }'); say(); sheet(frames_('A', 2)); say();" },
};

fn eachCase() !void {
    for (cases) |case| {
        errdefer std.debug.print("{s}\n", .{case.what});
        const page = try helpers.Page.open();
        defer page.close();
        try page.run(tools);
        try page.run("globalThis.out = []; globalThis.say = () => out.push(said());");
        const script = try std.fmt.allocPrint(a, "{{ {s} }}", .{case.script});
        defer a.free(script);
        try page.run(script);
        const said = try page.evaluate("out.join(' | ')");
        defer a.free(said);
        try std.testing.expectEqualStrings(case.want, said);
    }
}

test "an element that names keyframes has the animation when they come, another when others do, and none when they go" {
    try helpers.onFreshThread(eachCase);
}

/// `step()` puts a sheet into the document or a shadow tree, takes one out or writes to one, gives an element another animation, or shows and hides a box.
const random_page =
    \\{ let seed = @SEED@; const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; }, one = (list) => list[next(list.length)];
    \\const names = ['a', 'b', 'c', 'd'], sheets = [], hosts = []; let ids = 0;
    \\const rule = () => { switch (next(6)) { case 0: case 1: return frames_(one(names), next(5)); case 2: return `.${one(names)} { animation: ${one(names)} 9s }`; case 3: return `.${one(names)} { color: rgb(${next(5)}, 0, 0) }`; case 4: return `:host { animation-name: ${one(names)}, ${one(names)} }`; default: return `.${one(names)}::before { content: 'x'; animation: ${one(names)} 9s }`; } };
    \\const text = () => Array.from({ length: 1 + next(3) }, rule).join(' ');
    \\for (let i = 0; i < 12; i++) { const e = document.createElement('div'); e.id = 'e' + ids++; e.className = one(names); document.body.append(e); if (i % 3 === 0) { e.attachShadow({ mode: 'open' }).innerHTML = `<p id=e${ids++} class=${one(names)}></p><slot></slot>`; hosts.push(e.shadowRoot); e.innerHTML = `<b id=e${ids++} class=${one(names)}></b>`; } }
    \\const all = trees().filter((e) => e.id);
    \\globalThis.step = () => { switch (next(8)) { case 0: case 1: case 2: { const s = sheet(text(), next(3) ? document.head : one(hosts)); sheets.push(s); break; } case 3: case 4: if (sheets.length) sheets.splice(next(sheets.length), 1)[0].remove(); break; case 5: if (sheets.length) one(sheets).textContent = text(); break; case 6: one(all).className = one(names); break; default: { const e = one(all); e.style.display = e.style.display ? '' : 'none'; } } };
    \\const read = () => said() + ' ' + all.map((e) => getComputedStyle(e).color + getComputedStyle(e).animationName).join(); let n = 0;
    \\// A registered property reaches every style: each is made anew.
    \\globalThis.holds = () => { const kept = read(); const s = sheet(`@property --n${n++} { syntax: '*'; inherits: false }`); const anew = read(); s.remove(); read(); return kept === anew ? 'ok' : kept + ' FOR ' + anew; }; }
;

fn asMadeAnew() !void {
    var prng = std.Random.DefaultPrng.init(std.testing.random_seed ^ 0x1318);
    for (0..8) |_| {
        const seed = prng.random().int(u31) | 1;
        errdefer std.debug.print("a random page of seed {d}\n", .{seed});
        const page = try helpers.Page.open();
        defer page.close();
        try page.run(tools);
        var number: [16]u8 = undefined;
        const script = try std.mem.replaceOwned(u8, a, random_page, "@SEED@", try std.fmt.bufPrint(&number, "{d}", .{seed}));
        defer a.free(script);
        try page.run(script);
        for (0..25) |round| {
            errdefer std.debug.print("round {d}\n", .{round});
            try page.run("for (let i = 0; i < 2; i++) step();");
            const said = try page.evaluate("holds()");
            defer a.free(said);
            try std.testing.expectEqualStrings("ok", said);
        }
    }
}

test "on random pages the animations are those that every style has when it is made anew" {
    try helpers.onFreshThread(asMadeAnew);
}
