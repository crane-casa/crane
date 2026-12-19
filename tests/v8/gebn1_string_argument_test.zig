//! Lane gebn1 (GitHub #551, #595): a String argument whose characters are
//! all one byte (Latin-1, as most are) and whose UTF-8 fits the call's
//! buffer is read with V8's one-byte copy, ASCII as it is and the rest of
//! Latin-1 widened to two bytes in place, as Blink reads a one-byte string
//! (ToBlinkString: IsOneByte, then WriteOneByteV2). It was encoded through
//! String::WriteUtf8, whose setup is most of a short argument's read: the
//! `id` of `document.getElementById(id)` and the name of
//! `el.hasAttribute(name)`.
//!
//! The path changes nothing a caller sees, so the first test counts the
//! arguments still UTF-8 encoded (docs/lessons/testing-a-fast-reject-that-
//! only-skips-work-needs-a-test-that-it-engaged.md); the second pins that
//! every kind of String reads back exactly, at the buffer's edges.
//!
//! Real V8, a real agent and a Window realm of it, as
//! tests/v8/gebn1_same_object_edge_test.zig.

const std = @import("std");
const test_process = @import("test_process.zig");
const testing = std.testing;
const runtime = @import("runtime");
const v8 = @import("v8");
const ffi = v8.ffi;
const protocol = @import("engine");
const interfaces = @import("interfaces");

const WindowHost = struct {
    fn createGlobalObject(r: runtime.Context, global_this: runtime.JSValue, host: ?*anyopaque) ?*runtime.Instance {
        _ = global_this;
        _ = host;
        return interfaces.Window.init(std.heap.c_allocator, r) catch null;
    }
};

const Reports = struct {
    count: usize = 0,

    fn report(host: ?*anyopaque, info: *const protocol.ErrorInfo) void {
        const self: *Reports = @ptrCast(@alignCast(host.?));
        self.count += 1;
        std.debug.print("reported: {s}\n", .{info.message});
    }

    fn reporter(self: *Reports) protocol.Reporter {
        return .{ .report = report, .host = self };
    }
};

const no_hooks: protocol.HostHooks = .{};

fn windowRealm(agent: *protocol.Agent) !runtime.Context {
    return protocol.createWindowRealm(&.{
        .agent_cluster_cross_origin_isolated = true,
        .agent = agent,
        .allocator = std.heap.c_allocator,
        .from_snapshot = false,
        .timer = null,
        .origin = "https://gebn1.test",
        .create_global_object = WindowHost.createGlobalObject,
    });
}

const Page = struct {
    agent: *protocol.Agent,
    realm: runtime.Context,

    fn open() !Page {
        test_process.start();
        const agent = try protocol.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &no_hooks, .host = null, .allocator = std.heap.c_allocator });
        errdefer protocol.destroyAgent(agent);
        return .{ .agent = agent, .realm = try windowRealm(agent) };
    }

    fn close(self: Page) void {
        protocol.destroyWindowRealm(self.realm, .global_detached);
        protocol.destroyAgent(self.agent);
    }

    fn isolate(self: Page) *ffi.Isolate {
        return @ptrCast(@alignCast(self.agent));
    }

    fn utf8Writes(self: Page) u64 {
        return ffi.v8_Isolate_GetArgumentUtf8Writes(self.isolate());
    }

    /// V8's used_heap_size (Isolate::GetHeapStatistics), on the agent's
    /// thread.
    fn heapUsed(self: Page) usize {
        var limit: usize = 0;
        var used: usize = 0;
        ffi.v8_Isolate_HeapSizeLimit(self.isolate(), &limit, &used);
        return used;
    }

    /// A full collection, twice, after a microtask checkpoint.
    fn collect(self: Page) !void {
        try protocol.performMicrotaskCheckpoint(self.agent);
        const Collect = struct {
            fn steps(data: ?*anyopaque) void {
                protocol.requestGarbageCollection(@ptrCast(@alignCast(data.?)));
            }
        };
        try protocol.runInRealm(self.realm, Collect.steps, self.agent);
        try protocol.runInRealm(self.realm, Collect.steps, self.agent);
    }

    /// Run `source` in `realm`; it must complete with `expected`.
    fn expectIn(realm: runtime.Context, source: []const u8, expected: []const u8) !void {
        var reports: Reports = .{};
        const got = protocol.evaluateClassicScriptToString(realm, .{ .utf8 = source }, "", null, testing.allocator, reports.reporter()) catch |err| {
            std.debug.print("evaluating failed ({s}, {d} reported): {s}\n", .{ @errorName(err), reports.count, source });
            return err;
        };
        defer testing.allocator.free(got);
        try testing.expectEqual(@as(usize, 0), reports.count);
        try testing.expectEqualStrings(expected, got);
    }

    fn expect(self: Page, source: []const u8, expected: []const u8) !void {
        try expectIn(self.realm, source, expected);
    }
};

