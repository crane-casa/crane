//! Lane bind621 (GitHub #950, #927, #1042): an object that a page's own object keeps for script - a controller's and a request's `signal`, a
//! request's and a response's `headers`, a URL's `searchParams`, a style sheet's `cssRules` - is kept by an internal field of its owner's wrapper,
//! and the owner by one of the object's where the object reads and writes through it.
//!
//! Each read of such an attribute has to give the same object ([SameObject]), and what script put on that object has to be there, for as long as
//! anybody can reach the owner; and a Headers object, or a query object, that script holds alone is still its owner's. They were tied by private
//! properties, two or three to a pair. Each one looked for its key, moved its object to another map and so out of what a young collection may
//! drop: `new AbortController().signal` cost 20,235 instructions, and Chrome's 4,318.
//!
//! - the first read draws no private property;
//! - the owner keeps the object with what script put on it, and the object the owner where it needs it, in the page, in a frame, and in an
//!   isolated world, through collections of both kinds in any order, and past the end of the realm that made them;
//! - nothing is left of a pair that script dropped, and nothing of an owner whose object script holds alone when that needs none.
const std = @import("std");
const testing = std.testing;
const isolated_worlds = @import("browser").isolated_worlds;
const bind621_page = @import("bind621_page.zig");
const loop_settle = @import("loop_settle.zig");
const Fixture = bind621_page.Fixture;
const counts = bind621_page.counts;
const loopOf = bind621_page.loopOf;

/// Each kind of pair: how its owner is made, and the attribute.
const kinds = [_][3][]const u8{
    .{ "AbortController", "new AbortController()", "signal" },
    .{ "Response", "new Response('x', { headers: { a: 'b' } })", "headers" },
    .{ "Request", "new Request('http://bind621.test/x')", "signal" },
    .{ "Request", "new Request('http://bind621.test/x', { headers: { a: 'b' } })", "headers" },
    .{ "URL", "new URL('http://bind621.test/x?a=b')", "searchParams" },
    .{ "CSSStyleSheet", "new CSSStyleSheet()", "cssRules" },
};

/// Whether the object of this attribute keeps its owner: a signal asks nothing of the one it was made for.
fn keepsOwner(attribute: []const u8) bool {
    return !std.mem.eql(u8, attribute, "signal");
}

test "the first read of an object that a page's own object keeps ties the two with no private property" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    inline for (kinds) |kind| {
        const read = comptime loopOf("const o = " ++ kind[1] ++ "; if (o." ++ kind[2] ++ " === o." ++ kind[2] ++ ") k++;");
        // What the realm makes once is made.
        try fixture.expectOk(read);
        const before = try fixture.counter("same_object_links");
        const answered = try fixture.counter("direct_member_calls");
        try fixture.expectOk(read);
        errdefer std.debug.print("{s}.{s}: {d} answered directly\n", .{ kind[0], kind[2], (fixture.counter("direct_member_calls") catch 0) - answered });
        try testing.expectEqual(before, try fixture.counter("same_object_links"));
        // The first read as the second. (`request.signal` is no [SameObject] attribute; its getter answers.)
        if (comptime !std.mem.eql(u8, kind[0] ++ kind[2], "Requestsignal")) try testing.expect(try fixture.counter("direct_member_calls") - answered >= 200);
    }
}

test "a realm whose page asked for no node ties its pairs so too" {
    if (!counts) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk("globalThis.frame = document.body.appendChild(document.createElement('iframe')).contentWindow; 'ok'");
    inline for (kinds) |kind| {
        const read = "frame.eval(`" ++ comptime loopOf("const o = " ++ kind[1] ++ "; if (o." ++ kind[2] ++ " === o." ++ kind[2] ++ ") k++;") ++ "`)";
        try fixture.expectOk(read);
        const answered = try fixture.counter("direct_member_calls");
        const generic = try fixture.counter("same_object_links");
        try fixture.expectOk(read);
        errdefer std.debug.print("{s}.{s}: {d} answered directly\n", .{ kind[0], kind[2], (fixture.counter("direct_member_calls") catch 0) - answered });
        try testing.expectEqual(generic, try fixture.counter("same_object_links"));
        if (comptime !std.mem.eql(u8, kind[0] ++ kind[2], "Requestsignal")) try testing.expect(try fixture.counter("direct_member_calls") - answered >= 200);
    }
}

