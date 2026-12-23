//! GitHub #621 (lane bind621): what a step of an iterator - `params.entries().next()`, `for (const [name, value] of headers)` - asks V8
//! for.
//!
//! - Where the iterator is, and what it goes over, are the iterator object's two internal fields: read where V8's header reads them
//!   (v8_layout_reads.zig `receiverField`), with no call and no handle. The API reads them for an iterator that let go of its target.
//! - The end of a walk, `{ value: undefined, done: true }`, is a copy of one object the realm prepared: a new one each time, that a page
//!   may do with as it likes. Nobody is ever given the prepared one, a debugger neither.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;

fn prepared(page: *const Page) u64 {
    return ffi.v8_Debug_PreparedObjects(@ptrCast(@alignCast(page.agent)));
}

test "bind621: a step reads where its iterator is with no call into the API" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, "globalThis.params = new URLSearchParams('a=1&b=2&c=3'); globalThis.headers = new Headers({ a: '1', b: '2' }); 'ok'");
    const before = (try page.record()).read_path_counts.iterator_api_reads;
    try page_mod.expect(page.realm,
        \\const seen = [];
        \\for (let i = 0; i < 20; i++) for (const target of [params, headers, params.keys(), headers.values()]) for (const step of target) seen.push(step);
        \\const steps = [...params.entries()].join(' ') + ' ' + [...headers.keys()].join();
        \\seen.length + ' ' + steps
    , "200 a,1 b,2 c,3 a,b");
    try testing.expectEqual(before, (try page.record()).read_path_counts.iterator_api_reads);
}

test "bind621: an end is a copy of the one the realm prepared, and a page's own" {
    var page = try Page.make();
    defer page.end();
    // The iterators' own prepared object, and a step's result.
    try page_mod.ok(page.realm, "globalThis.params = new URLSearchParams('a=1'); params.entries().next(); 'ok'");
    const before = prepared(&page);
    try page_mod.ok(page.realm, "for (let i = 0; i < 100; i++) for (const _ of params) {} 'ok'");
    try testing.expectEqual(before + 1, prepared(&page));
    try page_mod.ok(page.realm,
        \\(() => {
        \\  const end = () => { const it = params.keys(); it.next(); return it.next(); };
        \\  const plain = (what, r) => {
        \\    const got = [Object.getPrototypeOf(r) === Object.prototype, Object.isExtensible(r), Reflect.ownKeys(r).join('+'), r.value, r.done, r[0], r.own, r[Symbol.for('s')]].join();
        \\    if (got !== 'true,true,value+done,,true,,,') bad.push(what + ': ' + got);
        \\    for (const d of Object.values(Object.getOwnPropertyDescriptors(r))) if (!d.writable || !d.enumerable || !d.configurable) bad.push(what + ': its properties');
        \\  };
        \\  const bad = [], steps = {
        \\    first: () => {}, 'another value': () => { const r = end(); r.value = 'mine'; r.done = false; }, 'own properties': () => { const r = end(); for (let i = 0; i < 40; i++) r['own' + i] = i; r.own = 1; },
        \\    'an element': () => { end()[0] = 'zero'; }, 'a symbol': () => { end()[Symbol.for('s')] = 1; }, 'a key of a WeakMap': () => { globalThis.map = new WeakMap(); map.set(end(), 1); },
        \\    frozen: () => { Object.freeze(end()); }, 'another prototype': () => { Object.setPrototypeOf(end(), { own: 1 }); }, 'without its value': () => { const r = end(); delete r.value; delete r.done; },
        \\    'a number': () => { end().value = 1.5; }, 'an object': () => { end().value = {}; }, 'an accessor': () => { Object.defineProperty(end(), 'value', { get() { return 1; } }); },
        \\  };
        \\  for (const [what, step] of Object.entries(steps)) { step(); plain('after ' + what, end()); }
        \\  if (end() === end()) bad.push('given twice');
        \\  const read = (r) => r.value === undefined && r.done === true;
        \\  for (let i = 0; i < 20000; i++) if (!read(end())) { bad.push('from a hot function'); break; }
        \\  return bad.length === 0 ? 'ok' : bad.slice(0, 6).join('; ');
        \\})()
    );
    try testing.expectEqual(before + 1, prepared(&page));
}

