//! The first matrix of a realm is six numbers too (GitHub #1060; engines/v8 number_objects.zig).
//!
//! What the binding makes a realm's objects of is learned of the first one, and that one had an instance for good, with every call on it the
//! generic callback's, and every call that takes it as an argument: `const m = new DOMMatrix()` at the top of a drawing's script is the one
//! that the page keeps.
//!
//! What this file pins: in a realm that has made none before, a matrix, a point or a rectangle that a constructor makes, or a member of
//! another one, is its numbers; what is not the interface's own constructor's object has its instance, and takes nothing from the others.
//!
//! tests/html is one executable: the engine may already be started.
const std = @import("std");
const testing = std.testing;
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

fn askedOfTheHeap(fixture: *Fixture) !u64 {
    const scope = (try fixture.realm()).browserScope() orelse return error.NoBrowserScope;
    return scope.slab.stats().total_allocated;
}

/// `W` is the window of a frame that has just been made.
const cases = [_]struct { keep: []const u8, loop: []const u8 }{
    .{ .keep = "globalThis.m = new W.DOMMatrix([1, 0, 0, 1, 2, 3]);", .loop = "if (m.translate(i, 2).e === i + 2) k++;" },
    .{ .keep = "globalThis.m = new W.DOMMatrix([1, 0, 0, 1, 2, 3]); globalThis.o = new W.DOMMatrix([2, 0, 0, 2, 5, 7]);", .loop = "if (m.multiply(o).e === 7) k++;" },
    .{ .keep = "globalThis.m = new W.DOMMatrixReadOnly('matrix(1, 0, 0, 1, 2, 3)');", .loop = "if (W.DOMMatrix.fromMatrix(m).e === 2) k++;" },
    .{ .keep = "globalThis.p = new W.DOMPoint(1, 2); globalThis.m = new W.DOMMatrix([1, 0, 0, 1, 2, 3]);", .loop = "if (p.matrixTransform(m).x === 3) k++;" },
    // The point that the member makes is the realm's first.
    .{ .keep = "globalThis.p = new W.DOMPointReadOnly(1, 2);", .loop = "if (p.matrixTransform().y === 2) k++;" },
    .{ .keep = "globalThis.m = new W.DOMMatrixReadOnly([1, 0, 0, 1, 2, 3]).scale(2);", .loop = "if (m.scale(i).a === 2 * i) k++;" },
    // A subclass's object, which has an instance, is none of theirs.
    .{ .keep = "class M extends W.DOMMatrix {} globalThis.s = new M([1, 0, 0, 1, 2, 3]); if (!(s instanceof M) || s.e !== 2) throw new Error('a subclass'); globalThis.m = new W.DOMMatrix([1, 0, 0, 1, 2, 3]);", .loop = "if (m.translate(i, 2).f === 5) k++;" },
    .{ .keep = "globalThis.r = new W.DOMRect(1, 2, 3, 4);", .loop = "if (r.right === 4 && W.DOMRect.fromRect(r).x === 1) k++;" },
};

test "node650: the first matrix, point or rectangle of a realm is its numbers, and so is every call on it" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    inline for (cases) |case| {
        errdefer std.debug.print("{s} {s}\n", .{ case.keep, case.loop });
        try fixture.expectOk("globalThis.W = document.body.appendChild(document.createElement('iframe')).contentWindow; W.Object && 'ok'");
        const bound = try fixture.counter("number_objects_bound");
        try fixture.expectOk("(() => { " ++ case.keep ++ " })(); 'ok'");
        const asked = try askedOfTheHeap(&fixture);
        try fixture.expectOk(comptime loopOf(case.loop));
        const blocks = try askedOfTheHeap(&fixture) - asked;
        const instances = try fixture.counter("number_objects_bound") - bound;
        errdefer std.debug.print("{d} blocks for a hundred, {d} objects that got an instance\n", .{ blocks, instances });
        // (The interface that the loop makes the first object of may be learned of an instance that is freed at once.)
        try testing.expect(blocks <= 2);
        try testing.expectEqual(0, instances);
    }
}

test "node650: a constructor that another NewTarget calls first, one of a frame that is gone and one whose argument throws make what they always made" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const same = (a, b, what) => { if (!Object.is(a, b)) throw new Error(`${what}: ${String(a)} is not ${String(b)}`); };
        \\  const frame = () => document.body.appendChild(document.createElement('iframe'));
        \\  // Another NewTarget, whose prototype it gets.
        \\  let W = frame().contentWindow; function T() {} T.prototype = Object.create(W.DOMMatrix.prototype, { mine: { value: 1 } });
        \\  const made = W.Reflect.construct(W.DOMMatrix, [[1, 0, 0, 1, 2, 3]], T); same(made.mine, 1, 'its prototype'); same(made.e, 2, 'its number'); same(made.translate(1, 1).e, 3, 'a call on it');
        \\  same(Object.getPrototypeOf(new W.DOMMatrix()), W.DOMMatrix.prototype, 'the next one');
        \\  // A frame that is gone.
        \\  const gone = frame(); W = gone.contentWindow; const D = W.DOMMatrix, P = W.DOMPoint; gone.remove();
        \\  const late = new D([1, 0, 0, 1, 2, 3]); same(late.e, 2, 'of a frame that is gone'); same(late.multiply(late).e, 4, 'and a call on it'); same(new P(1, 2).matrixTransform(late).x, 3, 'and a point there');
        \\  // An argument that throws, before the realm has made any.
        \\  W = frame().contentWindow; let threw = 0; try { new W.DOMMatrix([1, 2, 3]); } catch (e) { threw += e instanceof W.TypeError; } try { new W.DOMMatrix({ toString() { throw new RangeError('no'); } }); } catch (e) { threw += e instanceof RangeError; }
        \\  same(threw, 2, 'errors'); same(new W.DOMMatrix().isIdentity, true, 'and the first after them');
        \\})(); 'ok'
    );
}
