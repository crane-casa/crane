//! Lane bind621 (GitHub #621): the objects that a page makes of numbers - a rectangle for each `getBoundingClientRect()`, a point, a matrix - and
//! the FormData that it makes for each request end as an Event does (GitHub #650): with the others of their collection, and their storage is the
//! next ones'.
//!
//! - what a round of them asks of the heap is what the round before did not leave;
//! - one is new whatever the one before it in its place was: no number, no entry and no iterator's list of it stays;
//! - a DOMMatrix is made as one object: its constructor and `fromMatrix()` made a DOMMatrixReadOnly each to take its numbers from.
const std = @import("std");
const testing = std.testing;
const h = @import("refcount_holders_helpers.zig");
const runtime = h.runtime;
const Fixture = @import("bind621_page.zig").Fixture;

const round_size = 4000;

fn round(comptime made: []const u8) []const u8 {
    return "(function () { for (let i = 0; i < 4000; i++) { " ++ made ++ "; } })();";
}

const makers = [_][]const u8{
    "new DOMRect(0, 0, i, 1)",
    "new DOMRectReadOnly(i)",
    "new DOMPoint(i, i)",
    "new DOMPointReadOnly()",
    "new DOMMatrix()",
    "new DOMMatrix([i, 0, 0, 1, 0, 0])",
    "DOMMatrix.fromMatrix({ a: i })",
    "new DOMMatrixReadOnly()",
    "document.body.getBoundingClientRect()",
    "new FormData()",
    "new FormData().append('a', i)",
};

fn theDeadAreTheNextOnes() !void {
    const page = try h.Page.open();
    defer page.close();
    const scope = runtime.BrowserScope.ofInstance((try page.node("document")).instance());
    inline for (makers) |maker| {
        errdefer std.debug.print("of {s}\n", .{maker});
        // The first round's nobody counted; what the second's leave stays.
        for (0..2) |_| {
            try page.run(comptime round(maker));
            try page.run("TestUtils.gc();");
        }
        const before = scope.slab.stats().total_allocated;
        try page.run(comptime round(maker));
        const asked = scope.slab.stats().total_allocated - before;
        errdefer std.debug.print("{d} objects asked of the heap\n", .{asked});
        // The newest dead may not be issued yet.
        try testing.expect(asked < round_size / 2);
        try page.run("TestUtils.gc();");
    }
}

test "the storage of a page's dead rectangles, points, matrices and FormData objects is their next ones'" {
    try h.onFreshThread(theDeadAreTheNextOnes);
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
