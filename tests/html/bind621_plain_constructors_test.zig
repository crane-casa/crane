//! Lane bind621 (GitHub #621): the objects that a page makes of numbers - a rectangle for each `getBoundingClientRect()`, a point, a matrix - and
//! the FormData that it makes for each request end as an Event does (GitHub #650): with the others of their collection, and no destruction chain is
//! run for one.
//!
//! - those of a round end so, each of them, a FormData with its entries;
//! - one is new whatever the one before it in its place was: no number, no entry and no iterator's list of it stays;
//! - a DOMMatrix is made as one object: its constructor and `fromMatrix()` made a DOMMatrixReadOnly each to take its numbers from.
const std = @import("std");
const testing = std.testing;
const h = @import("refcount_holders_helpers.zig");
const bind621_page = @import("bind621_page.zig");
const loop_settle = @import("loop_settle.zig");
const Fixture = bind621_page.Fixture;

const count = 500;

const makers = [_][]const u8{
    // A class's: one of the interface's own is numbers in the JavaScript object, with no end (node650_number_objects_test.zig,
    // node650_matrices_test.zig). A matrix of three dimensions is none of those.
    "new (class extends DOMRect {})(0, 0, i, 1)",
    "new (class extends DOMRectReadOnly {})(i)",
    "new (class extends DOMPoint {})(i, i)",
    "new (class extends DOMPointReadOnly {})()",
    "new (class extends DOMMatrix {})()",
    "new DOMMatrix([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, i + 2, 0, 0, 0, 0, 1])",
    "DOMMatrix.fromMatrix({ m33: i + 2 })",
    "new (class extends DOMMatrixReadOnly {})()",
    "new FormData()",
    "new FormData().append('a', i)",
};

test "the rectangles, points, matrices and FormData objects that a page dropped end together, and a DOMMatrix is one object" {
    if (!bind621_page.counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    const slab = &fixture.browser.scope.slab;
    for (makers) |maker| {
        errdefer std.debug.print("of {s}\n", .{maker});
        const loop = try std.fmt.allocPrint(testing.allocator, "(() => {{ for (let i = 0; i < {d}; i++) {{ {s}; }} }})(); 'ok'", .{ count, maker });
        defer testing.allocator.free(loop);
        // What the page keeps for them once is made with the first ones.
        for (0..2) |round| {
            const ends = try fixture.counter("plain_object_ends");
            const objects = slab.stats().total_allocated;
            try fixture.expectOk(loop);
            const made = slab.stats().total_allocated - objects;
            try fixture.collect();
            try loop_settle.settle(fixture.browser);
            const ended = try fixture.counter("plain_object_ends") - ends;
            errdefer std.debug.print("{d} made, {d} ended together\n", .{ made, ended });
            if (round == 0) continue;
            try testing.expect(made >= count and made < count + 20);
            // (The last one may be on the stack still.)
            try testing.expect(ended >= count - 5 and ended < count + 20);
        }
    }
}

fn theNextOnesAreNew() !void {
    const page = try h.Page.open();
    defer page.close();
    for (0..3) |_| {
        try page.run(
            \\(function () {
            \\  const held = [];
            \\  for (let i = 1; i <= 1000; i++) {
            \\    const rect = new DOMRect(i, i, i, i), point = new DOMPoint(i, i, i, i), matrix = new DOMMatrix([i, i, i, i, i, i]), flat = new DOMMatrix(Array(16).fill(i)), form = new FormData();
            \\    form.append('a', 'b' + i); form.append('a', 'c'); form.append('file', new File(['x' + i], 'n'));
            \\    if ([...form].length !== 3 || form.getAll('a').join() !== 'b' + i + ',c' || form.get('file').name !== 'n') throw new Error('entries');
            \\    if (rect.right !== 2 * i || point.w !== i || !matrix.is2D || flat.is2D || flat.m34 !== i) throw new Error('numbers');
            \\    if (i % 7 === 0) held.push([i, rect, point, matrix, form]);
            \\  }
            \\  globalThis.held = held;
            \\})();
        );
        try page.run("TestUtils.gc();");
        try page.run(
            \\(function () {
            \\  for (let i = 0; i < 1000; i++) {
            \\    const rect = new DOMRect(), fixed = new DOMRectReadOnly(), point = new DOMPoint(), other = new DOMPointReadOnly(), matrix = new DOMMatrix(), form = new FormData();
            \\    if (rect.x || rect.y || rect.width || rect.height || fixed.x || fixed.height || point.x || point.y || point.z || point.w !== 1 || other.w !== 1) throw new Error('a number is left');
            \\    if (!matrix.is2D || !matrix.isIdentity || matrix.m43 !== 0) throw new Error('a matrix is left: ' + matrix);
            \\    if ([...form].length || form.has('a') || form.get('file') !== null) throw new Error('an entry is left');
            \\  }
            \\  for (const [i, rect, point, matrix, form] of held) {
            \\    if (rect.width !== i || point.z !== i || matrix.f !== i || form.get('a') !== 'b' + i || form.get('file').size !== ('x' + i).length || [...form.keys()].join() !== 'a,a,file') throw new Error('one that was held is another');
            \\  }
            \\})();
        );
    }
    try page.run("globalThis.held = null; TestUtils.gc();");
}

test "each of them is new, whatever the one before it in its place was, and what a page keeps stays what it is" {
    try h.onFreshThread(theNextOnesAreNew);
}

test "a DOMMatrix is made of what a DOMMatrixReadOnly is made of, and refuses the same" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const say = (f) => { try { const m = f(); return [m.is2D, m.isIdentity, ...m.toFloat64Array()].join(); } catch (e) { return e.name; } };
        \\  const bad = [];
        \\  for (const init of [undefined, '', 'none', 'translate(1px, 2px) scale(2)', 'matrix3d(1,0,0,0,0,1,0,0,0,0,1,0,1,2,3,1)', 'rotate(90deg)', 'translate(1em)', 'bogus', 'scale(', [], [1], [1, 2, 3, 4, 5, 6],
        \\    Array.from({ length: 16 }, (_, i) => i), [NaN, 0, 0, 1, 0, Infinity], new Float32Array(6), { *[Symbol.iterator]() { yield* [1, 0, 0, 1, 7, 8]; } }, { toString: () => 'scale(3)' }, null, 5]) {
        \\    const given = say(() => new DOMMatrix(init)), wanted = say(() => new DOMMatrixReadOnly(init));
        \\    if (given !== wanted) bad.push(`${init}: ${given}, not ${wanted}`);
        \\  }
        \\  for (const other of [undefined, {}, { a: 2, f: 3 }, { m11: 2, a: 2 }, { m11: 2, a: 3 }, { m13: 1 }, { m13: 1, is2D: true }, { is2D: false }, new DOMMatrix([1, 2, 3, 4, 5, 6])]) {
        \\    const given = say(() => DOMMatrix.fromMatrix(other)), wanted = say(() => DOMMatrixReadOnly.fromMatrix(other));
        \\    if (given !== wanted) bad.push(`from ${JSON.stringify(other)}: ${given}, not ${wanted}`);
        \\  }
        \\  const matrix = new DOMMatrix([1, 2, 3, 4, 5, 6]), copy = DOMMatrix.fromMatrix(matrix);
        \\  if (!(copy instanceof DOMMatrix) || copy === matrix || copy.toString() !== matrix.toString()) bad.push('a copy');
        \\  return bad.length ? bad.join('; ') : 'ok';
        \\})()
    );
}

