//! The room that IndexedDB takes on the disk is what the pages store, not what they have ever written (GitHub #1902). A commit goes to the
//! store's write-ahead log first, which is copied into the store and begun again - once no transaction reads from it. One always did: the
//! committing one, whose view of the store lasted until its commit was written. So the log had everything that was ever written, after the
//! page, the browser and the next start as well: a page that queues what it sends had 260 MB after sixty times 4 MB, and stored nothing.
//!
//! Chrome 160 has 7 MB after the same page, Firefox 162 37 MB, WebKit 27.2 4 MB (evidence/hunt/overwrite.py and overwrite-pw.mjs).

const std = @import("std");
const testing = std.testing;
const give_up = @import("give_up");
const platform = @import("platform");
const events = @import("page_events.zig");
const Tab = @import("cmds1_tabs.zig").Tab;

const mb = 1 << 20;
/// What the pages here write, a block and its end each time, one after the other. Each of the two is on the disk for good before the next one, as a
/// person's own profile has it, and waits there behind everybody else's writes: so they are few, and large (GitHub #2229).
const rounds = 10;
const block_mb = 4;
/// What a log may hold: what is copied at a time (kit/sqlite `log_limit`, 8 MB), and a transaction beside it.
const most = (8 + 2 * block_mb) * mb;
comptime {
    // What was ever written is far more than that.
    std.debug.assert(rounds * block_mb * mb >= 2 * most);
}

const pages = [_]events.Page{.{
    "/page",
    \\<!doctype html><title>page</title><script>
    \\const opened = new Promise(done => { const q = indexedDB.open('d'); q.onupgradeneeded = () => { q.result.createObjectStore('queue'); q.result.createObjectStore('kept'); }; q.onsuccess = () => done(q.result); });
    \\const block = new Uint8Array(4 << 20); for (let i = 0; i < 64; i++) crypto.getRandomValues(block.subarray(i << 16, (i + 1) << 16));
    \\const run = async (store, act) => { const t = (await opened).transaction(store, 'readwrite'); act(t.objectStore(store)); return new Promise((done, fail) => { t.oncomplete = done; t.onabort = () => fail(t.error); }); };
    \\const queue = async (times, store = 'queue') => { for (let i = 0; i < times; i++) { await run(store, s => s.put(block, i)); await run(store, s => s.delete(i)); } return 'done'; };
    \\// Transactions of another store that read without an end, two of them at least at every moment.
    \\let reads = 0, reading = true;
    \\const reader = async () => { const db = await opened; while (reading) await new Promise(done => { const t = db.transaction('kept'), s = t.objectStore('kept'); let left = 50; const more = () => { reads++; if (left-- && reading) s.get(1).onsuccess = more; }; more(); t.oncomplete = done; }); };
    \\const kept = async () => { const t = (await opened).transaction(['queue', 'kept']); const all = await Promise.all(['queue', 'kept'].map(n => new Promise(done => { const r = t.objectStore(n).count(); r.onsuccess = () => done(r.result); }))); return all.join(' '); };
    \\</script>
    ,
    "",
}};

/// The profile directory of one test.
const Profile = struct {
    tmp: testing.TmpDir,
    path: []u8,

    fn make() !Profile {
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        const base = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
        defer testing.allocator.free(base);
        return .{ .tmp = tmp, .path = try std.fs.path.join(testing.allocator, &.{ base, "profile" }) };
    }

    fn remove(self: *Profile) void {
        testing.allocator.free(self.path);
        self.tmp.cleanup();
    }

    /// How large the file of IndexedDB's store that ends in `end` is; 0 where there is none.
    fn size(self: *const Profile, comptime end: []const u8) !u64 {
        const path = try std.fs.path.join(testing.allocator, &.{ self.path, "stores", std.fmt.comptimePrint("{x}", .{"indexeddb"}) ++ ".sqlite" ++ end });
        defer testing.allocator.free(path);
        const stat = std.Io.Dir.cwd().statFile(testing.io, path, .{}) catch |err| return if (err == error.FileNotFound) 0 else err;
        return stat.size;
    }

    /// The log is no larger than it has to be, by the time that a test waits.
    fn expectSmall(self: *const Profile) !void {
        const waiting: give_up.Deadline = .default();
        while (try self.size("-wal") > most) waiting.check("a small log") catch |err| {
            std.debug.print("the log has {d} MB, the store {d} MB\n", .{ try self.size("-wal") / mb, try self.size("") / mb });
            return err;
        };
    }

    /// A Browser of its own on it, with its page.
    fn start(self: *const Profile, fx: *events.Fixture) !Tab {
        fx.* = .{ .shares = false };
        try fx.start(.{ .profile_dir = self.path }, &pages);
        errdefer fx.stop();
        const page: Tab = .first(fx);
        try page.go("/page");
        return page;
    }
};

