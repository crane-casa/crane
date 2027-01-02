//! A static NodeList that counts on a tree to keep its nodes (dom.node_holds.ListNodes, GitHub #934) gives script the nodes that the search
//! found, in every way that one of them can leave that tree, with collections and slices of the teardown between. Each is known here by a
//! number alone: a node that the test itself kept would prove nothing.
const std = @import("std");
const h = @import("refcount_holders_helpers.zig");
const own_seeds = @import("own_seeds.zig");
const testing = h.testing;
const Page = h.Page;
const onFreshThread = h.onFreshThread;

const page_script =
    \\globalThis.next = 0;
    \\globalThis.element = (tag, ...children) => { const made = document.createElement(tag); made.dataset.n = next++; made.append(...children); return made; };
    \\globalThis.numbers = (nodes) => Array.prototype.map.call(nodes, (node) => node.dataset.n).join();
    \\// A list, and what it is to give: the numbers of its nodes and those of their children.
    \\globalThis.taken = (list) => ({ list, want: numbers(list), below: Array.from(list, (node) => numbers(node.children)).join('|') });
    \\globalThis.check = (name, { list, want, below }, moved) => {
    \\  if (numbers(list) !== want) throw new Error(name + ': ' + numbers(list) + ' for ' + want);
    \\  if (!moved && Array.from(list, (node) => numbers(node.children)).join('|') !== below) throw new Error(name + ': another tree');
    \\  for (let i = 0; i < list.length; i++) if (list[i] !== list.item(i) || Array.prototype.indexOf.call(list, list[i]) !== i) throw new Error(name + ': item ' + i);
    \\};
;

/// What takes `host`'s child `middle`, or something of it, out of its tree. `host` has three children, each with two of its own; `list` finds
/// the elements of all of them.
const ways = [_][]const u8{
    "middle.remove()",
    "host.removeChild(middle)",
    "host.replaceChild(element('u'), middle)",
    "middle.replaceWith(element('u'), 'text')",
    "middle.replaceWith()",
    "host.textContent = ''",
    "host.textContent = 'text'",
    "host.innerHTML = ''",
    "host.innerHTML = '<u>new</u>'",
    "middle.outerHTML = '<u>new</u>'",
    "middle.innerHTML = ''",
    "host.replaceChildren()",
    "host.replaceChildren(element('u'))",
    "host.replaceChildren(middle)",
    "document.body.append(middle)",
    "document.body.prepend(middle.firstChild, middle.lastChild)",
    "element('u').append(middle)",
    "document.createDocumentFragment().append(middle, host.firstChild)",
    "host.insertBefore(middle, host.firstChild)",
    "host.lastChild.append(middle)",
    "document.body.moveBefore(middle, null)",
    "host.moveBefore(middle.firstChild, middle)",
    "document.adoptNode(middle)",
    "document.implementation.createHTMLDocument('').adoptNode(middle)",
    "document.implementation.createHTMLDocument('').body.append(middle)",
    "document.implementation.createHTMLDocument('').adoptNode(host)",
    "(() => { const t = document.createElement('template'); t.content.append(middle); })()",
    "(() => { const r = new Range(); r.selectNode(middle); r.deleteContents(); })()",
    "(() => { const r = new Range(); r.selectNodeContents(middle); r.extractContents(); })()",
    "(() => { const r = new Range(); r.setStart(host.firstChild, 1); r.setEnd(host.lastChild, 1); r.deleteContents(); })()",
    "(() => { const r = new Range(); r.setStart(host.firstChild, 1); r.setEnd(host.lastChild, 1); r.extractContents(); })()",
    "(() => { const r = new Range(); r.selectNode(middle); r.surroundContents(element('u')); })()",
    "(() => { const s = document.getSelection(); s.selectAllChildren(host); s.deleteFromDocument(); })()",
    "host.remove()",
    "(() => { const parent = host.parentNode; if (parent) parent.innerHTML = '<u></u>'; })()",
    "document.body.innerHTML = ''",
    "document.body.remove()",
    "document.body = element('body')",
    "document.documentElement.remove()",
    "document.open()",
    "document.replaceChildren()",
};

/// What `host` is of when `list` is made: of the page's own tree, of trees in no document, of a shadow tree, of a template's contents, of
/// another document.
const places = [_][]const u8{
    "document.body.append(host)",
    "document.body.appendChild(element('section')).append(host)",
    "element('section').append(host)",
    "document.createDocumentFragment().append(host)",
    "(() => { const t = document.body.appendChild(document.createElement('template')); t.content.append(host); })()",
    "document.body.appendChild(element('section')).attachShadow({ mode: 'open' }).append(host)",
    "element('section').attachShadow({ mode: 'closed' }).append(host)",
    "document.implementation.createHTMLDocument('').body.append(host)",
    "0",
};

