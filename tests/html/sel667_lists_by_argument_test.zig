//! `document.getElementsByName(name)`, and a document's and an element's getElementsByTagName and getElementsByClassName,
//! asked again while the list they made lives, are that list, and are answered with no generic call; so are a NodeList's `length`, `item(i)` and `[i]` while nothing in the document has changed
//! since its items were counted (lane sel667 round 7, GitHub #595).
//!
//! The direct path only skips work: the first test counts that it engaged, the others pin the answers where it must not, or
//! where what it reads has just changed.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const isolated_worlds = @import("browser").isolated_worlds;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

/// Two fields named "n", a third element, not of HTML, named so too, and the lists the page holds.
const tree =
    \\document.body.innerHTML = '<input id=first name=n><p id=second name=n></p><input name=other>';
    \\const foreign = document.createElementNS('http://www.w3.org/2000/svg', 'g');
    \\foreign.setAttribute('name', 'n');
    \\document.body.append(foreign);
    \\globalThis.first = document.getElementById('first');
    \\globalThis.second = document.getElementById('second');
    \\globalThis.list = document.getElementsByName('n');
    \\globalThis.long = document.getElementsByName('a name of more than thirty-two bytes in all');
    \\if (list.length !== 2 || long.length !== 0) throw new Error('the lists');
    \\'ok'
;

const direct_calls = [_][]const u8{
    "if (doc.getElementsByName('n') === list) k++;",
    // A new String each time, and a longer one than the table of short texts holds.
    "if (doc.getElementsByName('nn'.slice(0, 1 + i % 1)) === list) k++;",
    "if (doc.getElementsByName('a name of more than thirty-two bytes in all') === long) k++;",
    "if (list.length === 2) k++;",
    "if (list.item(0) === first) k++;",
    "if (list.item(1) === second) k++;",
    "if (list.item(2) === null) k++;",
    "if (list[1] === second) k++;",
    "if (long.length === 0) k++;",
};

test "a list asked for again by its name, and its items, are answered with no generic call" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(tree);
    inline for (direct_calls) |body| {
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        errdefer std.debug.print("call: {s}\n", .{body});
        try testing.expectEqual(@as(i64, 100), try fixture.counter("direct_member_calls") - direct);
        try testing.expectEqual(@as(u64, 0), try fixture.bindingEntries() - entries);
    }
}

/// The kept collections of a document and of an element.
const collections =
    \\document.body.innerHTML = '<section id=s class="one two"><p class=one><P class="two one"></p></section><p>';
    \\globalThis.section = document.getElementById('s');
    \\globalThis.kept = [doc.getElementsByTagName('p'), doc.getElementsByClassName('one'), section.getElementsByTagName('p'),
    \\  section.getElementsByClassName('one'), doc.getElementsByTagName('P'), doc.getElementsByClassName('one two')];
    \\const sizes = kept.map((list) => list.length).join();
    \\if (sizes !== '3,3,2,2,3,2') throw new Error('the collections: ' + sizes);
    \\'ok'
;

const direct_collections = [_][]const u8{
    "if (doc.getElementsByTagName('p') === kept[0]) k++;",
    "if (doc.getElementsByClassName('one') === kept[1]) k++;",
    "if (section.getElementsByTagName('p') === kept[2]) k++;",
    "if (section.getElementsByClassName('one') === kept[3]) k++;",
    // The same elements, by another argument: another list.
    "if (doc.getElementsByTagName('P') === kept[4]) k++;",
    "if (doc.getElementsByClassName('one two') === kept[5]) k++;",
};

test "a collection asked for again by its tag name or its classes is answered with no generic call" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(collections);
    inline for (direct_collections) |body| {
        const direct = try fixture.counter("direct_member_calls");
        const entries = try fixture.bindingEntries();
        try fixture.expectOk(comptime loopOf(body));
        errdefer std.debug.print("call: {s}\n", .{body});
        try testing.expectEqual(@as(i64, 100), try fixture.counter("direct_member_calls") - direct);
        try testing.expectEqual(@as(u64, 0), try fixture.bindingEntries() - entries);
    }
    try fixture.expectOk(
        \\(() => {
        \\  // No class at all is a new, empty collection each time; a new argument, a new one.
        \\  if (doc.getElementsByClassName('') === doc.getElementsByClassName('') || doc.getElementsByClassName(' ').length !== 0) return 'no class';
        \\  if (section.getElementsByTagName('nothing').length !== 0 || section.getElementsByTagName('*').length !== 2) return 'other names';
        \\  // An element in another document starts over there.
        \\  const parsed = new DOMParser().parseFromString('<p>', 'text/html');
        \\  parsed.body.append(section);
        \\  const moved = section.getElementsByTagName('p');
        \\  if (moved.length !== 2 || moved !== section.getElementsByTagName('p') || kept[0].length !== 1) return 'moved';
        \\  try { Element.prototype.getElementsByTagName.call(text, 'p'); return 'a text'; } catch (e) { if (!(e instanceof TypeError)) return 'threw ' + e; }
        \\  try { doc.getElementsByClassName(); return 'no argument'; } catch (e) { return e instanceof TypeError ? 'ok' : 'threw ' + e; }
        \\})()
    );
}

