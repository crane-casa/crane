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
        \\    if (iterator.iterateNext() !== p) return i + ': the iterator';
        \\  }
        \\  const found = ask('//li', 5);
        \\  if (found.iterateNext() !== u.firstChild || found.invalidIteratorState) return 'before the change';
        \\  u.append('x');
        \\  let name = ''; try { found.iterateNext(); } catch (e) { name = e.name; }
        \\  return found.invalidIteratorState && name === 'InvalidStateError' && ask('//li', 7).snapshotLength === 3 ? 'ok' : 'after the change: ' + name;
        \\})()
    );
}
