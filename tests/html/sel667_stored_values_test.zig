//! What put() and add() store is what they serialized (GitHub #870). The write made objects of those bytes and serialized them a
//! second time, which every page paid for, and where V8 takes the arrays its own deserializer made for sparse ones, with more of the
//! stack for each: a value of 1,900 arrays in one another failed on macOS and one of 2,500 on Linux, with an error named "ExceptionPending".
//!
//! The key a generator gives a record, and the bytes of a file, go into its value wherever the value is read.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const engine = @import("engine");
const runtime = @import("runtime");
const deep_page = @import("sel667_deep_page.zig");

const helpers =
    \\globalThis.nested = (arrays) => { let value = []; for (let i = 1; i < arrays; i++) value = [value]; return value; };
    \\globalThis.depth = (value) => { let n = 0; for (; Array.isArray(value); value = value[0]) n++; return n; };
    \\globalThis.done = (request) => new Promise((resolve, reject) => {
    \\  request.onsuccess = () => resolve(request.result);
    \\  request.onerror = (event) => { event.preventDefault(); reject(request.error); };
    \\});
    \\globalThis.open = (name, version, make) => { const request = indexedDB.open(name, version); request.onupgradeneeded = () => make(request.result, request.transaction); return done(request); };
    \\globalThis.store = (db, name = 's') => db.transaction(name, 'readwrite').objectStore(name);
    \\globalThis.answer = 'nothing yet';
    \\globalThis.steps = (run) => { run().then(() => { answer = 'ok'; }, (error) => { answer = String(error); }); };
    \\
;

/// `source`, the steps of an async function, on a page of its own: it ends with no error.
fn run(comptime source: []const u8) !void {
    try deep_page.on(struct {
        fn exercise(page: deep_page.Page) anyerror!void {
            try page.run(comptime helpers ++ "steps(async () => {\n" ++ source ++ "\n});");
            try page.settle();
            try page.run("equal(answer, 'ok');");
        }
    }.exercise);
}

test "put(), add() and a cursor's update() serialize their value once" {
    var made: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&made);
    defer counting.restore();
    try run(
        \\const db = await open('once', 1, (db) => {
        \\  db.createObjectStore('s');
        \\  db.createObjectStore('generated', { keyPath: 'id', autoIncrement: true });
        \\  db.createObjectStore('indexed').createIndex('by', 'name');
        \\});
        \\for (let i = 0; i < 5; i++) {
        \\  await done(store(db).put({ name: 'n' + i }, i));
        \\  await done(store(db, 'generated').add({ name: 'n' + i }));
        \\  await done(store(db, 'indexed').put({ name: 'n' + i }, i));
        \\}
        \\await done((await done(store(db).openCursor())).update({ name: 'other' }));
        \\equal(await done(store(db).get(0)), { name: 'other' });
        \\equal(await done(store(db, 'generated').get(5)), { name: 'n4', id: 5 });
        \\equal(await done(store(db, 'indexed').index('by').get('n3')), { name: 'n3' });
    );
    // Sixteen a page, and `on` makes two.
    try testing.expectEqual(32, made.values_serialized);
}

test "a value of 2,600 arrays in one another is stored and read, whichever way it comes to the store" {
    try run(
        \\const db = await open('deep', 1, (db) => {
        \\  db.createObjectStore('s');
        \\  db.createObjectStore('generated', { keyPath: 'id', autoIncrement: true });
        \\  db.createObjectStore('indexed').createIndex('by', 'name');
        \\});
        \\await done(store(db).put(nested(2600), 1));
        \\equal(depth(await done(store(db).get(1))), 2600);
        \\await done(store(db, 'generated').put({ value: nested(2600) }));
        \\const [record] = await done(store(db, 'generated').getAll());
        \\equal([record.id, depth(record.value)], [1, 2600]);
        \\await done(store(db, 'indexed').put({ name: 'n', value: nested(2600) }, 1));
        \\equal(depth((await done(store(db, 'indexed').index('by').get('n'))).value), 2600);
        \\await done((await done(store(db).openCursor())).update([nested(2599)]));
        \\equal(depth((await done(store(db).openCursor())).value), 2600);
        \\// Deeper than script's stack holds: put() says so when it is called.
        \\let said = '';
        \\try { store(db).put(nested(200000), 2); } catch (error) { said = error.name; }
        \\equal(said, 'RangeError');
    );
}