/// Pairs of every kind, kept by one end alone, let go of, read again and marked, in any order. What is said of a pair is what its marks say: a
/// mark that is gone, or another object, is a pair that came apart.
const walk =
    \\globalThis.Walk = class {
    \\  constructor(seed) { this.seed = seed; this.pairs = []; this.bad = []; }
    \\  next(n) { this.seed ^= this.seed << 13; this.seed ^= this.seed >>> 17; this.seed ^= this.seed << 5; return (this.seed >>> 0) % n; }
    \\  static kinds = KINDS;
    \\  make() {
    \\    const [name, made, attribute] = Walk.kinds[this.next(Walk.kinds.length)], owner = made(), id = this.pairs.length + ':' + name + '.' + attribute;
    \\    const pair = { id, attribute, owner, object: null, weak: new WeakRef(owner), seen: false };
    \\    owner.mark = id;
    \\    this.pairs.push(pair);
    \\  }
    \\  read(pair) {
    \\    const owner = pair.owner ?? pair.weak.deref();
    \\    if (!owner) {
    \\      if (pair.object && pair.attribute !== 'signal') this.bad.push(pair.id + ': the object did not keep its owner');
    \\      if (pair.object && pair.object.mark !== pair.id) this.bad.push(pair.id + ': the object lost what script put on it with its owner');
    \\      return;
    \\    }
    \\    if (owner.mark !== pair.id) this.bad.push(pair.id + ': the owner lost what script put on it');
    \\    const object = owner[pair.attribute];
    \\    if (pair.object && object !== pair.object) this.bad.push(pair.id + ': another object');
    \\    if (pair.seen && object.mark !== pair.id) this.bad.push(pair.id + ': the object lost what script put on it');
    \\    object.mark = pair.id; pair.seen = true;
    \\    pair.object = object;
    \\  }
    \\  step() {
    \\    if (this.pairs.length < 40) this.make();
    \\    const at = this.next(this.pairs.length), pair = this.pairs[at];
    \\    switch (this.next(6)) {
    \\      case 0: case 1: this.read(pair); break;
    \\      case 2: if (pair.owner) pair.object = null; break;             // the owner alone keeps it
    \\      case 3: if (pair.object) pair.owner = null; break;             // the object alone keeps the owner
    \\      case 4: this.pairs[at] = this.pairs[this.pairs.length - 1]; this.pairs.pop(); break;
    \\      case 5: for (let i = 0, last = null; i < 3000; i++) last = [i, last && i % 50 ? last : null]; break;
    \\    }
    \\  }
    \\  steps(n) { for (let i = 0; i < n; i++) this.step(); return this.bad.length ? this.bad.slice(0, 5).join('; ') : 'ok'; }
    \\  look() { for (const pair of this.pairs) this.read(pair); return this.bad.length ? this.bad.slice(0, 5).join('; ') : 'ok'; }
    \\};
;

fn walkSource() []const u8 {
    comptime {
        var list: []const u8 = "[";
        for (kinds) |kind| list = list ++ "['" ++ kind[0] ++ "', () => " ++ kind[1] ++ ", '" ++ kind[2] ++ "'], ";
        const at = std.mem.indexOf(u8, walk, "KINDS").?;
        return walk[0..at] ++ list ++ "]" ++ walk[at + "KINDS".len ..] ++ " 'ok'";
    }
}

test "each of the two keeps the other, with what script put on it, whatever is collected between" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const world = try isolated_worlds.createIsolatedWorld(try fixture.realm(), fixture.page, "__bind621_pairs__", false);
    for ([_]u32{ 1, 0x9E3779B9, 77 }) |seed| {
        const targets = [_]@TypeOf(world){ try fixture.realm(), world };
        for (targets) |target| {
            try Fixture.expectOkIn(target, comptime walkSource());
            var made: [64]u8 = undefined;
            try Fixture.expectOkIn(target, try std.fmt.bufPrint(&made, "globalThis.w = new Walk({d}); 'ok'", .{seed}));
        }
        for (0..12) |_| {
            for (targets) |target| try Fixture.expectOkIn(target, "w.steps(60)");
            try fixture.collect();
            for (targets) |target| try Fixture.expectOkIn(target, "w.look()");
        }
    }
}

