//! `querySelectorAll()` is a direct member (codegen direct_members.zig): the list that it makes is of the call's own words, in no
//! DOM-algorithm bracket, with no copy of the selector. What most pages ask it finds a few elements in a small part of the page, and the
//! general way into a member that makes an object was two thirds of the call.
const std = @import("std");
const testing = std.testing;
const isolated_worlds = @import("browser").isolated_worlds;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

const page =
    \\globalThis.host = doc.body.appendChild(doc.createElement('section'));
    \\host.innerHTML = '<p class=a><b class=x>1</b></p><p class=a><b class=x>2</b><i>3</i></p><p class=c id=last><b>4</b></p><svg><g/></svg><template><b>5</b></template>';
    \\globalThis.shadow = host.firstChild.attachShadow({ mode: 'open' });
    \\shadow.innerHTML = '<b>s</b><b>t</b>';
    \\globalThis.fragment = doc.createDocumentFragment();
    \\fragment.append(host.cloneNode(true), 'text');
    \\globalThis.other = doc.implementation.createHTMLDocument('');
    \\other.body.innerHTML = host.innerHTML;
    \\'ok'
;

test "a search for every element that matches is answered from its call, outside the DOM-algorithm bracket" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    // The first list of a realm takes the long way.
    try fixture.expectOk("host.querySelectorAll('b') && 'ok'");
    inline for (.{
        "if (host.querySelectorAll('.none') !== null) k++;",
        "if (host.querySelectorAll('#last') !== null) k++;",
        "if (host.querySelectorAll('.x') !== null) k++;",
        "if (host.querySelectorAll('.a > .x, i') !== null) k++;",
        "if (host.querySelectorAll('*') !== null) k++;",
        "if (doc.querySelectorAll('b') !== null) k++;",
        "if (shadow.querySelectorAll('b') !== null) k++;",
        "if (fragment.querySelectorAll('b') !== null) k++;",
    }) |body| {
        errdefer std.debug.print("search: {s}\n", .{body});
        const made = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        try testing.expectEqual(@as(i64, 100), try fixture.counter("direct_member_calls") - made);
        try testing.expectEqual(@as(u64, 0), try fixture.bindingEntries() - entries);
    }
}

test "a search finds what a walk of the tree does, below every kind of node" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  const selectors = ['b', '.x', '#last', '#last b', '.a > .x, i', '*', 'p:nth-child(2) > *', ':scope > p', ':not(b)', '[class]', '[class=a] i', 'g', 'svg g', 'template b', 'none', '.none', ':is(b, i)', 'p:has(i)', 'P', 'B.x', ':host', ':root', 'html', '\\62', 'b,b', ' b ', 'b /* c */', 'x'.repeat(400), 'b' + ', b'.repeat(200)];
        \\  for (const [name, root] of Object.entries({ doc, host, shadow, fragment, other, last: doc.getElementById('last'), empty: doc.createElement('i') })) {
        \\    for (const selector of selectors) {
        \\      const want = [], walker = doc.createTreeWalker(root, 1);
        \\      while (walker.nextNode()) if (selector === ':scope > p' ? walker.currentNode.localName === 'p' && walker.currentNode.parentNode === root : walker.currentNode.matches(selector)) want.push(walker.currentNode);
        \\      const list = root.querySelectorAll(selector);
        \\      if (!(list instanceof NodeList) || Object.getPrototypeOf(list) !== NodeList.prototype) return name + ' ' + selector + ' is ' + list;
        \\      if (list.length !== want.length || want.some((node, i) => list[i] !== node) || list[want.length] !== undefined || list.item(want.length) !== null) return name + ' ' + selector + ': ' + list.length + ' for ' + want.length;
        \\      if (root.querySelectorAll(selector) === list) return 'one list for two calls';
        \\      if (root.querySelector(selector) !== (want[0] ?? null)) return name + ' ' + selector + ', the first';
        \\    }
        \\  }
        \\  return 'ok';
        \\})()
    );
}

