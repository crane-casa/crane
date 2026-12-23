//! GitHub #827 (lane bind621): a range, a node iterator and a media query list leave the list their document keeps of them in as many steps
//! as when they are the only one on it.
//!
//! An object leaves when the collector takes it: the list was searched from its start, and every later entry moved down a place. A page
//! that makes ranges in a loop, or asks matchMedia() in a render function, paid for all that wait to be collected, again for each one that
//! goes: 79,500 instructions a `document.createRange()` with 20,000 made, 10,600 with 1,000 (Chrome 160: 660).
//!
//! And its end asks nothing under its Browser's lock: each reference on a document that ended looked for the document's queued
//! lifecycle tasks in the list of all that the Browser keeps, 900 instructions of the 6,750 a range takes in all.
//!
//! What a walk of the list does when entries go under it is src/dom/live_range_list.zig's own tests'.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const instruction_count = @import("instruction_count");
const Fixture = @import("bind621_page.zig").Fixture;

const Kind = enum {
    range,
    iterator,
    media_query_list,

    fn make(kind: Kind, document: *runtime.Instance) !*runtime.Instance {
        return switch (kind) {
            .range => interfaces.Document.call_createRange(document),
            .iterator => interfaces.Document.call_createNodeIterator(document, (try interfaces.Document.get_documentElement(document)).?, .notPassed(), .notPassed()),
            .media_query_list => interfaces.MediaQueryList.initWith(document.ctx.allocator, document.ctx, .{ .media_document = document, .media_query = "(min-width: 1px)" }),
        };
    }
};

/// The end of `count` objects of `kind`, made one after the other: the instructions of each.
const Leaving = struct {
    realm: runtime.Context,
    kind: Kind,
    count: usize,
    /// The one made last goes first, as nothing else does that is searched for; else the first one, behind which all the others move.
    last_first: bool,
    result: anyerror!u64 = error.NotRun,
    /// How often the ends searched the Browser's list of supplements, under its lock.
    lookups: u64 = 0,

    fn steps(data: ?*anyopaque) void {
        const self: *Leaving = @ptrCast(@alignCast(data.?));
        self.result = self.run();
    }

    fn run(self: *Leaving) !u64 {
        const window: *runtime.Instance = @ptrCast(@alignCast(self.realm.realm.?.global_object.?));
        const document = try interfaces.Window.get_document(window);
        const made = try testing.allocator.alloc(*runtime.Instance, self.count);
        defer testing.allocator.free(made);
        for (made) |*one| one.* = try self.kind.make(document);
        const scope = runtime.BrowserScope.ofInstance(document);
        const before = scope.locked_lookups;
        var counter = try instruction_count.Counter.start();
        defer counter.deinit();
        for (0..made.len) |i| runtime.Instance.deinit(made[if (self.last_first) made.len - 1 - i else i]);
        const instructions = counter.read();
        self.lookups = scope.locked_lookups - before;
        return instructions / self.count;
    }
};

test "an object leaves its document's list in as many steps, however many are on it" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const realm = try fixture.realm();
    for (std.enums.values(Kind)) |kind| for ([_]bool{ true, false }) |last_first| {
        var each: [2]u64 = undefined;
        for ([_]usize{ 250, 4_000 }, &each) |count, *instructions| {
            var leaving: Leaving = .{ .realm = realm, .kind = kind, .count = count, .last_first = last_first };
            try engine.runInRealm(realm, Leaving.steps, &leaving);
            instructions.* = try leaving.result;
        }
        errdefer std.debug.print("{t}, the {s} one first: {d} instructions each of 250, {d} each of 4,000\n", .{ kind, if (last_first) "last" else "first", each[0], each[1] });
        try testing.expect(each[1] < each[0] * 3 / 2);
    };
}

test "an object's end takes no lock of its Browser's" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    const realm = try fixture.realm();
    for (std.enums.values(Kind)) |kind| {
        var leaving: Leaving = .{ .realm = realm, .kind = kind, .count = 50, .last_first = true };
        try engine.runInRealm(realm, Leaving.steps, &leaving);
        _ = try leaving.result;
        errdefer std.debug.print("{t}: {d} searches under the lock for 50 ends\n", .{ kind, leaving.lookups });
        try testing.expectEqual(0, leaving.lookups);
    }
}

test "what is collected is on no list, and what is kept is told of every change" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\globalThis.list = document.createElement('ul'); for (let i = 0; i < 6; i++) list.append(document.createElement('li')); document.body.append(list);
        \\globalThis.kept = []; globalThis.walkers = [];
        \\for (let i = 0; i < 300; i++) { const r = document.createRange(), w = document.createNodeIterator(list); r.setStart(list, 2); r.setEnd(list, 5); w.nextNode(); w.nextNode(); if (i % 3 === 1) { kept.push(r); walkers.push(w); } matchMedia('(min-width: ' + i + 'px)'); }
        \\'ok'
    );
    try fixture.collect();
    try fixture.expectOk(
        \\(() => {
        \\  const bad = []; list.firstChild.remove(); // The first item: each range moves down by one, and each iterator is at the list again.
        \\  for (const r of kept) if (r.startOffset !== 1 || r.endOffset !== 4) bad.push('a range at ' + r.startOffset + ' to ' + r.endOffset);
        \\  for (const w of walkers) if (w.referenceNode !== list) bad.push('an iterator at ' + w.referenceNode.localName);
        \\  // One that moves to another document leaves the one it was in, and a change here is nothing to it.
        \\  const other = document.implementation.createHTMLDocument(), item = other.body.appendChild(other.createElement('p')); item.append('x', 'y'); const moved = kept[50]; moved.selectNodeContents(item);
        \\  list.lastChild.remove(); if (moved.endOffset !== 2 || kept[0].endOffset !== 4 || kept[99].endOffset !== 4) bad.push('after the last item: ' + [moved.endOffset, kept[0].endOffset, kept[99].endOffset]);
        \\  item.firstChild.remove(); if (moved.endOffset !== 1) bad.push('in the other document: ' + moved.endOffset);
        \\  return bad.length === 0 ? 'ok' : [...new Set(bad)].slice(0, 5).join('; ');
        \\})()
    );
}