test "a pair of a frame that went keeps its two together" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.frame = document.body.appendChild(document.createElement('iframe'));
        \\globalThis.its = frame.contentWindow;
        \\'ok'
    );
    inline for (kinds, 0..) |kind, i| {
        const n = comptime std.fmt.comptimePrint("{d}", .{i});
        try fixture.expectOk("globalThis.owner" ++ n ++ " = its.eval(\"" ++ kind[1] ++ "\"); owner" ++ n ++ ".mark = 'o'; const o" ++ n ++ " = owner" ++ n ++ "." ++ kind[2] ++ "; o" ++ n ++ ".mark = 'c'; " ++
            // Of the signals and the last the owner alone is kept, of the others the object alone.
            (if (i % 2 == 0) "" else "globalThis.object" ++ n ++ " = o" ++ n ++ "; globalThis.weak" ++ n ++ " = new WeakRef(owner" ++ n ++ "); delete globalThis.owner" ++ n ++ ";") ++ " 'ok'");
    }
    try fixture.expectOk("frame.remove(); globalThis.frame = null; globalThis.its = null; 'ok'");
    for (0..2) |_| {
        try fixture.collect();
        try loop_settle.settle(fixture.browser);
    }
    inline for (kinds, 0..) |kind, i| {
        const n = comptime std.fmt.comptimePrint("{d}", .{i});
        errdefer std.debug.print("{s}.{s}\n", .{ kind[0], kind[2] });
        if (i % 2 == 0) {
            try fixture.expectOk("owner" ++ n ++ ".mark === 'o' && owner" ++ n ++ "." ++ kind[2] ++ ".mark === 'c' ? 'ok' : 'came apart: ' + owner" ++ n ++ ".mark + ' ' + owner" ++ n ++ "." ++ kind[2] ++ ".mark");
        } else {
            try fixture.expectOk("object" ++ n ++ ".mark === 'c' && weak" ++ n ++ ".deref()?.mark === 'o' && weak" ++ n ++ ".deref()." ++ kind[2] ++ " === object" ++ n ++ " ? 'ok' : 'came apart: ' + object" ++ n ++ ".mark + ' ' + weak" ++ n ++ ".deref()?.mark");
        }
    }
}

test "an owner whose object needs none goes, though script holds the object" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    inline for (kinds) |kind| {
        try fixture.expectOk("globalThis.kept = []; " ++ comptime loopOf("const o = " ++ kind[1] ++ "; kept.push(o." ++ kind[2] ++ "); k++;"));
        try fixture.collect();
        try loop_settle.settle(fixture.browser);
        const owners = live(&fixture, kind[0]);
        errdefer std.debug.print("{s}.{s}: {d} owners\n", .{ kind[0], kind[2], owners });
        // What a compiled function's frame and its feedback still name may be left.
        if (comptime keepsOwner(kind[2])) try testing.expect(owners >= 100) else try testing.expect(owners <= 8);
        try fixture.expectOk("delete globalThis.kept; 'ok'");
        try fixture.collect();
        try loop_settle.settle(fixture.browser);
    }
}

/// The page's objects of the interface `name`, by the Browser's slab.
fn live(fixture: *Fixture, name: []const u8) usize {
    var count: usize = 0;
    var slots = fixture.browser.scope.slab.iterateLive();
    while (slots.next()) |instance| if (std.mem.eql(u8, instance.vtable.name, name)) {
        count += 1;
    };
    return count;
}

test "a pair that script dropped is gone, both of it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    inline for (kinds) |kind| {
        const dropped = comptime loopOf("const o = " ++ kind[1] ++ "; if (o." ++ kind[2] ++ ") k++;");
        const object = comptime if (std.mem.eql(u8, kind[2], "signal")) "AbortSignal" else if (std.mem.eql(u8, kind[2], "headers")) "Headers" else if (std.mem.eql(u8, kind[2], "cssRules")) "CSSRuleList" else "URLSearchParams";
        const owners = live(&fixture, kind[0]);
        const objects = live(&fixture, object);
        for (0..3) |_| try fixture.expectOk(dropped);
        try fixture.collect();
        try loop_settle.settle(fixture.browser);
        errdefer std.debug.print("{s}.{s}: {d} and {d} are left of 300, of {d} and {d}\n", .{ kind[0], kind[2], live(&fixture, kind[0]), live(&fixture, object), owners, objects });
        try testing.expect(live(&fixture, kind[0]) <= owners + 4 and live(&fixture, object) <= objects + 4);
    }
}
