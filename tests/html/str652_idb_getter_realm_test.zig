//! A value IndexedDB hands to script is made by the getter that reads it first, in
//! that getter's realm, and is the same value from then on (GitHub #279): a
//! request's result, a cursor's value, a record's key and value.
//!
//! Chrome 160 (IDBRequest::result, IDBCursor::value, IDBRecord::value, each with the
//! getter's ScriptState) and Safari (JSIDBRequest::result, JSIDBRecord::value, with
//! the getter's global object) do so for each of them, Firefox for a cursor's value.
//! w3c/IndexedDB#391 proposes it for the specification.

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const Browser = @import("browser").Browser;

const page_url = "https://str652.test/page.html";

const script =
    \\globalThis.answer = 'pending';
    \\(async () => {
    \\  const foreign = document.body.appendChild(document.createElement('iframe')).contentWindow;
    \\  const read = (object, name, attribute) => Object.getOwnPropertyDescriptor(foreign[name].prototype, attribute).get.call(object);
    \\  const whose = value => value instanceof foreign.Object ? 'the getter' : value instanceof Object ? 'the request' : 'nobody';
    \\  // The next success of `request`, with nothing of it read.
    \\  const done = request => new Promise((resolve, reject) => { request.onsuccess = () => resolve(request); request.onerror = () => reject(request.error); });
    \\  const opening = indexedDB.open('records');
    \\  opening.onupgradeneeded = () => {
    \\    const store = opening.result.createObjectStore('records');
    \\    store.put({ number: 1 }, [1]);
    \\    store.put({ number: 2 }, [2]);
    \\  };
    \\  const db = (await done(opening)).result;
    \\  const store = mode => db.transaction('records', mode).objectStore('records');
    \\  const said = [];
    \\  const requests = {
    \\    get: () => store().get([1]),
    \\    getKey: () => store().getKey([1]),
    \\    getAll: () => store().getAll(),
    \\    getAllKeys: () => store().getAllKeys(),
    \\    getAllRecords: () => store().getAllRecords(),
    \\    put: () => store('readwrite').put({ number: 3 }, [3]),
    \\  };
    \\  for (const [name, make] of Object.entries(requests)) {
    \\    const request = await done(make());
    \\    const first = read(request, 'IDBRequest', 'result');
    \\    said.push(`${name}: ${whose(first)}, ${request.result === first ? 'kept' : 'made again'}`);
    \\    if (name.startsWith('getAll')) said.push(`${name}, one of them: ${whose(first[0])}`);
    \\  }
    \\  const [record, other] = (await done(store().getAllRecords())).result;
    \\  for (const attribute of ['key', 'primaryKey', 'value']) {
    \\    const first = read(record, 'IDBRecord', attribute);
    \\    said.push(`record.${attribute}: ${whose(first)}, ${record[attribute] === first ? 'kept' : 'made again'}; read here first: ${whose(other[attribute])}`);
    \\  }
    \\  const request = await done(store().openCursor());
    \\  const cursor = request.result;
    \\  const value = read(cursor, 'IDBCursorWithValue', 'value');
    \\  said.push(`cursor.value: ${whose(value)}, ${cursor.value === value ? 'kept' : 'made again'}`);
    \\  const next = done(request);
    \\  cursor.continue();
    \\  await next;
    \\  said.push(`cursor.value ${cursor.value.number}, read here first: ${whose(cursor.value)}`);
    \\  return said.join('\n');
    \\})().then(said => { answer = said; }, error => { answer = 'error: ' + error; });
    \\'started'
;

test "a value of IndexedDB's is made in the realm of the getter that reads it first" {
    const allocator = testing.allocator;
    const browser = try Browser.init(allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body>", .{ .base_url = page_url });
    const started = try page.evaluateScriptToString(script, allocator);
    defer allocator.free(started);
    const waiting: give_up.Deadline = .default();
    const answer = while (waiting.on("answer")) {
        const answer = try page.evaluateScriptToString("answer", allocator);
        if (!std.mem.eql(u8, answer, "pending")) break answer;
        allocator.free(answer);
        _ = try browser.runEventLoopBlocking(5);
    } else return error.NoAnswer;
    defer allocator.free(answer);
    try testing.expectEqualStrings(
        \\get: the getter, kept
        \\getKey: the getter, kept
        \\getAll: the getter, kept
        \\getAll, one of them: the getter
        \\getAllKeys: the getter, kept
        \\getAllKeys, one of them: the getter
        \\getAllRecords: the getter, kept
        \\getAllRecords, one of them: the getter
        \\put: the getter, kept
        \\record.key: the getter, kept; read here first: the request
        \\record.primaryKey: the getter, kept; read here first: the request
        \\record.value: the getter, kept; read here first: the request
        \\cursor.value: the getter, kept
        \\cursor.value 2, read here first: the request
    , answer);
}
