//! Lane bst598 (GitHub #1336): a style sheet whose rules are for all that is in some element has what is in those elements styled again, and not the page.
//!
//! A sheet that comes, goes or is written to has the elements styled again that carry a name of a rule's subject (invalidation.zig `invalidateRuleSubjects`).
//! A subject that names nothing, as in `#banner *`, `.stack > * + *` and `.card ::before`, was for everything, whatever stood before it: the sheet of a cookie
//! banner had 22,000 elements styled again and the page laid out whole, 100 ms. So had `@keyframes` that a single element's animation names.
//!
//! - Counted: the styles that are resolved, and the layouts of the whole page.
//! - Guarded: on random pages with random sheets, in the document and in shadow trees, every style is the one that it is when all are made anew.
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
    .{ .what = "all in an element that is not there", .script = "put('#nobody * { color: red } #nobody ::before { content: \"x\" }')" },
    .{ .what = "all in one of three elements", .script = "put('#box * { top: 1px }')" },
    .{ .what = "it goes", .script = "own.remove()" },
    .{ .what = "children, and those behind another", .script = "put('.none > * { top: 1px } .stack > :not(b) ~ :not(b) { top: 1px } [none] > * + * { top: 1px }')" },
    .{ .what = "a state of something in an element", .script = "put('#box :focus { top: 1px } #box:hover * { top: 1px }')" },
    .{ .what = "a style element's text is another", .script = "own.textContent = '#box > * { left: 1px } ul.none li:first-child > * { top: 0 }'" },
    .{ .what = "one that names less further in", .script = "put('#box :is(*, b) :not(u) { left: 2px }')" },
    .{ .what = "the keyframes of an element's animation", .script = "frames.textContent = '@keyframes runs { from { left: 5px } }'; const of = document.querySelector('.runs').getAnimations(); if (of.length !== 1 || of[0].effect.getKeyframes()[0].left !== '5px') throw new Error('its animation: ' + of.length)" },
    .{ .what = "they go", .script = "frames.remove(); if (document.querySelector('.runs').getAnimations().length) throw new Error('it runs on')" },
    // (An element that comes to a shadow root has the root's other children styled again, whatever the sheets say.)
    .{ .what = "all in an element of a shadow tree", .script = "tree.firstChild.textContent = '.in { top: 0 } .none * { top: 1px } .in > * { left: 3px }'" },
};

fn countStyles() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.head.innerHTML = '<style>.runs { animation: runs 9s infinite }</style><style id="frames">@keyframes runs { from { left: 0 } }</style>';
        \\document.body.innerHTML = '<div id="box"><b>one</b> <i>two</i> <u>three</u></div><div class="stack"><b>x</b><i>y</i></div><main>' + '<div><b>one</b> <i>two</i></div>'.repeat(300) + '</main><p class="runs">x</p><section></section>';
        \\globalThis.tree = document.querySelector('section').attachShadow({ mode: 'open' }); tree.innerHTML = '<style>.in { top: 0 }</style><div class="in"><b>x</b></div>' + '<p><b>y</b></p>'.repeat(100);
        \\globalThis.frames = document.getElementById('frames'); globalThis.put = (text) => { globalThis.own = document.createElement('style'); own.textContent = text; document.head.append(own); };
        \\globalThis.readAll = () => { for (const e of [...document.querySelectorAll('*'), ...tree.querySelectorAll('*')]) getComputedStyle(e).color; document.body.offsetHeight; }; readAll();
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
        if (styles > 60 or layouts != 0) std.debug.print("{s}: {d} styles of 1,200 elements, {d} layouts of the whole page\n", .{ step.what, styles, layouts });
        failed = failed or styles > 60 or layouts != 0;
    }
    try std.testing.expect(!failed);
}

test "a sheet for all that is in an element has no other element styled again" {
    try helpers.onFreshThread(countStyles);
}