test "an argument that is no string, and a selector that is none" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  const thrown = (f) => { try { f(); return 'nothing'; } catch (e) { return e instanceof DOMException ? e.name : e.constructor === TypeError ? 'TypeError' : String(e); } };
        \\  for (const bad of ['', ' ', '::', '[', 'b >', 'b,', ':nth-child()', '#', '.', 'a:unknown', 'ns|b']) if (thrown(() => host.querySelectorAll(bad)) !== 'SyntaxError') return bad + ' throws ' + thrown(() => host.querySelectorAll(bad));
        \\  if (thrown(() => host.querySelectorAll()) !== 'TypeError') return 'no argument';
        \\  if (thrown(() => host.querySelectorAll(Symbol())) !== 'TypeError') return 'a Symbol';
        \\  if (thrown(() => Element.prototype.querySelectorAll.call(doc, 'b')) !== 'TypeError') return 'another receiver';
        \\  if (thrown(() => Document.prototype.querySelectorAll.call({}, 'b')) !== 'TypeError') return 'no receiver';
        \\  let asked = 0;
        \\  if (host.querySelectorAll({ toString() { asked++; return 'b'; } }).length !== 3 || asked !== 1) return 'an object';
        \\  if (host.querySelectorAll(['b', 'i']).length !== 4) return 'an array';
        \\  if (host.querySelectorAll('b', 'i', 1).length !== 3) return 'more arguments';
        \\  if (host.querySelectorAll(null).length !== 0 || host.querySelectorAll(undefined).length !== 0) return 'null';
        \\  host.append(doc.createElement('null'), doc.createElement('undefined'));
        \\  if (host.querySelectorAll(null).length !== 1 || host.querySelectorAll(undefined).length !== 1) return 'null, by its name';
        \\  const words = 'b.x'; if (host.querySelectorAll(words.slice(0, 1) + words.slice(1)).length !== 2 || host.querySelectorAll(new String('b')).length !== 3) return 'a String made now';
        \\  return 'ok';
        \\})()
    );
}

test "a list is of the realm of the node that was searched, and an isolated world has its own" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  const frame = doc.body.appendChild(doc.createElement('iframe')), inside = frame.contentDocument, theirs = frame.contentWindow;
        \\  inside.body.innerHTML = '<b></b><b></b><b></b>';
        \\  for (const search of [Document.prototype.querySelectorAll, theirs.Document.prototype.querySelectorAll]) for (let i = 0; i < 3; i++) {
        \\    const list = search.call(inside, 'b');
        \\    if (list.length !== 3 || !(list instanceof theirs.NodeList)) return 'of the frame';
        \\    if (!(search.call(doc, 'b') instanceof NodeList)) return 'of the page';
        \\  }
        \\  frame.remove();
        \\  return Document.prototype.querySelectorAll.call(inside, 'b').length === 3 ? 'ok' : 'after the frame went';
        \\})()
    );
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__sel667_lists__", false);
    try Fixture.expectOkIn(world,
        \\(() => { const list = document.querySelectorAll('section b'); list.mine = 1; return list instanceof NodeList && list.length === 3 && list[0] === document.querySelector('section b') && list[0].mine === undefined ? 'ok' : 'no'; })()
    );
}

test "small lists that a page keeps stay what they are while it makes and drops others" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\globalThis.kept = [];
        \\globalThis.selectors = ['.none', '#last', '.x', 'b', 'p, b'];
        \\'ok'
    );
    for (0..6) |_| {
        try fixture.expectOk(
            \\(() => {
            \\  for (let i = 0; i < 4000; i++) {
            \\    const list = host.querySelectorAll(selectors[i % 5]);
            \\    if (i % 97 === 0) { list.at = i % 5; kept.push(list); }
            \\  }
            \\  // An element comes and goes, as the page works on.
            \\  host.appendChild(doc.createElement('u')).remove();
            \\  return 'ok';
            \\})()
        );
        try fixture.collect();
        try fixture.expectOk(
            \\(() => { const want = selectors.map((one) => [...host.querySelectorAll(one)]); for (const list of kept) if (list.length !== want[list.at].length || want[list.at].some((node, i) => list[i] !== node)) return 'list of ' + selectors[list.at] + ' has ' + list.length; return 'ok'; })()
        );
    }
}
