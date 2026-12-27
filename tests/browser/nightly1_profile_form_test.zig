//! A profile directory says in what form it is, and which Crane used it last
//! (GitHub #1699). A Crane that does not know the form changes nothing in it and
//! does not start on it: it would take a newer Crane's cookies for damaged ones and
//! delete them, and open its databases empty.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const Profile = browser_mod.Profile;
const capi = browser_mod.capi;
const awaitAnswer = @import("profile_page.zig").awaitAnswer;

const said = "profile/CRANE_VERSION";

const Directory = struct {
    tmp: testing.TmpDir,
    path: [:0]u8,

    fn init() !Directory {
        var tmp = testing.tmpDir(.{ .iterate = true });
        errdefer tmp.cleanup();
        const base = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
        defer testing.allocator.free(base);
        return .{ .tmp = tmp, .path = try std.fmt.allocPrintSentinel(testing.allocator, "{s}/profile", .{base}, 0) };
    }

    fn deinit(self: *Directory) void {
        testing.allocator.free(self.path);
        self.tmp.cleanup();
    }

    fn open(self: *const Directory) !*Browser {
        return Browser.init(testing.allocator, .{ .snapshot_path = "", .profile_dir = self.path });
    }

    /// No Browser starts on it, by whichever way.
    fn expectRefused(self: *const Directory) !void {
        if (self.open()) |browser| {
            browser.deinit();
            return error.BrowserStarted;
        } else |err| try testing.expectEqual(error.ProfileTooNew, err);
        if (Profile.create(testing.allocator, .{ .profile_dir = self.path })) |profile| {
            profile.release();
            return error.ProfileMade;
        } else |err| try testing.expectEqual(error.ProfileTooNew, err);
        var handle: ?*capi.Handle = null;
        const options: capi.BrowserOptions = .{ .struct_size = @sizeOf(capi.BrowserOptions), .profile_dir = self.path.ptr };
        try testing.expectEqual(capi.Status.ok, capi.crane_process_init(null));
        // CRANE_ERR_PROFILE_TOO_NEW.
        try testing.expectEqual(14, @backingInt(capi.crane_browser_create(&options, &handle)));
        try testing.expect(handle == null);
    }

    fn says(self: *const Directory, text: []const u8) !void {
        try self.tmp.dir.writeFile(testing.io, .{ .sub_path = said, .data = text });
    }

    /// Its form is 1, and this Crane used it last.
    fn expectOurs(self: *const Directory) !void {
        const text = try self.tmp.dir.readFileAlloc(testing.io, said, testing.allocator, .limited(4096));
        defer testing.allocator.free(text);
        errdefer std.debug.print("it says: {s}\n", .{text});
        var lines = std.mem.splitScalar(u8, text, '\n');
        try testing.expectEqualStrings("1", lines.first());
        const version = lines.next() orelse return error.NoVersion;
        try testing.expectEqual(2, std.mem.count(u8, version, "."));
        try testing.expect(!std.mem.eql(u8, version, "0.0.7"));
    }

    /// Every file of the directory with what is in it.
    fn contents(self: *const Directory, arena: std.mem.Allocator) !std.StringArrayHashMapUnmanaged([]const u8) {
        var all: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
        var walker = try self.tmp.dir.walk(arena);
        defer walker.deinit();
        while (try walker.next(testing.io)) |entry| if (entry.kind == .file)
            try all.put(arena, try arena.dupe(u8, entry.path), try self.tmp.dir.readFileAlloc(testing.io, entry.path, arena, .limited(64 << 20)));
        return all;
    }
};

fn evaluate(browser: *Browser, script: []const u8) !void {
    const ctx = browser.current_context orelse return error.NoContext;
    testing.allocator.free(try ctx.evaluateScriptToString(script, testing.allocator));
}