/// `step()` puts a sheet into the document or a shadow tree, takes one out, writes to one, or moves the elements and their names. `holds()` compares every style
/// with what it is once all are made anew.
const random_page =
    \\{ let seed = @SEED@; const next = (n) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % n; }, one = (list) => list[next(list.length)];
    \\const tags = ['div', 'p', 'b', 'i'], classes = ['a', 'b', 'c'], ids = ['x', 'y', 'z'], sheets = [], roots = [];
    \\const compound = () => one(['*', '*', ':not(.a)', ':first-child', ':is(*, b)', ':not(b):last-child', ':empty', '.a', '.b', '.c', '#x', '#y', '[data-q]', 'div', 'p', 'b', '.a.b', 'i:not(.c)', ':is(.a, #z)', ':is(.b *, p)', ':where(.c)', ':not(:is(div > *))', ':nth-child(2n+1)']);
    \\const selector = (shadow) => { let s = compound(); for (let k = next(4); k > 0; k--) s += one([' ', ' ', ' > ', ' + ', ' ~ ']) + compound(); if (shadow) { const at = next(6); if (at === 0) s = ':host ' + s; if (at === 1) s = ':host(.a) > ' + s; if (at === 2) s = '::slotted(' + one(['*', '.b', ':not(.a)']) + ')'; } return s + (s.includes('slotted') ? '' : one(['', '', '', '::before', '::after'])); };
    \\const value = () => next(9), rule = (shadow) => { const s = selector(shadow); return s + (s.endsWith('::before') || s.endsWith('::after') ? ` { content: '${value()}' }` : one([` { color: rgb(${value()}, 0, 0) }`, ` { margin-left: ${value()}px }`, ` { --v: ${value()} }`])); };
    \\const text = (shadow) => Array.from({ length: 1 + next(3) }, () => rule(shadow)).join(' ');
    \\const tree = (d) => { const e = document.createElement(one(tags)); if (!next(2)) e.className = one(classes) + (next(3) ? '' : ' ' + one(classes)); if (!next(5)) e.id = one(ids); if (!next(5)) e.dataset.q = '1'; for (let k = d ? next(4) : 0; k > 0; k--) e.append(tree(d - 1)); return e; };
    \\for (let k = 0; k < 8; k++) document.body.append(tree(3)); for (const e of [...document.body.children].slice(0, 4)) if (!e.shadowRoot && ['div', 'p'].includes(e.localName)) { const r = e.attachShadow({ mode: 'open' }); r.append(tree(3), document.createElement('slot'), tree(2)); roots.push(r); }
    \\const all = () => [...document.body.querySelectorAll('*'), ...roots.flatMap((r) => [...r.querySelectorAll('*')])].filter((e) => e.localName !== 'style');
    \\globalThis.step = () => { const e = one(all()); switch (next(9)) { case 0: case 1: case 2: case 3: { const into = roots.length && !next(3) ? one(roots) : document.head, s = document.createElement('style'); s.textContent = text(into !== document.head); into.append(s); sheets.push(s); break; }
    \\  case 4: if (sheets.length) sheets.splice(next(sheets.length), 1)[0].remove(); break; case 5: if (sheets.length) { const s = one(sheets); s.textContent = text(s.getRootNode() !== document); } break; case 6: e.className = next(2) ? one(classes) : ''; break; case 7: if (e.localName !== 'slot') e.append(tree(1)); break; default: if (e.parentNode !== document.body && e.localName !== 'slot') e.remove(); } };
    \\const read = () => all().map((e) => { const s = getComputedStyle(e); return s.color + s.marginLeft + s.getPropertyValue('--v') + getComputedStyle(e, '::before').content + getComputedStyle(e, '::after').content; }); let n = 0;
    \\// A registered property reaches every style: each is made anew.
    \\globalThis.holds = () => { const kept = read(); const s = document.createElement('style'); s.textContent = `@property --n${n++} { syntax: '*'; inherits: false }`; document.head.append(s); const anew = read(); s.remove(); read(); const at = kept.findIndex((k, i) => k !== anew[i]); return at < 0 ? 'ok' : `${at}: ${kept[at]} FOR ${anew[at]} with ${sheets.map((x) => (x.getRootNode() === document ? '' : 'in a tree ') + x.textContent).join(' | ')}`; }; read(); }
;

fn asMadeAnew() !void {
    var prng = std.Random.DefaultPrng.init(std.testing.random_seed ^ 0x3015);
    // Five pages a run, each another one: ten took a busy machine 174 of 300 s (GitHub #2202).
    for (0..5) |_| {
        const seed = prng.random().int(u31) | 1;
        errdefer std.debug.print("a random page of seed {d}\n", .{seed});
        const page = try helpers.Page.open();
        defer page.close();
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

test "on random pages with random sheets every style is the one that it is when it is made anew" {
    try helpers.onFreshThread(asMadeAnew);
}
