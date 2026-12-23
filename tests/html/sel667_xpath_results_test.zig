//! What a page reads of an XPathResult is a direct member's to answer: a script that finds elements by XPath reads one node of each result,
//! or walks a list of them (GitHub #883). A read that throws is the generic callback's, with the same exception.
const std = @import("std");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

const page =
    \\document.body.innerHTML = '<ul id="u"><li>1</li><li class="b">2</li><li>3</li></ul>';
    \\globalThis.u = document.getElementById('u');
    \\globalThis.ask = (expression, type, at = document) => document.evaluate(expression, at, null, type, null);
    \\globalThis.reads = {
    \\  resultType: () => all[1].resultType, numberValue: () => all[1].numberValue, stringValue: () => all[2].stringValue, booleanValue: () => all[3].booleanValue,
    \\  invalidIteratorState: () => all[5].invalidIteratorState, snapshotLength: () => all[7].snapshotLength, snapshotItem: () => all[7].snapshotItem(1), beyond: () => all[7].snapshotItem(3),
    \\  singleNodeValue: () => all[9].singleNodeValue, none: () => none.singleNodeValue,
    \\};
    \\globalThis.all = [ask('//li', 0), ask('count(//li)', 1), ask('string(//li[2])', 2), ask('boolean(//li)', 3), ...[4, 5, 6, 7, 8, 9].map((type) => ask('//li', type))];
    \\globalThis.none = ask('//table', 9);
    \\'ok'
;

test "what a page reads of an XPath result is answered by a direct member" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk("for (const name in reads) for (let i = 0; i < 3; i++) reads[name](); 'ok'");
    for ([_][]const u8{ "resultType", "numberValue", "stringValue", "booleanValue", "invalidIteratorState", "snapshotLength", "snapshotItem", "beyond", "singleNodeValue", "none" }) |name| {
        errdefer std.debug.print("{s}\n", .{name});
        var buffer: [128]u8 = undefined;
        const before = try fixture.counter("direct_member_calls");
        try fixture.expectOk(try std.fmt.bufPrint(&buffer, "for (let i = 0; i < 50; i++) reads.{s}(); 'ok'", .{name}));
        try std.testing.expect(try fixture.counter("direct_member_calls") - before >= 50);
    }
    const before = try fixture.counter("direct_member_calls");
    try fixture.expectOk("(() => { let k = 0; for (let i = 0; i < 20; i++) { const found = ask('li', 5, u); while (found.iterateNext()) k++; } return k === 60 ? 'ok' : k; })()");
    try std.testing.expect(try fixture.counter("direct_member_calls") - before >= 80);
}

test "each type of result has its own members, and the others throw a TypeError" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  const third = u.lastChild, first = u.firstChild, thrown = (f) => { try { return f(); } catch (e) { return e.name; } };
        \\  const told = all.map((r) => ['resultType', 'numberValue', 'stringValue', 'booleanValue', 'singleNodeValue', 'invalidIteratorState', 'snapshotLength'].map((name) => { const value = thrown(() => r[name]); return value === first ? 'first' : value; }).concat(
        \\    thrown(() => r.snapshotItem(2)) === third ? 'third' : thrown(() => r.snapshotItem(2)), thrown(() => r.iterateNext()) === first ? 'first' : 'none').join(' '));
        \\  const T = 'TypeError';
        \\  const wanted = [
        \\    [4, T, T, T, T, false, T, T, 'first'], [1, 3, T, T, T, false, T, T, 'none'], [2, T, '2', T, T, false, T, T, 'none'], [3, T, T, true, T, false, T, T, 'none'], [4, T, T, T, T, false, T, T, 'first'], [5, T, T, T, T, false, T, T, 'first'],
        \\    [6, T, T, T, T, false, 3, 'third', 'none'], [7, T, T, T, T, false, 3, 'third', 'none'], [8, T, T, T, 'first', false, T, T, 'none'], [9, T, T, T, 'first', false, T, T, 'none'],
        \\  ].map((row) => row.join(' '));
        \\  for (let i = 0; i < told.length; i++) if (told[i] !== wanted[i]) return i + ': ' + told[i] + ', not ' + wanted[i];
        \\  return none.singleNodeValue === null && ask('//table', 7).snapshotLength === 0 && ask('//table', 5).iterateNext() === null ? 'ok' : 'none';
        \\})()
    );
}