const page_setup =
    \\globalThis.doc = new Document().implementation.createHTMLDocument('');
    \\globalThis.e = doc.createElement('div');
    \\e.id = 'c-7';
    \\doc.body.append(e);
    \\'ok'
;

test "a one-byte String argument that fits the call's buffer is read with no UTF-8 encoding" {
    const page = try Page.open();
    defer page.close();
    try page.expect(page_setup, "ok");
    const before = page.utf8Writes();
    try page.expect(
        \\(() => {
        \\  for (let k = 0; k < 100; k++) if (doc.getElementById('c-7') !== e) return 'ASCII id';
        \\  for (let k = 0; k < 100; k++) if (!e.hasAttribute('id')) return 'ASCII name';
        \\  for (let k = 0; k < 100; k++) if (doc.getElementById('caf\u00e9') !== null) return 'Latin-1 id';
        \\  return 'ok';
        \\})()
    , "ok");
    const one_byte = page.utf8Writes() - before;
    std.debug.print("300 one-byte String arguments: {d} UTF-8 encoded\n", .{one_byte});
    try testing.expectEqual(@as(u64, 0), one_byte);
    // A two-byte String still is: the count counts what it names.
    const two_byte_before = page.utf8Writes();
    try page.expect("(() => { for (let k = 0; k < 100; k++) if (doc.getElementById('\\u0100x') !== null) return 'two-byte id'; return 'ok'; })()", "ok");
    try testing.expectEqual(@as(u64, 100), page.utf8Writes() - two_byte_before);
}

test "a String argument reads back exactly: ASCII, Latin-1 and two-byte, at the buffer's edges, flat, cons and sliced" {
    const page = try Page.open();
    defer page.close();
    try page.expect(page_setup, "ok");
    try page.expect(
        \\(() => {
        \\  let cons = 'abcdefghijkl'; cons += '\u00e9\u00ff';
        \\  const sliced = ('\u00e9'.repeat(40) + 'x').slice(3, 30);
        \\  const cases = ['', 'a', 'c-8', '\u00e9', '\u00ff\u0080', 'a'.repeat(127), 'a'.repeat(128), 'a'.repeat(129),
        \\    '\u00e9'.repeat(63) + 'aa', '\u00e9'.repeat(64), '\u00e9'.repeat(65), 'a'.repeat(126) + '\u00e9',
        \\    'a'.repeat(127) + '\u00e9', '\u0100', 'a\uD800b', '\uD83D\uDE00', cons, sliced, 'x'.repeat(300) + '\u00e9'];
        \\  for (const s of cases) {
        \\    const name = JSON.stringify(s.slice(0, 12)) + ' (' + s.length + ' code units)';
        \\    e.setAttribute('data-v', s);
        \\    if (e.getAttribute('data-v') !== s) return 'setAttribute value ' + name;
        \\    if (!s.length) continue;
        \\    e.id = s;
        \\    if (e.id !== s) return 'id ' + name;
        \\    if (doc.getElementById(s) !== e) return 'getElementById ' + name;
        \\    if (doc.getElementById(s + 'z') !== null) return 'getElementById of a longer ' + name;
        \\  }
        \\  return 'ok';
        \\})()
    , "ok");
}