test "the key a generator gave is in the value, however the value is read" {
    try run(
        \\const values = [{ x: 1 }, { x: 2, a: { c: 1 } }, { a: { b: { d: 1 } }, x: 3 }, Object.assign([7, 8], { x: 4 })];
        \\const wanted = {
        \\  id: [{ x: 1, id: 1 }, { x: 2, a: { c: 1 }, id: 2 }, { a: { b: { d: 1 } }, x: 3, id: 3 }],
        \\  'a.b.id': [{ x: 1, a: { b: { id: 1 } } }, { x: 2, a: { c: 1, b: { id: 2 } } }, { a: { b: { d: 1, id: 3 } }, x: 3 }],
        \\};
        \\for (const keyPath of ['id', 'a.b.id']) {
        \\  const make = (db, transaction) => {
        \\    if (db.version === 1) db.createObjectStore('s', { keyPath, autoIncrement: true }).createIndex('early', keyPath);
        \\    else transaction.objectStore('s').createIndex('late', keyPath);
        \\  };
        \\  let db = await open(keyPath, 1, make);
        \\  for (const value of values.slice(0, 3)) {
        \\    const text = JSON.stringify(value);
        \\    await done(store(db).add(value));
        \\    equal(JSON.stringify(value), text);
        \\  }
        \\  db.close();
        \\  // An index made later reads the records again.
        \\  db = await open(keyPath, 2, make);
        \\  for (const [i, value] of wanted[keyPath].entries()) {
        \\    equal(await done(store(db).get(i + 1)), value);
        \\    equal(await done(store(db).index('early').get(i + 1)), value);
        \\    equal(await done(store(db).index('late').get(i + 1)), value);
        \\  }
        \\  equal(await done(store(db).getAll()), wanted[keyPath]);
        \\  equal(await done(store(db).index('late').getAll()), wanted[keyPath]);
        \\  if (IDBObjectStore.prototype.getAllRecords) equal((await done(store(db).getAllRecords())).map((record) => record.value), wanted[keyPath]);
        \\  const request = store(db).openCursor(), seen = [];
        \\  for (let cursor; cursor = await done(request); cursor.continue()) { equal(cursor.value === cursor.value, true); seen.push(cursor.value); }
        \\  equal(seen, wanted[keyPath]);
        \\  // Writing one back gives the same record; its own key is in it.
        \\  await done((await done(store(db).openCursor())).update(seen[0]));
        \\  equal(await done(store(db).get(1)), wanted[keyPath][0]);
        \\}
        \\// An array has the key too, and a key the value came with stays what it was.
        \\const db = await open('others', 1, (db) => db.createObjectStore('s', { keyPath: 'id', autoIncrement: true }));
        \\await done(store(db).put(values[3]));
        \\const array = await done(store(db).get(1));
        \\equal([Array.isArray(array), array.length, array.x, array.id], [true, 2, 4, 1]);
        \\await done(store(db).put({ id: 40, x: 5 }));
        \\await done(store(db).put({ x: 6 }));
        \\equal(await done(store(db).getAll(IDBKeyRange.lowerBound(2))), [{ id: 40, x: 5 }, { x: 6, id: 41 }]);
        \\await done(store(db).put({ id: 'text' }));
        \\equal(await done(store(db).get('text')), { id: 'text' });
    );
}

test "a Blob in a value is stored with it, beside a generated key" {
    try run(
        \\const db = await open('blobs', 1, (db) => db.createObjectStore('s', { keyPath: 'id', autoIncrement: true }).createIndex('by', 'name'));
        \\await done(store(db).put({ name: 'a', blob: new Blob(['some ', 'text'], { type: 'text/x' }) }));
        \\const { id, blob } = await done(store(db).index('by').get('a'));
        \\equal([id, blob.type, await blob.text()], [1, 'text/x', 'some text']);
    );
}