fn ownersAndTheirsEnd() !void {
    const page = try h.Page.open();
    defer page.close();
    // An object that another keeps, and its owner: script had both, or one of them, and one collection finds both dead. Which ends first is
    // the collector's: here are enough of each for both orders (GitHub #1002).
    for ([_][]const u8{
        "const q = new DOMQuad({ x: i }, {}, { y: i }); q.p1; if (i & 1) q.p3.x = 1;",
        "const q = DOMQuad.fromRect(new DOMRect(0, 0, i, i)); q.p2; q.getBounds();",
        "const c = new AbortController(); c.signal; if (i & 1) c.abort();",
        "const c = new AbortController(); AbortSignal.any([c.signal]);",
        "const u = new URL('https://a.test/?q=' + i); u.searchParams; if (i & 1) u.searchParams.append('b', 'c');",
        "const r = new Response('x' + i, { headers: { a: 'b' } }); r.headers; if (i & 1) r.clone().headers;",
        "const r = new Request('https://a.test/' + i, { headers: { a: 'b' } }); r.headers; if (i & 1) r.signal;",
        "const f = new FormData(); f.append('a', new File(['x'], 'n')); f.get('a'); if (i & 1) [...f]; if (i % 3 === 0) f.delete('a');",
        "const f = new FormData(); f.append('a', 'b'); new FormDataEvent('formdata', { formData: f }).formData; if (i & 1) f.entries().next();",
        "const list = document.body.getClientRects(); if (i & 1) [...list];",
    }) |make| {
        errdefer std.debug.print("of {s}\n", .{make});
        const loop = try std.mem.concat(testing.allocator, u8, &.{ "(function () { for (let i = 0; i < 200; i++) { ", make, " } })();" });
        defer testing.allocator.free(loop);
        try page.run(loop);
        // What the collection found dead ends at the safe points after it.
        for (0..3) |_| {
            try page.run("TestUtils.gc();");
            try loop_settle.settle(page.browser);
        }
    }
}

test "an object and the one that keeps it end in either order when one collection finds both dead" {
    try h.onFreshThread(ownersAndTheirsEnd);
}