fn everyWay() !void {
    for (places) |place| {
        const page = try Page.open();
        defer page.close();
        try page.run(page_script);
        inline for (ways, 0..) |way, at| {
            errdefer std.debug.print("way {d}, {s}, host by {s}\n", .{ at, way, place });
            var buffer: [2048]u8 = undefined;
            try page.run(try std.fmt.bufPrint(&buffer,
                \\(() => {{
                \\  if (!document.documentElement) document.append(document.createElement('html'));
                \\  if (!document.body) document.documentElement.append(document.createElement('body'));
                \\  const host = element('div', element('p', element('a'), element('b')), element('p', element('a'), 'text', element('b')), element('p', element('a'), element('b')));
                \\  {s};
                \\  const middle = host.children[1];
                \\  globalThis.all = taken(host.querySelectorAll('*'));
                \\  globalThis.some = taken(host.querySelectorAll('p > b, p > a'));
                \\  globalThis.one = taken((host.isConnected ? document : host).querySelectorAll('p:nth-child(2) > b'));
                \\  try {{ {s}; }} catch (error) {{ if (!(error instanceof DOMException)) throw error; }}
                \\}})();
            , .{ place, way }));
            try page.run("check('at once', all, true); check('at once', some, true); check('at once', one, true);");
            try page.run("TestUtils.gc();");
            _ = try page.browser.runEventLoopBlocking(1);
            try page.run("check('all', all, true); check('some', some, true); check('one', one, true); all = some = one = null;");
        }
    }
}

test "a static list gives the nodes it found, whatever takes them out of their tree" {
    try onFreshThread(everyWay);
}

fn everyWayWithNothingElse() !void {
    // The list alone keeps what it found: nothing of the tree has been given to script but by the list.
    const page = try Page.open();
    defer page.close();
    try page.run(page_script);
    try page.run(
        \\globalThis.host = document.body.appendChild(element('div'));
        \\globalThis.lists = [];
        \\for (let i = 0; i < 40; i++) {
        \\  host.innerHTML = '<ul>' + Array.from({ length: 30 }, (_, k) => '<li data-n=' + (i * 100 + k) + '><b data-n=' + (i * 100 + 50 + k) + '></b></li>').join('') + '</ul>';
        \\  lists.push({ list: (i % 2 ? host : document).querySelectorAll('li'), first: i * 100 });
        \\}
        \\host.textContent = '';
    );
    try page.collect();
    try page.run(
        \\for (const { list, first } of lists) {
        \\  if (list.length !== 30) throw new Error('length ' + list.length);
        \\  for (let k = 0; k < 30; k++) if (list[k].dataset.n !== String(first + k) || list[k].firstChild.dataset.n !== String(first + 50 + k) || list[k].parentNode !== list[0].parentNode || list[k].isConnected) throw new Error('item ' + k + ' of ' + first);
        \\}
        \\// And only the list: with it they go.
        \\globalThis.weak = lists.map(({ list }) => new WeakRef(list[7]));
        \\lists = null;
    );
    try page.collect();
    try page.collect();
    try page.run("if (weak.some((one) => one.deref() !== undefined)) throw new Error('a node outlives the last list that has it');");
}

test "a static list alone keeps the nodes that left their tree, and no longer than it lives" {
    try onFreshThread(everyWayWithNothingElse);
}

fn aFrameThatEnds() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(page_script);
    for (0..3) |_| {
        try page.run(
            \\(() => {
            \\  const frame = document.body.appendChild(document.createElement('iframe'));
            \\  const inside = frame.contentDocument;
            \\  inside.body.innerHTML = '<p data-n=1><b data-n=2></b></p><p data-n=3></p>';
            \\  globalThis.ofFrame = taken(inside.querySelectorAll('p, b'));
            \\  frame.remove();
            \\})();
        );
        try page.collect();
        try page.run("check('of a frame that went', ofFrame); if (ofFrame.list[0].ownerDocument.body !== ofFrame.list[0].parentNode) throw new Error('its document'); ofFrame.list[0].remove(); TestUtils.gc(); check('after a removal in it', ofFrame);");
        try page.collect();
        try page.run("check('at last', ofFrame); ofFrame = null;");
        try page.collect();
    }
}

test "a static list keeps the nodes of a document whose frame went" {
    try onFreshThread(aFrameThatEnds);
}