/// A file on the disk, as a file input chose it: its bytes, and what a read of it fails with.
const Chosen = struct {
    bytes: []const u8,
    failure: ?dom.blob_bytes.FileReadError = null,

    const ops: dom.blob_bytes.FileSourceOps = .{ .read = read, .release = release };

    fn read(context: *anyopaque, offset: u64, length: u32, allocator: std.mem.Allocator) dom.blob_bytes.FileReadError![]u8 {
        const self: *Chosen = @ptrCast(@alignCast(context));
        if (self.failure) |failure| return failure;
        const rest = self.bytes[@intCast(@min(offset, self.bytes.len))..];
        return allocator.dupe(u8, rest[0..@min(length, rest.len)]);
    }

    fn release(_: *anyopaque) void {}

    /// `globalThis.<name>`: a File of this file's.
    fn give(self: *Chosen, page: deep_page.Page, name: []const u8) !void {
        const realm = page.browser.getRealm() orelse return error.NoRealm;
        const backing = try dom.blob_bytes.FileBacking.init(realm.allocator, self, &ops, self.bytes.len, 0);
        defer backing.release();
        const data = try dom.blob_bytes.BlobData.initFile(realm.allocator, backing, "text/plain");
        errdefer data.deinit();
        const file = try dom.blob_bytes.createFileFromData(realm, data, "leaf.txt", 1_700_000_000_000, "dir/leaf.txt");
        const global = try page.browser.evaluateScript("globalThis");
        defer global.release();
        try engine.setProperty(realm, global.borrow(), name, .{ .instance = file });
    }
};

test "a file in a value is stored with its bytes, and the value is serialized once" {
    var made: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&made);
    defer counting.restore();
    try deep_page.on(struct {
        fn exercise(page: deep_page.Page) anyerror!void {
            var first: Chosen = .{ .bytes = "the first file's" };
            var second: Chosen = .{ .bytes = "" };
            try first.give(page, "first");
            try second.give(page, "second");
            try page.run(helpers ++
                \\steps(async () => {
                \\  globalThis.db = await open('files', 1, (db) => {
                \\    db.createObjectStore('s', { keyPath: 'id', autoIncrement: true }).createIndex('by', 'file.size');
                \\    db.createObjectStore('plain');
                \\  });
                \\  await done(store(db).put({ file: first, list: [first, second, new Blob(['in memory'])] }));
                \\  await done(store(db, 'plain').put(second, 1));
                \\  await done(store(db, 'plain').put(nested(2600).concat(first), 2));
                \\});
            );
            try page.settle();
            // Nothing of the disk is left to read.
            first.failure = error.NotFoundError;
            second.failure = error.NotFoundError;
            try page.run(
                \\equal(answer, 'ok');
                \\globalThis.read = async (file) => [file instanceof File, file.name, file.type, file.lastModified, file.webkitRelativePath, await file.text()];
                \\steps(async () => {
                \\  const { id, file, list } = await done(store(db).index('by').get(16));
                \\  const wanted = [true, 'leaf.txt', 'text/plain', 1700000000000, 'dir/leaf.txt', "the first file's"];
                \\  equal([id, list.length, list[0] === file, await list[2].text()], [1, 3, true, 'in memory']);
                \\  equal(await read(file), wanted);
                \\  equal((await read(list[1])).at(-1), '');
                \\  equal((await read(await done(store(db, 'plain').get(1)))).at(-1), '');
                \\  const deep = await done(store(db, 'plain').get(2));
                \\  equal([depth(deep), await deep.at(-1).text()], [2600, "the first file's"]);
                \\});
            );
            try page.settle();
            try page.run("equal(answer, 'ok');");
        }
    }.exercise);
    // Three a page, and `on` makes two.
    try testing.expectEqual(6, made.values_serialized);
}

test "a request that fails for a reason of Crane's own says UnknownError" {
    try deep_page.on(struct {
        fn exercise(page: deep_page.Page) anyerror!void {
            for ([_]dom.blob_bytes.FileReadError{ error.NotFoundError, error.NotReadableError, error.OutOfMemory }) |failure| {
                var chosen: Chosen = .{ .bytes = "a file's" };
                try chosen.give(page, "chosen");
                chosen.failure = failure;
                try page.run(helpers ++
                    \\steps(async () => {
                    \\  globalThis.said = [];
                    \\  const db = await open('failing', 1, (db) => db.createObjectStore('s'));
                    \\  const write = db.transaction('s', 'readwrite'), request = write.objectStore('s').put({ chosen }, 1);
                    \\  await new Promise((resolve) => { request.onerror = () => said.push(request.error.name); write.onabort = () => { said.push(write.error.name); resolve(); }; });
                    \\  db.close();
                    \\});
                );
                try page.settle();
                try page.run("equal([answer, ...said], ['ok', 'UnknownError', 'UnknownError']);");
            }
        }
    }.exercise);
}
