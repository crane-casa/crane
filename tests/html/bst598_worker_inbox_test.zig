//! Lane bst598 (GitHub #1536): a worker's inbox is there for as long as somebody holds it, whatever became of the Browser that the worker ran in.
//!
//! Others hold it on threads of their own, to tell the worker something: the thread that writes the profile's stores (a transaction was written), a broadcast
//! channel, a lock, a port. Its memory was the Browser's heap, which goes back to the system in one piece when the Browser ends.
//!
//! - Guarded: an inbox held past its Browser's end takes a post, drops it and leaks nothing; and the storage thread, held between its word to a worker and the
//!   last step of that post while the worker's Browser ends, finds the inbox there. Before the repair both met memory that was gone (SIGSEGV).
const std = @import("std");
const runtime = @import("runtime");
const dom = @import("dom");
const html = @import("html");
const browser_mod = @import("browser");
const give_up = @import("give_up");

const Browser = browser_mod.Browser;
const Profile = browser_mod.Profile;
const Signal = runtime.task_sink.Signal;
const testing = std.testing;

const page_url = "https://inbox.test/page.html";

fn start(profile: ?*Profile) !*Browser {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .profile = profile });
    errdefer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body>", .{ .base_url = page_url });
    return browser;
}

/// Runs `source`, then turns the loop until the page's `said`, which its worker's messages are added to, is `want`.
fn runUntilSaid(browser: *Browser, source: []const u8, want: []const u8) !void {
    const page = browser.current_context orelse return error.NoPage;
    try page.runScript(source);
    const waiting: give_up.Deadline = .default();
    while (waiting.on(want)) {
        const said = try page.evaluateScriptToString("said", testing.allocator);
        defer testing.allocator.free(said);
        if (std.mem.eql(u8, said, want)) return;
        _ = try browser.runEventLoopBlocking(5);
    }
    return error.TimedOut;
}

/// The inbox of the Browser's one worker. The registry's reference keeps it until the Browser ends.
fn inboxOf(browser: *Browser) !*runtime.TaskSink {
    const registry = browser.scope.existing(html.WorkerRegistry) orelse return error.NoWorker;
    std.Io.Threaded.mutexLockUncancelable(&registry.mutex);
    defer std.Io.Threaded.mutexUnlock(&registry.mutex);
    if (registry.links.items.len != 1) return error.NotOneWorker;
    return registry.links.items[0].worker_sink;
}

/// A task that counts what became of it.
const Counted = struct {
    ran: u32 = 0,
    dropped: u32 = 0,

    fn run(data: ?*anyopaque) void {
        const self: *Counted = @ptrCast(@alignCast(data.?));
        self.ran += 1;
    }

    fn drop(data: ?*anyopaque) void {
        const self: *Counted = @ptrCast(@alignCast(data.?));
        self.dropped += 1;
    }
};

test "a worker's inbox that somebody holds takes a post after the end of the worker's Browser, and drops it" {
    const browser = try start(null);
    var ended = false;
    defer if (!ended) browser.deinit();
    try runUntilSaid(browser, "globalThis.said = ''; const w = new Worker(URL.createObjectURL(new Blob(['postMessage(\"here\")']))); w.onmessage = e => { said += e.data; };", "here");
    const inbox = (try inboxOf(browser)).retain();
    defer inbox.release();

    browser.deinit();
    ended = true;

    var task: Counted = .{};
    try testing.expect(!inbox.post(.{ .run = Counted.run, .drop = Counted.drop, .data = &task, .source = .database_access }));
    try testing.expectEqual(Counted{ .ran = 0, .dropped = 1 }, task);
}

/// The thread that writes the profile's stores (storage.StorageSequence, for which this directory has no import), as the IndexedDB server names it.
const Server = std.meta.Child(std.meta.Child(@typeInfo(@TypeOf(dom.indexeddb.serverOf)).@"fn".return_type.?));
const Sequence = std.meta.Child(std.meta.Child(@FieldType(std.meta.Child(@FieldType(Server, "backing")), "sequence")));

/// The storage thread, held where its word is in the worker's inbox and its post not yet over. Any other thread's post goes on.
const StorageThreadHold = struct {
    sequence: *const Sequence,
    handed_over: Signal = .{},
    go_on: Signal = .{},

    fn call(context: *anyopaque) void {
        const self: *StorageThreadHold = @ptrCast(@alignCast(context));
        if (!self.sequence.onSequence()) return;
        self.handed_over.set();
        self.go_on.wait();
    }
};

test "the storage thread tells a worker that its transaction was written while the worker's Browser ends" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const directory = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(directory);
    // The databases, and the thread that writes them, are the Profile's: they are there when the Browser has ended.
    const profile = try Profile.create(testing.allocator, .{ .profile_dir = directory });
    defer profile.release();
    const browser = try start(profile);
    var ended = false;
    defer if (!ended) browser.deinit();
    try runUntilSaid(browser,
        \\globalThis.said = '';
        \\globalThis.w = new Worker(URL.createObjectURL(new Blob([`
        \\  const q = indexedDB.open('d');
        \\  q.onupgradeneeded = () => q.result.createObjectStore('s');
        \\  q.onsuccess = () => postMessage('open');
        \\  onmessage = () => { const t = q.result.transaction('s', 'readwrite'); t.objectStore('s').put(1, 1); t.commit(); };
        \\`])));
        \\w.onmessage = e => { said += e.data; };
    , "open");
    const sequence = profile.scope.existing(Sequence) orelse return error.NoSequence;
    // What it did for the opening is over.
    sequence.barrier();
    var hold: StorageThreadHold = .{ .sequence = sequence };
    // Never leave it held at the Profile's end, whatever fails.
    defer hold.go_on.set();
    (try inboxOf(browser)).probe.after_handoff = .{ .context = &hold, .call = StorageThreadHold.call };
    try browser.current_context.?.runScript("w.postMessage('write')");
    hold.handed_over.wait();

    // The worker's end waits for the write, which is done, and nothing waits for the word.
    browser.deinit();
    ended = true;
    hold.go_on.set();
}