test "a list follows every change of its document between two reads" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(tree);
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [];
        \\  const check = (when, ...want) => {
        \\    const again = document.getElementsByName('n');
        \\    if (again !== list) bad.push(when + ': another list');
        \\    // Each item before the length is asked, and after.
        \\    want.forEach((e, i) => { if (list[i] !== e || list.item(i) !== e) bad.push(when + ': item ' + i); });
        \\    if (list[want.length] !== undefined || list.item(want.length) !== null) bad.push(when + ': one past the end');
        \\    if (list.length !== want.length) bad.push(when + ': length ' + list.length);
        \\    want.forEach((e, i) => { if (list[i] !== e || list.item(i) !== e) bad.push(when + ': counted item ' + i); });
        \\  };
        \\  check('at first', first, second);
        \\  first.setAttribute('name', 'x');
        \\  check('renamed', second);
        \\  const third = document.createElement('a');
        \\  third.setAttribute('name', 'n');
        \\  check('made, in no tree', second);
        \\  document.body.prepend(third);
        \\  check('inserted', third, second);
        \\  first.name = 'n';
        \\  check('renamed back', third, first, second);
        \\  third.remove();
        \\  check('removed', first, second);
        \\  first.removeAttribute('name');
        \\  second.removeAttribute('name');
        \\  check('none');
        \\  return bad.length ? bad.join('; ') : 'ok';
        \\})()
    );
}

test "a name that is no kept list's, a document with none and an argument that is no String are the generic callback's" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(tree);
    try fixture.expectOk(
        \\(() => {
        \\  const other = document.getElementsByName('other');
        \\  if (other === list || other.length !== 1) return 'another name: ' + other.length;
        \\  if (document.getElementsByName('') === list || document.getElementsByName('').length !== 0) return 'the empty name';
        \\  if (document.getElementsByName(7).length !== 0) return 'a number';
        \\  if (document.getElementsByName({ toString() { return 'n'; } }) !== list) return 'an object';
        \\  try { document.getElementsByName(); return 'no argument'; } catch (e) { if (!(e instanceof TypeError)) return 'threw ' + e; }
        \\  try { Document.prototype.getElementsByName.call(first, 'n'); return 'an element'; } catch (e) { if (!(e instanceof TypeError)) return 'threw ' + e; }
        \\  // Another document has its own.
        \\  const parsed = new DOMParser().parseFromString('<input name=n>', 'text/html');
        \\  const its = parsed.getElementsByName('n');
        \\  if (its === list || its.length !== 1 || parsed.getElementsByName('n') !== its) return 'another document';
        \\  // A NodeList is no list by a name: childNodes and a static list are read as before.
        \\  if (document.body.childNodes.length !== 4 || document.querySelectorAll('[name]').length !== 4) return 'other lists';
        \\  return 'ok';
        \\})()
    );
}

test "a list the collector took is made again, and an isolated world's list is its own object" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(tree);
    try fixture.expectOk("(() => { document.getElementsByName('other').mark = 1; return 'ok'; })()");
    try fixture.collect();
    // The page that marked it held it by nothing: either it lives, mark and all, or another was made.
    try fixture.expectOk(
        \\(() => {
        \\  const other = document.getElementsByName('other');
        \\  return other.length === 1 && other[0].name === 'other' && other === document.getElementsByName('other') ? 'ok' : 'wrong';
        \\})()
    );
    try fixture.expectOk("list.length === 2 && document.getElementsByName('n') === list ? 'ok' : 'the held list'");

    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__sel667_lists__", false);
    try Fixture.expectOkIn(world,
        \\(() => {
        \\  const list = document.getElementsByName('n');
        \\  if (list !== document.getElementsByName('n')) return 'another list';
        \\  if (!(list instanceof NodeList)) return "another world's";
        \\  return list.length === 2 && list[0].id === 'first' ? 'ok' : 'length ' + list.length;
        \\})()
    );
    try fixture.expectOk("document.getElementsByName('n') === list ? 'ok' : 'the page got the world\\'s'");
}