test "a one-byte String is checked for ASCII eight bytes at a time: lengths off the word, a non-ASCII byte in the last partial word" {
    const page = try Page.open();
    defer page.close();
    try page.expect(page_setup, "ok");
    const before = page.utf8Writes();
    // Every length from 1 to 40 - none, one and several whole words, and every
    // partial last word - all ASCII, then with a Latin-1 character at the
    // end (the last partial word, or the last byte of a whole word), at the
    // start, and alone in a word of its own.
    try page.expect(
        \\(() => {
        \\  for (let n = 1; n <= 40; n++) {
        \\    const ascii = 'a'.repeat(n);
        \\    const cases = [ascii, 'a'.repeat(n - 1) + '\u00e9', '\u00ff' + 'a'.repeat(n - 1), 'a'.repeat(n) + '\u0080' + 'b'.repeat(8)];
        \\    for (const s of cases) {
        \\      e.setAttribute('data-v', s);
        \\      if (e.getAttribute('data-v') !== s) return 'setAttribute value of ' + s.length + ': ' + JSON.stringify(s);
        \\      e.id = s;
        \\      if (doc.getElementById(s) !== e) return 'getElementById of ' + s.length + ': ' + JSON.stringify(s);
        \\    }
        \\  }
        \\  return 'ok';
        \\})()
    , "ok");
    // All of them one-byte Strings that fit: none UTF-8 encoded.
    try testing.expectEqual(@as(u64, 0), page.utf8Writes() - before);
}

test "a cons-string argument is flattened, as WriteUtf8 and Blink's ValueView do" {
    // Script's `a + b` makes a cons string. String::WriteUtf8, the
    // binding's read before the one-byte path, flattens it first (V8 15.7
    // src/objects/string.cc String::WriteUtf8), and so does Blink's read,
    // String::ValueView. String::WriteOneByte reads the tree without
    // flattening it (WriteToFlat): nothing allocated, the page's young
    // generation filled more slowly, and the collection that settled
    // perf_bench's query.qsa-generated rows (selectors made by
    // concatenation) came later - their settled footprint rose 13-30% on
    // both OSes (lane gebn1). Flattened once, a cons string is also flat for
    // every later read. Observed as V8's used heap: 200 flat copies.
    const page = try Page.open();
    defer page.close();
    try page.expect(page_setup, "ok");
    try page.expect(
        \\globalThis.made = { cons: [], flat: [] };
        \\for (let k = 0; k < 200; k++) {
        \\  let s = 'data-' + 'x'.repeat(40);
        \\  s += '-' + k + '-' + 'y'.repeat(40);
        \\  made.cons.push(s);
        \\  made.flat.push(('z'.repeat(80) + String(k).padStart(8, '0')).toUpperCase());
        \\}
        \\globalThis.readAll = (list) => { let k = 0; for (const s of list) if (e.hasAttribute(s)) k++; return k; };
        \\readAll(made.flat.map((s) => s.toUpperCase()));
        \\'ok'
    , "ok");
    // Flat strings first: what reading 200 arguments allocates besides any
    // flattening.
    try page.collect();
    const before_flat = page.heapUsed();
    try page.expect("String(readAll(made.flat))", "0");
    const flat_delta = page.heapUsed() -| before_flat;
    try page.collect();
    const before_cons = page.heapUsed();
    try page.expect("String(readAll(made.cons))", "0");
    const cons_delta = page.heapUsed() -| before_cons;
    std.debug.print("heap used by reading 200 arguments: flat {d} bytes, cons {d} bytes\n", .{ flat_delta, cons_delta });
    // 200 flat copies of about 90 one-byte characters each: well over 15 KB.
    try testing.expect(cons_delta >= flat_delta + 15_000);
}