test "what a page writes to IndexedDB and deletes again takes no room, one transaction after another" {
    var profile = try Profile.make();
    defer profile.remove();
    {
        var fx: events.Fixture = undefined;
        const page = try profile.start(&fx);
        defer fx.stop();
        try page.expect("done", try page.format("queue({d})", .{rounds}));
        try profile.expectSmall();
        try page.expect("0 0", "kept()");
    }
    try profile.expectSmall();
}

test "it takes no room either while transactions of other stores read all the time" {
    var profile = try Profile.make();
    defer profile.remove();
    var fx: events.Fixture = undefined;
    const page = try profile.start(&fx);
    defer fx.stop();
    try page.expect("done", "run('kept', s => s.put('what is read', 1)).then(() => { for (let i = 0; i < 3; i++) reader(); return 'done' })");
    try page.expect("done", try page.format("queue({d})", .{rounds}));
    try profile.expectSmall();
    // They read what they read before, to the end.
    try page.expect("true", "(async () => { const before = reads; while (reads < before + 200) await new Promise(r => setTimeout(r)); reading = false; return reads > before })()");
    try page.expect("0 1", "kept()");
}

/// What this file writes in a store of IndexedDB's itself: under a key that no database has.
const key = "\xffcmds1";

fn write(store: *platform.Store, value: ?[]const u8) !void {
    const writer = try platform.beginTransaction(store, .write);
    errdefer platform.abortTransaction(writer);
    if (value) |bytes| try platform.storePut(writer, .from(key), .from(bytes)) else try platform.storeDelete(writer, .from(key));
    try platform.commitTransaction(writer);
}

fn ignoreEvent(context: ?*anyopaque, event: *const platform.PlatformEvent) callconv(.c) void {
    _ = .{ context, event };
}

/// The stores of the profile at `path`, with no Browser on it.
fn openProfile(path: []const u8) !*platform.BrowserPlatform {
    return platform.createBrowserPlatform(testing.allocator, &.{ .profile_dir = .from(path) }, .{ .context = null, .post = ignoreEvent });
}

test "a log that is large already, as another version left it, is emptied as the browser starts" {
    var profile = try Profile.make();
    defer profile.remove();
    const before = try std.fmt.allocPrint(testing.allocator, "{s}/before", .{std.fs.path.dirname(profile.path).?});
    defer testing.allocator.free(before);
    {
        const browser = try openProfile(before);
        defer platform.destroyBrowserPlatform(browser);
        const store = try platform.openStore(browser, .from("indexeddb"), .{});
        defer platform.closeStore(store);
        // Nothing of the log can be begun again before this one ends.
        const reader = try platform.beginTransaction(store, .read);
        defer platform.abortTransaction(reader);
        try testing.expectEqual(null, try platform.storeGet(reader, testing.allocator, .from(key)));
        const block = try testing.allocator.alloc(u8, block_mb * mb);
        defer testing.allocator.free(block);
        @memset(block, 'x');
        for (0..rounds) |_| {
            try write(store, block);
            try write(store, null);
        }
        try write(store, "it stays");
        // As the disk has it at this moment, which is how a browser leaves it that is ended by force.
        try profile.tmp.dir.createDirPath(testing.io, "profile/stores");
        inline for (.{ "", "-wal" }) |end| {
            const file = "/stores/" ++ std.fmt.comptimePrint("{x}", .{"indexeddb"}) ++ ".sqlite" ++ end;
            try profile.tmp.dir.copyFile("before" ++ file, profile.tmp.dir, "profile" ++ file, testing.io, .{});
        }
    }
    try testing.expect(try profile.size("-wal") > most);
    {
        const host = try @import("browser").BrowserHost.start(testing.allocator, .{ .profile_dir = profile.path });
        defer host.stop();
        try profile.expectSmall();
    }
    // It lost its room, and nothing that was committed.
    const browser = try openProfile(profile.path);
    defer platform.destroyBrowserPlatform(browser);
    const store = try platform.openStore(browser, .from("indexeddb"), .{});
    defer platform.closeStore(store);
    const reader = try platform.beginTransaction(store, .read);
    defer platform.abortTransaction(reader);
    const kept = (try platform.storeGet(reader, testing.allocator, .from(key))).?;
    defer testing.allocator.free(kept);
    try testing.expectEqualStrings("it stays", kept);
}
