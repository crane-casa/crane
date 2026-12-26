//! What a page's Browser and its Profile use together of a database goes back to the one that it is from (GitHub #1832). The databases are the Profile's,
//! and so is all that a transaction keeps of them; the page's requests, cursors and keys are the Browser's. They are two heaps (runtime/heap), and each ends
//! the process when it is given a block that is not its own.
//!
//! Guarded: a page that reads, walks, writes and deletes by every kind of request there is, over a store and over indexes, in every direction, in a Browser that
//! is of a Profile; and what each of them answers.
const std = @import("std");
const browser_mod = @import("browser");
const give_up = @import("give_up");

const testing = std.testing;

/// Six records, 0 to 5, of the names Al, Bo, Bo, Gus, Gus and Gus. Each line of a source: the keys that a walk visits with openCursor and with openKeyCursor,
/// in the directions next, nextunique, prev and prevunique; every second one; those of a range, backwards; how many getAll gives, the keys of getAllKeys,
/// count, how many getAll gives of at most two; and the first four keys of getAllKeys in three directions.
const answers =
    \\s: 012345 012345 012345 012345 543210 543210 543210 543210 024 210 6 012345 6 2 0123 5432 5432
    \\name: 012345 012345 013 013 543210 543210 310 310 024 54321 6 012345 6 2 0123 5432 310
    \\many: 012345012345 012345012345 012345013 012345013 543210543210 543210543210 310543210 310543210 024024 54321 12 012345012345 12 2 0123 5432 3105
    \\one: 012345 012345 012345 012345 543210 543210 543210 543210 024 210 6 012345 6 2 0123 5432 5432
    \\to a key: 0345, to a primary key: 0145
    \\changed: 310
    \\left: 02145, deleted, 3, cleared, 0
    \\aborted: 0
;

const page =
    \\<!doctype html><body><script>
    \\const said = [], done = (request) => new Promise((yes, no) => { request.onsuccess = () => yes(request.result); request.onerror = () => no(request.error); });
    \\const walk = (request, step = (cursor) => cursor.continue()) => new Promise((yes) => { const keys = []; request.onerror = () => yes(request.error.name); request.onsuccess = () => { const c = request.result; if (!c) return yes(keys.join('')); keys.push(c.primaryKey); step(c); }; });
    \\(async () => {
    \\  const opening = indexedDB.open('d', 1);
    \\  opening.onupgradeneeded = () => {
    \\    const s = opening.result.createObjectStore('s'); s.createIndex('name', 'name'); s.createIndex('many', 'many', { multiEntry: true }); s.createIndex('one', 'one', { unique: true });
    \\    ['Al', 'Bo', 'Bo', 'Gus', 'Gus', 'Gus'].forEach((name, i) => s.add({ name, many: [name, i], one: i }, i));
    \\  };
    \\  const d = await done(opening), store = (mode) => d.transaction('s', mode).objectStore('s'), B = IDBKeyRange.lowerBound('B');
    \\  for (const source of ['s', 'name', 'many', 'one']) {
    \\    const from = (mode) => source === 's' ? store(mode) : store(mode).index(source), line = [];
    \\    for (const way of ['next', 'nextunique', 'prev', 'prevunique']) line.push(await walk(from().openCursor(null, way)), await walk(from().openKeyCursor(null, way)));
    \\    line.push(await walk(from().openCursor(), (c) => c.advance(2)), await walk(from().openCursor(source === 's' || source === 'one' ? IDBKeyRange.upperBound(3, true) : B, 'prev')));
    \\    line.push((await done(from().getAll())).length, (await done(from().getAllKeys())).join(''), await done(from().count()), (await done(from().getAll(null, 2))).length);
    \\    for (const way of ['next', 'prev', 'prevunique']) line.push(await done(from().getAllKeys({ direction: way, count: 4 })).then((l) => l.join(''), (e) => e.name));
    \\    said.push(source + ': ' + line.join(' '));
    \\  }
    \\  const by = store().index('name');
    \\  said.push('to a key: ' + await walk(by.openCursor(), (c) => c.key === 'Al' ? c.continue('Gus') : c.continue()) + ', to a primary key: ' + await walk(by.openCursor(), (c) => c.primaryKey === 1 ? c.continuePrimaryKey('Gus', 4) : c.continue()));
    \\  said.push('changed: ' + await walk(store('readwrite').index('name').openCursor(null, 'prevunique'), (c) => { if (c.key === 'Bo') c.update({ name: 'Cy', many: [], one: 9 }); if (c.key === 'Gus') c.delete(); c.continue(); }));
    \\  said.push('left: ' + (await done(store().index('name').getAllKeys())).join('') + ', ' + (await done(store('readwrite').delete(IDBKeyRange.bound(4, 5))) ?? 'deleted') + ', ' + await done(store().count()) + ', ' + (await done(store('readwrite').clear()) ?? 'cleared') + ', ' + await done(store().count()));
    \\  const t = d.transaction('s', 'readwrite'); t.objectStore('s').add({ name: 'x' }, 7); await done(t.objectStore('s').index('name').openCursor(null, 'prevunique')); t.abort();
    \\  said.push('aborted: ' + await done(store().count())); d.close(); await done(indexedDB.deleteDatabase('d'));
    \\  globalThis.told = said.join('\n');
    \\})().catch((e) => { globalThis.told = said.join('\n') + '\nthrew ' + e; });
    \\</script></body>
;

test "bst598 database owners: what a page uses of a database goes back to the heap that it is from" {
    const profile = try browser_mod.Profile.create(testing.allocator, .{});
    defer profile.release();
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "", .profile = profile });
    defer browser.deinit();
    // The two are two.
    try testing.expect(profile.scope.heap != null and browser.scope.heap != null and profile.scope.heap != browser.scope.heap);
    try browser.navigateWithOptions("http://database.test/page.html", .window, .{ .skip_load = true });
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML(page, .{ .base_url = "http://database.test/page.html" });
    const waiting = give_up.Deadline.default();
    while (true) {
        const told = try context.evaluateScriptToString("globalThis.told || ''", testing.allocator);
        defer testing.allocator.free(told);
        if (told.len != 0 or waiting.expired()) return testing.expectEqualStrings(answers, told);
        _ = try browser.runEventLoopBlocking(20);
    }
}
