//! An IndexedDB request takes as many steps with thousands in its transaction as with a few (GitHub #2001).
//!
//! The requests that wait stood in a list from whose start the next one was taken, and all behind it moved down a place: 1,438,000
//! instructions for a put() with 20,000 in one transaction, 174,000 with 1,000 (Chrome 160: 202,000 and 283,000).
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const instruction_count = @import("instruction_count");
const Browser = @import("browser").Browser;

const page_url = "https://idb.test/page.html";

fn evaluate(browser: *Browser, source: []const u8) ![]u8 {
    const page = browser.current_context orelse return error.NoPage;
    return page.evaluateScriptToString(source, testing.allocator);
}

/// `source`, a promise's, and the instructions that it takes until that has settled.
fn count(browser: *Browser, source: []const u8) !u64 {
    var counter = try instruction_count.Counter.start();
    defer counter.deinit();
    testing.allocator.free(try evaluate(browser, source));
    const waiting: give_up.Deadline = .default();
    while (waiting.on("the transaction to complete")) {
        _ = try browser.runEventLoopBlocking(5);
        const answer = try evaluate(browser, "answer");
        defer testing.allocator.free(answer);
        if (std.mem.eql(u8, answer, "done")) return counter.read();
        try testing.expectEqualStrings("pending", answer);
    }
    return error.TimedOut;
}

const opened =
    \\const settled = r => new Promise((done, fail) => { r.onsuccess = r.oncomplete = () => done(r.result); r.onerror = r.onabort = () => fail(r.error); });
    \\const asked = async work => { globalThis.answer = 'pending'; const t = db.transaction('s', 'readwrite'); work(t.objectStore('s')); await settled(t); answer = 'done'; };
    \\answer = 'pending'; const r = indexedDB.open('d', 1); r.onupgradeneeded = () => r.result.createObjectStore('s'); settled(r).then(it => { globalThis.db = it; answer = 'done'; }); 'asked'
;

test "an IndexedDB request takes as many steps, however many wait in its transaction" {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    try (browser.current_context orelse return error.NoPage).loadHTML("<!doctype html><body>", .{ .base_url = page_url });
    _ = try count(browser, opened);
    for ([_][]const u8{ "s.put(i, i)", "s.get(i)" }) |request| {
        var each: [2]u64 = undefined;
        for ([_]u64{ 500, 8_000 }, &each) |many, *instructions| {
            var buffer: [160]u8 = undefined;
            instructions.* = try count(browser, try std.fmt.bufPrint(&buffer, "asked(s => {{ for (let i = 0; i < {d}; i++) {s}; }}); 'asked'", .{ many, request })) / many;
        }
        errdefer std.debug.print("{s}: {d} instructions each of 500, {d} each of 8,000\n", .{ request, each[0], each[1] });
        try testing.expect(each[1] < each[0] * 5 / 4);
    }
}
