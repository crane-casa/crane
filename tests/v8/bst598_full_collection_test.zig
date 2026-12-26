//! A full collection in the middle of what the binding does for a call ends nothing, at whichever of its places it comes (GitHub #1645).
//!
//! V8 makes a full collection where its young generation runs out while it marks for one, so in the middle of any native step that allocates.
//! A young one leaves alone what the agent's caches know of their records; a full one goes through all of them, and takes what a weak handle
//! names. So each call here is made with a full collection at every one of the places where the adapter asks V8 for memory
//! (every_allocation.zig, `everyPlace`).

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");
const every_allocation = @import("every_allocation.zig");
const Page = fixture.Page;

fn counterOf(name: []const u8) !i64 {
    const counters = try engine.diagnosticCounters(testing.allocator);
    defer testing.allocator.free(counters);
    for (counters) |counter| if (std.mem.eql(u8, counter.name, name)) return counter.value;
    return error.NoSuchCounter;
}

test "bst598 full collections: a collection comes at the place that a test names, and is what it asks for" {
    var page = try Page.make();
    defer page.end();
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    for ([_]bool{ true, false, true }) |full| {
        const fulls = try counterOf("full_gc_count");
        const young = try counterOf("minor_gc_count");
        _ = ffi.v8_test_Isolate_CollectAt(isolate, 3, full);
        for (1..6) |place| {
            // One String is one place.
            const last = ffi.v8_Isolate_CollectionSerial(isolate);
            ffi.v8_String_Dispose(ffi.v8_String_NewFromUtf8(isolate, "text", 4) orelse return error.NoString);
            try testing.expectEqual(place == 3, ffi.v8_Isolate_CollectionSerial(isolate) != last);
        }
        try testing.expectEqual(@as(u32, 0), ffi.v8_test_Isolate_CollectAt(isolate, 7, true));
        try testing.expectEqual(@as(u32, 7), ffi.v8_test_Isolate_CollectAt(isolate, 0, false));
        try testing.expectEqual(full, try counterOf("full_gc_count") > fulls);
        try testing.expectEqual(!full, try counterOf("minor_gc_count") > young);
    }
}

/// A call that hands script an object that the browser made and hung something on before: what hangs on it waits for the object's wrapper, which
/// is made with the answer, and is drawn then.
const Handed = struct { call: []const u8, right: []const u8, make: []const u8 = "({})" };

const handed = [_]Handed{
    // The event that asks for more entries has them by an edge that waits for its wrapper, made for the listener.
    .{ .make = "(() => { const form = document.createElement('form'); form.onformdata = (event) => { form.seen = event.formData; }; return form; })()", .call = "(new FormData(made), made.seen)", .right = "got instanceof FormData && [...got].length === 0" },
    .{ .make = "document.createElement('video')", .call = "made.addTextTrack('captions', 'l')", .right = "got.label === 'l' && made.textTracks[0] === got && got.cues.length === 0" },
    .{ .call = "AbortSignal.abort(made)", .right = "got.aborted && got.reason === made" },
    .{ .make = "new AbortController()", .call = "AbortSignal.any([made.signal])", .right = "!got.aborted && (made.abort(made), got.aborted && got.reason === made)" },
    .{ .make = "(node) => 1", .call = "document.createTreeWalker(document, 1, made)", .right = "got.filter === made && got.root === document && got.nextNode() === document.documentElement" },
    .{ .make = "(node) => 1", .call = "document.createNodeIterator(document, 1, made)", .right = "got.filter === made && got.root === document && got.nextNode() === document.documentElement" },
    .{ .call = "performance.mark('m', { detail: made })", .right = "got.name === 'm' && typeof got.detail === 'object'" },
    .{ .call = "document.implementation.createHTMLDocument('t')", .right = "got.title === 't' && got.implementation !== document.implementation" },
    .{ .call = "new Response('text').clone()", .right = "got instanceof Response && !got.bodyUsed" },
};

test "bst598 full collections: an object that has things hung on it already is handed to script whole" {
    var page = try Page.make();
    defer page.end();
    try every_allocation.install(page.realm);
    for (handed) |one| {
        var buffer: [1024]u8 = undefined;
        try fixture.ok(page.realm, try std.fmt.bufPrint(&buffer,
            \\(() => {{
            \\  const answer = everyPlace({{ make: () => {s}, call: (made) => {s}, right: (made, got) => {s}, least: 1 }});
            \\  return answer === 'ok' ? 'ok' : `{s}: ${{answer}}`;
            \\}})()
        , .{ one.make, one.call, one.right, one.call }));
    }
}

test "bst598 full collections: an event that the browser fires has its object whole" {
    var page = try Page.make();
    defer page.end();
    try every_allocation.install(page.realm);
    // Its listener is called with the wrapper that is made then.
    try fixture.ok(page.realm,
        \\(() => {
        \\  let seen;
        \\  document.body.onclick = (event) => { seen = event; };
        \\  return everyPlace({
        \\    make: () => { seen = null; return document.body; },
        \\    call: (body) => (body.click(), seen),
        \\    right: (body, got) => got.type === 'click' && got.target === body && got.isTrusted === false && got.view === window,
        \\    least: 1,
        \\  });
        \\})()
    );
}

test "bst598 full collections: the first options object that an agent is given is read whole" {
    // What V8's maps say is asked once in an agent, where the first of them is read (v8_wrapper.cpp readsMapFacts): so each has an agent of its own.
    var place: u32 = 1;
    while (true) : (place += 1) {
        var page = try Page.make();
        defer page.end();
        try every_allocation.install(page.realm);
        var buffer: [512]u8 = undefined;
        try fixture.ok(page.realm, try std.fmt.bufPrint(&buffer,
            \\(() => {{
            \\  const given = {{ cancelable: true, bubbles: true, detail: 'd' }};
            \\  collectAt({d}, true);
            \\  const event = new CustomEvent('x', given), again = new CustomEvent('y', given);
            \\  return [event, again].every((e) => e.cancelable && e.bubbles && !e.composed && e.detail === 'd') ? 'ok' : 'wrong';
            \\}})()
        , .{place}));
        if (ffi.v8_test_Isolate_CollectAt(@ptrCast(@alignCast(page.agent)), 0, false) != 0) break;
    }
    // What is asked of the maps are some objects that are made to be looked at.
    try testing.expect(place > 4);
}
