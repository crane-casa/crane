//! A page that the back/forward cache keeps, in a Browser with a profile directory (GitHub #1475). What the page committed as it was left is
//! written by the storage sequence, on its own thread: the navigation does not wait for the disk, and the page is not given up for the next
//! one, which waits for that write alone. (tests/html/cmds1_idb_kept_page_test.zig has the rest, without a directory.)
const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const Browser = @import("browser").Browser;
const storage = @import("storage");
const Site = @import("site.zig").Site;

const lib =
    \\globalThis.log = []; addEventListener('pageshow', e => log.push('shown ' + e.persisted));
    \\globalThis.settled = r => new Promise((done, fail) => { r.onsuccess = () => done(r.result); r.onerror = () => fail(r.error); });
    \\globalThis.count = async () => { const db = await settled(indexedDB.open('d')); const n = await settled(db.transaction('s').objectStore('s').count()); db.close(); return n; };
    \\globalThis.ask = promise => { globalThis.answer = 'pending'; promise.then(v => { answer = String(v); }, e => { answer = 'threw ' + e; }); return 'asked'; };
    \\'ready'
;

/// A job that holds the storage sequence up until its gate is set.
const Held = struct {
    job: storage.sequence.Job = .{ .run = run, .drop = drop },
    gate: storage.sequence.Done = .{},

    fn run(job: *storage.sequence.Job) void {
        const self: *Held = @fieldParentPtr("job", job);
        self.gate.wait();
    }

    fn drop(_: *storage.sequence.Job) void {}
};

fn says(browser: *Browser, script: []const u8, want: []const u8) !bool {
    const page = browser.current_context orelse return error.NoPage;
    const got = page.evaluateScriptToString(script, testing.allocator) catch return false;
    defer testing.allocator.free(got);
    return std.mem.eql(u8, got, want);
}

fn until(browser: *Browser, script: []const u8, want: []const u8) !void {
    const waiting: give_up.Deadline = .default();
    while (waiting.on(script)) {
        if (try says(browser, script, want)) return;
        _ = try browser.runEventLoopBlocking(5);
    }
    return error.NeverHappened;
}

fn leftWithACommit() !void {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(base);
    const profile = try std.fs.path.join(testing.allocator, &.{ base, "profile" });
    defer testing.allocator.free(profile);
    const site = try Site.start(testing.allocator);
    defer site.stop();
    const url = try site.url(testing.allocator, "/a.html");
    defer testing.allocator.free(url);
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .profile_dir = profile });
    defer browser.deinit();
    var held: Held = .{};
    // Whatever happens below: the Browser's end waits for the sequence.
    defer held.gate.set();
    try browser.navigate(url, .window);
    try until(browser, "document.title + document.readyState", "Acomplete");
    try testing.expect(try says(browser, lib, "ready"));
    try testing.expect(try says(browser, "ask((async () => { const q = indexedDB.open('d', 1); q.onupgradeneeded = () => q.result.createObjectStore('s'); globalThis.db = await settled(q); return 'open'; })())", "asked"));
    try until(browser, "answer", "open");
    browser.scope.profile.?.existing(storage.StorageSequence).?.post(&held.job);
    try testing.expect(try says(browser,
        \\log = []; addEventListener('pagehide', () => { const t = db.transaction('s', 'readwrite'), s = t.objectStore('s');
        \\  for (let i = 1; i <= 3; i++) s.put(i, i).onsuccess = () => log.push('put ' + i); t.oncomplete = () => log.push('complete'); t.commit(); }, { once: true });
        \\location.href = '/b.html'; 'left'
    , "left"));
    // The next page is there while nothing can be written, and waits for the store.
    try until(browser, "document.title + document.readyState", "Bcomplete");
    try testing.expect(try says(browser, lib, "ready"));
    try testing.expect(try says(browser, "ask(count())", "asked"));
    for (0..10) |_| _ = try browser.runEventLoopBlocking(5);
    try testing.expect(try says(browser, "answer", "pending"));
    held.gate.set();
    try until(browser, "answer", "3");
    try testing.expect(try browser.traverseHistoryByDelta(browser.current_context.?.browsing_context.?.id, -1));
    try until(browser, "globalThis.log ? log.join() : ''", "shown true,put 1,put 2,put 3,complete");
}

test "a page that is left as it commits does not wait for the disk, and is there when the user goes back" {
    // On a thread of its own, as the directory's other tests have their Browsers.
    const Run = struct {
        failure: ?anyerror = null,

        fn thread(self: *@This()) void {
            leftWithACommit() catch |err| {
                self.failure = err;
            };
        }
    };
    var run: Run = .{};
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&run});
    thread.join();
    if (run.failure) |err| return err;
}
