//! An IndexedDB key that is an array in an array in an array (GitHub #835). The conversion of a value to a key called itself
//! for each array, so indexedDB.cmp() ended the process at about 30,000 of them. A key nests at most 2,000 arrays now, as in
//! Blink and WebKit; a deeper value is no key.

const deep_page = @import("sel667_deep_page.zig");

const helpers =
    \\globalThis.nested = (arrays, inner = []) => { let key = inner; for (let i = 1; i < arrays; i++) key = [key]; return key; };
    \\globalThis.answer = (steps) => { try { return steps(); } catch (error) { return error.name; } };
;

fn keys(comptime source: []const u8) !void {
    try deep_page.run(helpers ++ source);
}

test "indexedDB.cmp(), IDBKeyRange and a cursor's key refuse 262,144 arrays in one another" {
    try keys(
        \\const deepest = nested(LEVELS);
        \\equal(answer(() => indexedDB.cmp(deepest, deepest)), 'DataError');
        \\equal(answer(() => indexedDB.cmp(1, deepest)), 'DataError');
        \\equal(answer(() => IDBKeyRange.only(deepest)), 'DataError');
        \\equal(answer(() => IDBKeyRange.bound([], deepest)), 'DataError');
        \\equal(answer(() => IDBKeyRange.only(1).includes(deepest)), 'DataError');
    );
}

test "a key nests 2,000 arrays and no more" {
    try keys(
        \\equal(answer(() => indexedDB.cmp(nested(2000), nested(2000))), 0);
        \\equal(answer(() => indexedDB.cmp(nested(2000), nested(1999))), 1);
        \\equal(answer(() => indexedDB.cmp(nested(2000, ['a']), nested(2000, ['b']))), -1);
        \\equal(answer(() => indexedDB.cmp(nested(2001), 1)), 'DataError');
        \\let depth = 1;
        \\for (let key = IDBKeyRange.only(nested(2000)).lower; key.length; key = key[0]) depth++;
        \\equal(depth, 2000);
    );
}

test "an array may stand twice in a key, but not in itself" {
    try keys(
        \\const twice = [1, 'a'];
        \\equal(answer(() => indexedDB.cmp([twice, twice], [[1, 'a'], [1, 'a']])), 0);
        \\equal(answer(() => indexedDB.cmp([twice, [twice, [twice]]], [twice, [twice, [[1, 'b']]]])), -1);
        \\const itself = [];
        \\itself.push(itself);
        \\const around = [1];
        \\around.push([2, [around]]);
        \\const beside = [[1], []];
        \\beside[1].push(beside);
        \\for (const key of [itself, around, beside, [itself]]) equal(answer(() => indexedDB.cmp(key, 1)), 'DataError');
    );
}

test "a key's entries are converted in order, and what one of them throws comes out" {
    try keys(
        \\const read = [];
        \\const entry = (name, value) => ({ enumerable: true, get() { read.push(name); return value; } });
        \\const inner = Object.defineProperties([], { 0: entry('inner 0', 1), 1: entry('inner 1', 2) });
        \\const outer = Object.defineProperties([], { 0: entry('0', inner), 1: entry('1', 'x'), 2: entry('2', {}), 3: entry('3', 4) });
        \\equal(answer(() => indexedDB.cmp(outer, 1)), 'DataError');
        \\equal(read, ['0', 'inner 0', 'inner 1', '1', '2']);
        \\const throwing = [[], [Object.defineProperty([], 0, { get() { throw new RangeError('entry'); } })]];
        \\equal(answer(() => indexedDB.cmp(throwing, 1)), 'RangeError');
        \\equal(answer(() => indexedDB.cmp([[1], , 2], 1)), 'DataError');
        \\equal(answer(() => indexedDB.cmp([[1], NaN], 1)), 'DataError');
        \\const grows = [Object.defineProperty([], 0, { get() { grows.push(9); return 1; } })];
        \\equal(answer(() => indexedDB.cmp(grows, [[1]])), 0);
    );
}

test "a multiEntry index takes each entry that is a key: an array in itself is left out, one that stands twice counts once" {
    // An entry of more arrays than a key can have is left out too. A record with one waits for GitHub #870: put() makes the clone back
    // into objects and serializes them a second time, where V8 takes 512 bytes of stack for each array, and on arm64 macOS the script's
    // stack ends at 1,917 of them. The number itself is asked of cmp() above.
    try deep_page.on(struct {
        fn steps(page: deep_page.Page) anyerror!void {
            try page.run(helpers ++
                \\globalThis.found = null;
                \\const open = indexedDB.open('nested keys');
                \\open.onupgradeneeded = () => {
                \\  const store = open.result.createObjectStore('store');
                \\  store.createIndex('each', 'keys', { multiEntry: true });
                \\  const twice = [2];
                \\  const itself = [1];
                \\  itself.push(itself);
                \\  store.put({ keys: [twice, 1, nested(999, ['deep']), twice, itself] }, 'record');
                \\};
                \\open.onsuccess = () => {
                \\  const all = open.result.transaction('store').objectStore('store').index('each').openKeyCursor();
                \\  const seen = [];
                \\  all.onsuccess = () => {
                \\    const cursor = all.result;
                \\    if (!cursor) { found = seen; open.result.close(); return; }
                \\    let depth = 0;
                \\    let key = cursor.key;
                \\    for (; Array.isArray(key) && key.length; key = key[0]) depth++;
                \\    seen.push([depth, key]);
                \\    cursor.continue();
                \\  };
                \\};
            );
            try page.settle();
            try page.run("equal(found, [[0, 1], [1, 2], [999, 'deep']]);");
        }
    }.steps);
}

test "in a worker, a key of 262,144 arrays in one another is refused too" {
    try deep_page.on(struct {
        fn steps(page: deep_page.Page) anyerror!void {
            try page.run(
                \\globalThis.answers = [];
                \\const source = `
                \\  const nested = (arrays) => { let key = []; for (let i = 1; i < arrays; i++) key = [key]; return key; };
                \\  for (const arrays of [2000, 2001, ${LEVELS}]) {
                \\    try { postMessage(indexedDB.cmp(nested(arrays), 1)); } catch (error) { postMessage(error.name); }
                \\  }
                \\  close();`;
                \\const worker = new Worker(URL.createObjectURL(new Blob([source], { type: 'text/javascript' })));
                \\worker.onmessage = (event) => answers.push(event.data);
            );
            try page.settle();
            try page.run("equal(answers, [1, 'DataError', 'DataError']);");
        }
    }.steps);
}
