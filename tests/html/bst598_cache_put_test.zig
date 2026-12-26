//! Lane bst598 (GitHub #1568): cache.put() whose response cannot be read once the operation has the two records.
//!
//! put() gave the stored request and response to its operation, wrote `undefined` over its own two and went on; its `errdefer`s, which free them, stood still.
//! So an error after that freed memory that was not there: where a tab or a browser context was closed while its worker put into a cache, the reading of the
//! body failed, since the worker's agent had been told to end, and the browser ended with a segmentation fault, after 4 to 16 of them.
//!
//! - Guarded: put() with each of its allocations failing once, one after the other, the ones after it has given the records away among them: it says so to the
//!   page, frees each block once (the test's allocator checks), and the cache is as before.
const std = @import("std");
const give_up = @import("give_up");
const runtime = @import("runtime");
const Browser = @import("browser").Browser;

const testing = std.testing;
const page_url = "https://put.test/page.html";

/// `realm`'s allocator, whose allocation number `left` fails.
const FailAt = struct {
    realm: runtime.Context,
    saved: std.mem.Allocator,
    left: usize,
    failed: bool = false,

    fn start(self: *FailAt, realm: runtime.Context, left: usize) void {
        self.* = .{ .realm = realm, .saved = realm.allocator, .left = left };
        realm.allocator = .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn end(self: *FailAt) void {
        self.realm.allocator = self.saved;
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *FailAt = @ptrCast(@alignCast(context));
        if (self.left == 0 and !self.failed) {
            self.failed = true;
            return null;
        }
        self.left -|= 1;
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

/// Turns of the event loop until `answer` is another than "pending". OWNED.
fn answerOf(browser: *Browser) ![]u8 {
    const page = browser.current_context orelse return error.NoPage;
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the page's answer")) {
        const answer = try page.evaluateScriptToString("answer", testing.allocator);
        if (!std.mem.eql(u8, answer, "pending")) return answer;
        testing.allocator.free(answer);
        _ = try browser.runEventLoopBlocking(5);
    }
    return error.TimedOut;
}

test "bst598 cache put: whatever has no memory, each record is freed once and the page hears of it" {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body>", .{ .base_url = page_url });
    try page.runScript("globalThis.answer = 'pending'; caches.open('a').then(async c => { globalThis.cache = c; await c.put('/x', new Response('before')); answer = 'open'; }, e => { answer = 'no cache: ' + e; });");
    testing.allocator.free(try answerOf(browser));

    var refused: usize = 0;
    var n: usize = 0;
    // As many as put() allocates, and what the script around it does (whose own errors it hears of at once).
    while (n < 500) : (n += 1) {
        errdefer std.debug.print("the allocation that failed was number {d}\n", .{n});
        try page.runScript("answer = 'not run'; globalThis.put = () => { answer = 'pending'; try { cache.put('/x', new Response('after')).then(() => { answer = 'put'; }, e => { answer = 'refused'; }); } catch (e) { answer = 'refused'; } };");
        var fail: FailAt = undefined;
        fail.start(browser.getRealm() orelse return error.NoRealm, n);
        page.runScript("put();") catch {};
        fail.end();
        const answer = try answerOf(browser);
        defer testing.allocator.free(answer);
        if (std.mem.eql(u8, answer, "refused")) refused += 1;
        if (fail.failed) continue;
        try testing.expectEqualStrings("put", answer);
        break;
    }
    // The records, the operation, its slots and the read of the body.
    try testing.expect(refused >= 5);
    try page.runScript("answer = 'pending'; cache.match('/x').then(r => r.text()).then(t => { answer = t; });");
    const kept = try answerOf(browser);
    defer testing.allocator.free(kept);
    try testing.expectEqualStrings("after", kept);
}