/// What a page keeps, and what it finds of it.
fn page(browser: *Browser, script: []const u8, expected: []const u8) !void {
    const ctx = browser.current_context orelse return error.NoContext;
    try ctx.loadHTML("<!doctype html><title>profile</title>", .{ .base_url = "https://example.test/" });
    try evaluate(browser,
        \\globalThis.answer = 'pending';
        \\globalThis.database = () => new Promise((yes, no) => {
        \\  const r = indexedDB.open('books', 1);
        \\  r.onupgradeneeded = () => r.result.createObjectStore('s');
        \\  r.onsuccess = () => yes(r.result); r.onerror = () => no(r.error);
        \\});
        \\globalThis.answers = work => work().then(a => { answer = String(a); }, e => { answer = 'failed: ' + e; });
    );
    try evaluate(browser, script);
    const answer = try awaitAnswer(browser);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(expected, answer);
}

const keeps =
    \\answers(async () => {
    \\  document.cookie = 'login=1; max-age=86400'; localStorage.setItem('cart', 'book');
    \\  const db = await database();
    \\  await new Promise((yes, no) => { const t = db.transaction('s', 'readwrite'); t.objectStore('s').put('kept', 1); t.oncomplete = yes; t.onabort = () => no(t.error); });
    \\  db.close(); return 'kept';
    \\});
;
const finds =
    \\answers(async () => {
    \\  const db = await database();
    \\  const value = await new Promise((yes, no) => { const r = db.transaction('s').objectStore('s').get(1); r.onsuccess = () => yes(r.result); r.onerror = () => no(r.error); });
    \\  db.close(); return [document.cookie, localStorage.getItem('cart'), value].join(' ');
    \\});
;

fn onThread(comptime case: fn () anyerror!void) !void {
    const Run = struct {
        failure: ?anyerror = null,
        fn thread(self: *@This()) void {
            case() catch |err| {
                self.failure = err;
            };
        }
    };
    var run: Run = .{};
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&run});
    thread.join();
    if (run.failure) |err| return err;
}

fn aProfileSaysItsForm() !void {
    var directory = try Directory.init();
    defer directory.deinit();
    {
        const first = try directory.open();
        defer first.deinit();
        try page(first, keeps, "kept");
        try directory.expectOurs();
    }
    // As 0.1.0 leaves one, and as a power loss can leave the file when it was just
    // written: with nothing in it, or zeros.
    try directory.tmp.dir.deleteFile(testing.io, said);
    for ([_]?[]const u8{ null, "", &@as([40]u8, @splat(0)) }) |text| {
        errdefer std.debug.print("a profile that says {any}\n", .{text});
        if (text) |bytes| try directory.says(bytes);
        const second = try directory.open();
        defer second.deinit();
        try page(second, finds, "login=1 book kept");
        try directory.expectOurs();
    }
    // Another Crane of the same form used it.
    try directory.says("1\n0.0.7\nWhat a reader is told.\n");
    const third = try Profile.create(testing.allocator, .{ .profile_dir = directory.path });
    defer third.release();
    try directory.expectOurs();
}

test "a profile says its form and the Crane that used it last, and one that says nothing, as 0.1.0's, is opened as before" {
    try onThread(aProfileSaysItsForm);
}

fn aNewerFormIsLeftAlone() !void {
    var directory = try Directory.init();
    defer directory.deinit();
    {
        const first = try directory.open();
        defer first.deinit();
        try page(first, keeps, "kept");
    }

    // A higher number, and what only a newer Crane can have written there.
    for ([_][]const u8{ "2\n9.8.7\nWhat a reader is told.\n", "2", "4000000000\n", "form 2\n9.8.7\n", "-1\n" }) |text| {
        errdefer std.debug.print("a profile that says \"{s}\"\n", .{text});
        try directory.says(text);
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const before = try directory.contents(arena.allocator());
        try testing.expect(before.count() >= 5);
        try directory.expectRefused();
        const after = try directory.contents(arena.allocator());
        try testing.expectEqual(before.count(), after.count());
        for (before.keys(), before.values()) |path, bytes| {
            errdefer std.debug.print("{s} changed\n", .{path});
            try testing.expect(std.mem.eql(u8, bytes, after.get(path) orelse return error.Gone));
        }
    }

    // The directory is free, and all that was kept is there.
    try directory.says("1");
    const last = try directory.open();
    defer last.deinit();
    try page(last, finds, "login=1 book kept");
}

test "a profile of a form that this Crane does not know is refused, and nothing in it changes" {
    try onThread(aNewerFormIsLeftAlone);
}