test "bind621: every realm has its own end, of its own Object.prototype" {
    var page = try Page.make();
    defer page.end();
    const frame = try page.frameRealm();
    for ([_]@TypeOf(frame){ page.realm, frame }) |realm| try page_mod.ok(realm, "const it = new URLSearchParams('').keys(); Object.getPrototypeOf(it.next()) === Object.prototype ? 'ok' : 'another realm\\'s'");
    // The frame's `next` gives the frame's, of the page's iterator too: a result is made in the realm of the function.
    try page_mod.ok(frame, "const next = Object.getPrototypeOf(new URLSearchParams('').keys()).next; globalThis.endOf = (it) => { const end = next.call(it); return end.done && end.value === undefined && Object.getPrototypeOf(end) === Object.prototype; }; 'ok'");
    const end_of = try page_mod.global(frame, "endOf");
    defer ffi.v8_Global_Dispose(end_of);
    try page_mod.setGlobal(page.realm, "endOf", end_of);
    try page_mod.expect(page.realm, "[endOf(new URLSearchParams('').keys()), endOf(new URLSearchParams('').entries())].join()", "true,true");
}

test "bind621: a debugger's query for a page's plain objects does not find the prepared end" {
    if (engine.capabilities.inspector_protocol != .unsupported) try queryLeavesOutTheEnd() else return error.SkipZigTest;
}

/// The last message a session's channel received.
const Channel = struct {
    last: []u8 = &.{},

    fn send(host: ?*anyopaque, message: []const u8) void {
        const self: *Channel = @ptrCast(@alignCast(host.?));
        const copy = testing.allocator.dupe(u8, message) catch return;
        testing.allocator.free(self.last);
        self.last = copy;
    }

    /// The remote object the last answer names.
    fn object(self: *const Channel) ![]const u8 {
        const marker = "\"objectId\":\"";
        const start = (std.mem.indexOf(u8, self.last, marker) orelse return error.NoObjectId) + marker.len;
        const end = std.mem.indexOfScalarPos(u8, self.last, start, '"') orelse return error.NoObjectId;
        return self.last[start..end];
    }
};

fn queryLeavesOutTheEnd() !void {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, "for (const _ of new URLSearchParams('a=1')) {} 'ok'");
    var channel: Channel = .{};
    defer testing.allocator.free(channel.last);
    const session = try engine.inspectorConnect(page.agent, 1, .{ .context = &channel, .send = Channel.send });
    defer engine.inspectorDisconnect(session);
    const id = try engine.inspectorContextCreated(&.{ .realm = page.realm, .group = 1, .origin = "https://evt657.test", .aux_data = "{\"isDefault\":true}", .is_default = true });
    var buffer: [1024]u8 = undefined;
    engine.inspectorDispatch(session, try std.fmt.bufPrint(&buffer, "{{\"id\":1,\"method\":\"Runtime.evaluate\",\"params\":{{\"expression\":\"Object.prototype\",\"contextId\":{d}}}}}", .{id}));
    engine.inspectorDispatch(session, try std.fmt.bufPrint(&buffer, "{{\"id\":2,\"method\":\"Runtime.queryObjects\",\"params\":{{\"prototypeObjectId\":\"{s}\"}}}}", .{try channel.object()}));
    engine.inspectorDispatch(session, try std.fmt.bufPrint(&buffer, "{{\"id\":3,\"method\":\"Runtime.callFunctionOn\",\"params\":{{\"objectId\":\"{s}\",\"returnByValue\":true,\"functionDeclaration\":\"function() {{ return 'ends: ' + this.filter((o) => Reflect.ownKeys(o).map(String).join() === 'value,done').length; }}\"}}}}", .{try channel.object()}));
    if (std.mem.indexOf(u8, channel.last, "\"ends: 0\"") == null) {
        std.debug.print("received: {s}\n", .{channel.last});
        return error.TestUnexpectedResult;
    }
}