/// The model: each list with the numbers it is to give, and what a page does with a tree at random. `step` does `count` things, and says
/// what one of them broke.
const model =
    \\let seed = @SEED@;
    \\const random = (below) => { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; return (seed >>> 0) % below; };
    \\const roots = [document.body, element('section'), document.createDocumentFragment(), document.implementation.createHTMLDocument('').body, document.body.appendChild(element('section')).attachShadow({ mode: 'open' })];
    \\const grown = (depth) => element('abcp'[random(4)], ...Array.from({ length: depth ? random(4) : 0 }, () => random(5) ? grown(depth - 1) : 'text'));
    \\const root = () => roots[random(roots.length)];
    \\const some = (within = root()) => { const found = within.querySelectorAll('*'); return found.length ? found[random(found.length)] : null; };
    \\const lists = [];
    \\const things = [
    \\  () => root().append(grown(3)),
    \\  () => { const at = some(); if (at) at.append(grown(2), grown(1)); },
    \\  () => { const at = some(); if (at) at.before(grown(2)); },
    \\  () => { const list = root().querySelectorAll(['*', 'a', 'b, c', 'p > a', ':nth-child(2)'][random(5)]); lists.push({ list, want: numbers(list) }); },
    \\  () => { const at = some(); if (at) { const list = at.querySelectorAll('*'); lists.push({ list, want: numbers(list) }); } },
    \\  () => { if (lists.length > 40) lists.splice(random(lists.length), 1 + random(20)); },
    \\  () => { const one = some(); if (one) one.remove(); },
    \\  () => { const one = some(); if (one) one.replaceWith(grown(2)); },
    \\  () => { const one = some(); if (one) one.textContent = random(2) ? '' : 'text'; },
    \\  () => { const one = some(); if (one) one.innerHTML = random(2) ? '' : '<b data-n=' + next++ + '></b><a data-n=' + next++ + '></a>'; },
    \\  () => { const one = some(), to = some(); if (one && to && !one.contains(to)) to.append(one); },
    \\  () => { const one = some(), to = root(); if (one && !one.contains(to)) to.prepend(one); },
    \\  () => { const one = some(), to = some(); if (one && to && one.isConnected && to.isConnected && one.ownerDocument === to.ownerDocument && !one.contains(to)) to.moveBefore(one, to.firstChild); },
    \\  () => { const one = some(); if (one) { const all = document.createDocumentFragment(); all.append(...one.childNodes); root().append(all); } },
    \\  () => { const one = some(); if (one) { const range = new Range(); range.selectNodeContents(one); random(2) ? range.deleteContents() : root().append(range.extractContents()); } },
    \\  () => { const one = some(); if (one && !random(4)) root().append(one.cloneNode(true)); },
    \\  () => { const at = random(roots.length); if (at === 1) roots[at] = element('section', ...roots[at].childNodes); if (at === 2) { const fresh = document.createDocumentFragment(); fresh.append(roots[at]); roots[at] = fresh; } },
    \\  () => { if (!random(30)) root().replaceChildren(); },
    \\];
    \\globalThis.step = (count) => {
    \\  for (let i = 0; i < count; i++) {
    \\    const thing = random(things.length);
    \\    // (A node does not go into a shadow tree whose host is in it: DOM 4.2.3, "ensure pre-insertion validity", step 2.)
    \\    try { things[thing](); } catch (e) { if (e.name !== 'HierarchyRequestError') throw e; }
    \\    // One of them each time, and every one at the end of a step.
    \\    const { list, want } = lists[random(lists.length || 1)] ?? { list: [], want: '' };
    \\    if (numbers(list) !== want) throw new Error('after ' + things[thing] + ': ' + numbers(list) + ' for ' + want);
    \\    if (!random(400)) TestUtils.gc();
    \\  }
    \\  for (const within of roots) if (within.querySelectorAll('*').length > 400) within.replaceChildren();
    \\};
    \\globalThis.finish = () => { for (const { list, want } of lists) if (numbers(list) !== want) throw new Error('at the end: ' + numbers(list) + ' for ' + want); return lists.length; };
;

fn aPageAtRandom() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(page_script);
    const seed = own_seeds.first(0x715);
    errdefer std.debug.print("the page of seed {d}\n", .{seed});
    var number: [16]u8 = undefined;
    const seeded = try std.mem.replaceOwned(u8, testing.allocator, model, "@SEED@", try std.fmt.bufPrint(&number, "{d}", .{seed}));
    defer testing.allocator.free(seeded);
    try page.run(seeded);
    // Between the scripts the deferred teardown has its slices, and what the lists let go of is freed.
    for (0..32) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        try page.run("step(150);");
        _ = try page.browser.runEventLoopBlocking(1);
        if (round % 8 == 7) try page.run("finish();");
        if (round % 16 == 15) try page.collect();
    }
    try page.run("if (finish() < 10) throw new Error('too few lists to say anything');");
}

test "static lists over a page that changes at random give what each found" {
    try onFreshThread(aPageAtRandom);
}
