//! A transaction that commit() was called on is in the profile directory when its Browser ends right behind the call, however it ends (GitHub
//! #1471): taken apart (`deinit`), left as it stands by a program that goes (`leave`), or with its agent killed first, as a daemon does that
//! is told to stop (BrowserHost.endPages). None of the page's tasks runs any more then, so what it changed is the store's from the call on.
const std = @import("std");
const testing = std.testing;
const Browser = @import("browser").Browser;
const storage = @import("storage");
const profile_page = @import("profile_page.zig");

const page_url = "https://example.test/";
const End = enum { deinit, leave, killed_and_leave, killed_and_deinit };

fn openPage(profile: []const u8) !*Browser {
    // Of no Profile: a Browser that leaves takes nothing of one apart that it is the last holder of.
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .profile_dir = profile, .own_profile = false });
    errdefer browser.deinit();
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><title>t</title>", .{ .base_url = page_url });
    return browser;
}

fn expectScript(browser: *Browser, script: []const u8, want: []const u8) !void {
    const page = browser.current_context orelse return error.NoPage;
    const got = try page.evaluateScriptToString(script, testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

fn expectAnswer(browser: *Browser, comptime body: []const u8, want: []const u8) !void {
    try expectScript(browser, "globalThis.answer = 'pending'; (async () => { const settled = r => new Promise((done, fail) => { r.onsuccess = () => done(r.result); r.onerror = () => fail(r.error); });" ++ body ++ "})().then(r => { answer = String(r); }, e => { answer = 'threw ' + e; }); 'asked'", "asked");
    const got = try profile_page.awaitAnswer(browser);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

/// The directory `name` in `tmp`, and a second one that `copy` makes of it as it is on the disk now.
const Directories = struct {
    tmp: std.testing.TmpDir,
    first: []u8,
    second: []u8,

    fn make() !Directories {
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        const base = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
        defer testing.allocator.free(base);
        const first = try std.fs.path.join(testing.allocator, &.{ base, "profile" });
        errdefer testing.allocator.free(first);
        return .{ .tmp = tmp, .first = first, .second = try std.fs.path.join(testing.allocator, &.{ base, "copy" }) };
    }

    fn remove(self: *Directories) void {
        testing.allocator.free(self.first);
        testing.allocator.free(self.second);
        self.tmp.cleanup();
    }

    fn copy(self: *Directories) !void {
        const io = testing.io;
        var from = try self.tmp.dir.openDir(io, "profile", .{ .iterate = true });
        defer from.close(io);
        try self.tmp.dir.createDirPath(io, "copy");
        var to = try self.tmp.dir.openDir(io, "copy", .{});
        defer to.close(io);
        var walker = try from.walk(testing.allocator);
        defer walker.deinit();
        while (try walker.next(io)) |entry| switch (entry.kind) {
            .directory => try to.createDirPath(io, entry.path),
            .file => try from.copyFile(entry.path, to, entry.path, io, .{}),
            else => {},
        };
    }
};

/// A job that holds the Browser's storage sequence for a while: what is on its way to the disk is still on its way as the Browser ends.
const Held = struct {
    job: storage.sequence.Job = .{ .run = run, .drop = drop },
    gate: storage.sequence.Done = .{},

    fn run(job: *storage.sequence.Job) void {
        const self: *Held = @fieldParentPtr("job", job);
        self.gate.wait();
    }

    fn drop(_: *storage.sequence.Job) void {}

    fn letGo(self: *Held) void {
        std.Io.sleep(testing.io, .fromMilliseconds(100), .awake) catch {};
        self.gate.set();
    }
};

fn endsBehind(end: End, script: []const u8, want: []const u8) !void {
    var directories = try Directories.make();
    defer directories.remove();
    var held: Held = .{};
    {
        const browser = try openPage(directories.first);
        defer browser.deinit();
        try expectAnswer(browser,
            \\const q = indexedDB.open('db', 1);
            \\q.onupgradeneeded = () => { q.result.createObjectStore('s').createIndex('i', 'x'); };
            \\globalThis.db = await settled(q); return 'made';
        , "made");
        browser.scope.existing(storage.StorageSequence).?.post(&held.job);
        const letting_go = try std.Thread.spawn(.{}, Held.letGo, .{&held});
        defer letting_go.join();
        try expectScript(browser, script, "asked");
        switch (end) {
            .deinit => {},
            .leave => browser.leave(),
            .killed_and_leave, .killed_and_deinit => {
                browser.agent_host.killed.store(true, .release);
                if (end == .killed_and_leave) browser.leave();
            },
        }
        // What a program's next run would find, while the Browser that left still stands.
        if (end == .leave or end == .killed_and_leave) try directories.copy();
    }
    const next = try openPage(if (end == .leave or end == .killed_and_leave) directories.second else directories.first);
    defer next.deinit();
    try expectAnswer(next,
        \\const db = await settled(indexedDB.open('db')), t = db.transaction('s'), s = t.objectStore('s');
        \\const said = [await settled(s.count()), await settled(s.index('i').count())].join(' '); db.close(); return said;
    , want);
}

/// Each Browser on a thread of its own, as the directory's other tests have theirs.
fn onThread(end: End, script: []const u8, want: []const u8) !void {
    const Run = struct {
        end: End,
        script: []const u8,
        want: []const u8,
        failure: ?anyerror = null,

        fn thread(self: *@This()) void {
            endsBehind(self.end, self.script, self.want) catch |err| {
                self.failure = err;
            };
        }
    };
    var run: Run = .{ .end = end, .script = script, .want = want };
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&run});
    thread.join();
    if (run.failure) |err| {
        std.debug.print("{t}\n", .{end});
        return err;
    }
}

const begin = "const t = db.transaction('s', 'readwrite'), s = t.objectStore('s'); s.put({ x: 1 }, 1); s.put({ x: 2 }, 2);";

test "what a transaction changed is in the profile directory when its Browser ends right behind commit()" {
    for ([_]End{ .deinit, .leave, .killed_and_leave, .killed_and_deinit }) |end| try onThread(end, begin ++ "t.commit(); 'asked'", "2 2");
}

test "a transaction that was not committed leaves nothing in the profile directory when its Browser ends" {
    for ([_]End{ .deinit, .leave, .killed_and_leave }) |end| try onThread(end, begin ++ "'asked'", "0 0");
}
