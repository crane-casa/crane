//! Lane bst598 (GitHub #1568): cache.put() whose response cannot be read once the operation has the two records.
//!
//! put() gave the stored request and response to its operation, wrote `undefined` over its own two and went on; its `errdefer`s, which free them, stood still.
//! So an error after that freed memory that was not there: where a tab or a browser context was closed while its worker put into a cache, the reading of the
//! body failed, since the worker's agent had been told to end, and the browser ended with a segmentation fault, after 4 to 16 of them.
//!
//! - Guarded: put() with each of its allocations failing once, one after the other, the ones after it has given the records away among them: it frees each
//!   block once (the test's allocator checks), it says so to the page, and the cache is as before. Where the stream that reads the body has no room for a read,
//!   it drops it without a word (dom/streams_readable.zig `putInQueue`), put()'s as any other: so put() is held against `arrayBuffer()` of the same response.
const std = @import("std");
const loop_settle = @import("loop_settle.zig");
const runtime = @import("runtime");
const Browser = @import("browser").Browser;

const testing = std.testing;
const page_url = "https://put.test/page.html";

/// A realm's allocator, whose allocation number `left` fails while it is on. What is made meanwhile keeps a copy of it, and frees its memory by that: so this
/// is there until the Browser has gone.
const FailAt = struct {
    saved: std.mem.Allocator = testing.allocator,
    left: usize = 0,
    on: bool = false,
    failed: bool = false,

    fn start(self: *FailAt, realm: runtime.Context, left: usize) void {
        self.* = .{ .saved = realm.allocator, .left = left, .on = true };
        realm.allocator = .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn end(self: *FailAt, realm: runtime.Context) void {
        realm.allocator = self.saved;
        self.on = false;
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *FailAt = @ptrCast(@alignCast(context));
        if (self.on and !self.failed) {
            if (self.left == 0) {
                self.failed = true;
                return null;
            }
            self.left -= 1;
        }
        return self.saved.rawAlloc(len, alignment, ra);
    }

    fn resize(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) bool {
        const self: *FailAt = @ptrCast(@alignCast(context));
        return self.saved.rawResize(memory, alignment, new_len, ra);
    }

    fn remap(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) ?[*]u8 {
        const self: *FailAt = @ptrCast(@alignCast(context));
        return self.saved.rawRemap(memory, alignment, new_len, ra);
    }

    fn free(context: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const self: *FailAt = @ptrCast(@alignCast(context));
        self.saved.rawFree(memory, alignment, ra);
    }
};

/// What `answer` is once the event loop has nothing left to do. OWNED.
fn answerOf(browser: *Browser) ![]u8 {
    try loop_settle.settle(browser);
    const page = browser.current_context orelse return error.NoPage;
    return page.evaluateScriptToString("answer", testing.allocator);
}

/// How often a page was told that it failed, and how often it heard nothing at all.
const Heard = struct { refused: usize = 0, nothing: usize = 0 };

/// `call`, an expression that gives a promise, again and again, each time with the next one of the allocations that it makes failing, until none is left.
fn eachFailing(browser: *Browser, fail: *FailAt, comptime call: []const u8) !Heard {
    const page = browser.current_context orelse return error.NoPage;
    const realm = browser.getRealm() orelse return error.NoRealm;
    var heard: Heard = .{};
    for (0..500) |n| {
        errdefer std.debug.print("{s}: the allocation that failed was number {d}\n", .{ call, n });
        try page.runScript("globalThis.answer = 'not run'; globalThis.go = () => { answer = 'nothing'; try { " ++ call ++ ".then(() => { answer = 'done'; }, () => { answer = 'refused'; }); } catch { answer = 'refused'; } };");
        fail.start(realm, n);
        page.runScript("go();") catch {};
        fail.end(realm);
        const answer = try answerOf(browser);
        defer testing.allocator.free(answer);
        if (std.mem.eql(u8, answer, "refused")) heard.refused += 1;
        if (std.mem.eql(u8, answer, "nothing")) heard.nothing += 1;
        if (fail.failed) continue;
        try testing.expectEqualStrings("done", answer);
        return heard;
    }
    return error.NoEnd;
}

test "bst598 cache put: whatever has no memory, each record is freed once and the page hears of it" {
    var fail: FailAt = .{};
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body>", .{ .base_url = page_url });
    try page.runScript("globalThis.answer = 'nothing'; caches.open('a').then(async c => { globalThis.cache = c; await c.put('/x', new Response('before')); answer = 'open'; }, e => { answer = 'no cache: ' + e; });");
    const open = try answerOf(browser);
    defer testing.allocator.free(open);
    try testing.expectEqualStrings("open", open);

    const put = try eachFailing(browser, &fail, "cache.put('/x', new Response('after'))");
    // (put() has looked at the body before it reads it, which makes its stream.)
    const read = try eachFailing(browser, &fail, "((r) => { r.body; return r.arrayBuffer(); })(new Response('after'))");
    errdefer std.debug.print("put() was refused {d} times and silent {d}, arrayBuffer() {d} and {d}\n", .{ put.refused, put.nothing, read.refused, read.nothing });
    // The records, the operation, its slots and the read of the body.
    try testing.expect(put.refused >= 5);
    try testing.expect(put.nothing <= read.nothing);
    try page.runScript("answer = 'nothing'; cache.match('/x').then(r => r.text()).then(t => { answer = t; });");
    const kept = try answerOf(browser);
    defer testing.allocator.free(kept);
    try testing.expectEqualStrings("after", kept);
}