test "a result keeps its nodes, an Attr and a tree that is in no document too, and an iterator is told of a change" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  globalThis.kept = [];
        \\  for (let i = 0; i < 20; i++) {
        \\    const loose = document.createElement('div'); loose.innerHTML = '<p title="t' + i + '">p' + i + '</p><p>q</p>';
        \\    kept.push([ask('p', 9, loose), ask('p', 7, loose), ask('p/@title', 9, loose), ask('p', 5, loose), ask('p[1]', 9, loose)]);
        \\  }
        \\  return 'ok';
        \\})()
    );
    try fixture.collect();
    try fixture.expectOk(
        \\(() => {
        \\  for (let i = 0; i < kept.length; i++) {
        \\    const [one, list, attribute, iterator, first] = kept[i], p = one.singleNodeValue;
        \\    if (p.textContent !== 'p' + i || p.parentNode.childNodes.length !== 2 || list.snapshotItem(0) !== p || first.singleNodeValue !== p) return i + ': the tree';
        \\    if (attribute.singleNodeValue.value !== 't' + i || attribute.singleNodeValue.ownerElement !== p) return i + ': the attribute';
        \\    // One is told of every change after it, of another tree of its document too (Chrome 160): the last alone has had none.
        \\    const last = i === kept.length - 1;
        \\    if (iterator.invalidIteratorState === last) return i + ': the iterator';
        \\    try { if (iterator.iterateNext() !== p || !last) return i + ': its next'; } catch (e) { if (last || e.name !== 'InvalidStateError') return i + ': ' + e; }
        \\  }
        \\  const found = ask('//li', 5);
        \\  if (found.iterateNext() !== u.firstChild || found.invalidIteratorState) return 'before the change';
        \\  u.append('x');
        \\  let name = ''; try { found.iterateNext(); } catch (e) { name = e.name; }
        \\  return found.invalidIteratorState && name === 'InvalidStateError' && ask('//li', 7).snapshotLength === 3 ? 'ok' : 'after the change: ' + name;
        \\})()
    );
}

test "an expression that asks no resolver is evaluated by a direct member" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    // The interface's first wrapper in a realm is made the long way, by either path.
    try fixture.expectOk("for (let i = 0; i < 3; i++) document.evaluate('//li', document, null, 9, null); 'ok'");
    if (bind621_page.counts) {
        const before = try fixture.counter("direct_member_calls");
        try fixture.expectOk(
            \\(() => {
            \\  for (let i = 0; i < 50; i++) { document.evaluate('li[2]', u, null, 9, null); document.evaluate('li', u); document.evaluate('count(li)', u, undefined, 1, undefined); document.evaluate('string(li)', u, null, 2); }
            \\  return 'ok';
            \\})()
        );
        try std.testing.expect(try fixture.counter("direct_member_calls") - before >= 200);
    }
    // An XPathEvaluator's evaluate() has the generic callback alone: the same answers, and the same exceptions.
    try fixture.expectOk(
        \\(() => {
        \\  const evaluator = new XPathEvaluator(), other = document.implementation.createHTMLDocument('x'), loose = document.createElement('div'), type = document.implementation.createDocumentType('a', '', '');
        \\  loose.append('t', document.createElement('li'));
        \\  const told = (f) => { try { const r = f(); return r.resultType + ':' + (r.resultType === 1 ? r.numberValue : r.resultType === 2 ? r.stringValue : r.resultType === 3 ? r.booleanValue : r.resultType > 7 ? r.singleNodeValue && r.singleNodeValue.outerHTML : r.resultType > 5 ? r.snapshotLength : r.iterateNext()?.outerHTML); } catch (e) { return (e instanceof DOMException) + ' ' + e.name; } };
        \\  const lists = [
        \\    ['li[2]', u, null, 9, null], ['li[2]', u, null, 9], ['li', u, null], ['li', u], ['count(li)', u], ['string(li)', u, undefined, undefined, undefined], ['li', loose, null, 7], ['.', other, null, 9], ['/', u.firstChild.firstChild, null, 9], ['@class', u.children[1], null, 9],
        \\    ['li[2]', u, null, '9'], ['li[2]', u, null, 9.9], ['li[2]', u, null, 65536 + 9], ['li[2]', u, null, -65527], ['li[2]', u, null, NaN], ['li[2]', u, null, true], ['li[2]', u, null, { valueOf: () => 9 }], [{ toString: () => 'li[2]' }, u, null, 9], [1, u], [null, u, null, 9],
        \\    ['li[2]', u, () => 'x', 9], ['li[2]', u, { lookupNamespaceURI: () => 'x' }, 9], ['x:li', u, () => 'http://www.w3.org/1999/xhtml', 9], ['li', u, null, 7, none], ['li', u, null, 9, null, 'more'],
        \\    [], ['li'], ['li', null], ['li', undefined], ['li', {}], ['li', window], ['li[', u], ['', u], ['x:li', u], ['li', type], ['li', document.createDocumentFragment()], ['li', u, null, 10], ['count(li)', u, null, 9], ['li', u, 7], ['li', u, null, 9, {}], ['li', u, null, Symbol()],
        \\  ];
        \\  for (let i = 0; i < 2; i++) for (const args of lists) {
        \\    const said = told(() => document.evaluate(...args)), wanted = told(() => evaluator.evaluate(...args));
        \\    if (said !== wanted) return lists.indexOf(args) + ': ' + said + ', not ' + wanted;
        \\  }
        \\  // A result is a new object each time, of the document that was asked.
        \\  const a = document.evaluate('li', u), b = document.evaluate('li', u, null, 0, a);
        \\  return a !== b && Object.getPrototypeOf(a) === XPathResult.prototype && other.evaluate('.', u, null, 9).singleNodeValue === u ? 'ok' : 'the object';
        \\})()
    );
}
