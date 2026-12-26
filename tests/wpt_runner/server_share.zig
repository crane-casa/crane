//! Only a few files at once have the test server hand messages about (GitHub #1580).
//!
//! WPT's dispatcher (tests/wpt/common/dispatcher/) takes messages from page to page through the server: a page that waits for one asks
//! `dispatcher.py` for it, is told "not ready", and asks again 10 to 100 ms later. The server is one Python process for each port, and one
//! such answer costs it about a millisecond of processor time, whatever processors the host has: it gives 250 to 1,400 of them in a second,
//! to all the tests of the host together. One test asks 240 times, and 60 of these requests wait for the one before (the nine pages of
//! html/browsers/windows/browsing-context-names/duplicate-name-order.html).
//!
//! 224 files of the list do it, and they stand together: of 32 files in a row in html/cross-origin-opener-policy/ all 32. Runners that take
//! their files from one queue (work_queue.zig) come there together, up to 32 of them, and an A/B has two such runs on one server. Past what
//! the server gives, everybody waits longer for each answer: 255 ms instead of 3, and a test that needs 60 of them one after the other was
//! not done in its 10 seconds. Nothing was lost on the way: every request had its answer, too late. It is no matter of the browser: Chrome
//! 160, Firefox 162 and WebKit 27.2 ask as often, 15 to 21 times a second for a page, and Chrome, in the same place, waited as long.
//!
//! wptrunner gives all files of a directory to one process where it is told to (`--run-by-dir`, testloader.py PathGroupedSource). Here a
//! runner takes one of a few places before it runs such a file, and gives it back after its last run; every other file goes on meanwhile. A
//! place is a lock file in the host's temporary directory, so that all runs on a host share them, as they share the server, and one that a
//! runner died with is free again (flock(2), as file_lock.zig's).
//!
//! This is no repair of the server, which would give more than twice as much if it compiled `dispatcher.py` once and not for each request, and
//! sent the headers of an answer in one piece and not in 34. WPT has both proposed. When we take a WPT in that has them, the places go
//! ([ruling cmds1-32]).

const std = @import("std");
const clock = @import("clock");

/// How many files at once, unless a run says another number (`--server-places=N`; 0: as many as there are). With 12 the whole list on 32
/// runners takes 1.9 percent longer than without places, with the same results, and that test 3.4 s at the most beside 31 others of its kind.
pub const places: u32 = 12;

/// Whether the pages of a test whose file is `source` send messages by the server: the file names the script itself, or the helper that is
/// built on it, in every one of the list's but one (which names a page that does).
pub fn sendsByServer(source: []const u8) bool {
    return std.mem.indexOf(u8, source, "/dispatcher.js") != null or std.mem.indexOf(u8, source, "remote-context-helper.js") != null;
}

pub const Place = struct {
    file: std.Io.File,
    /// How long `take` waited, in milliseconds.
    waited_ms: u64,

    pub const Options = struct {
        /// Goes on without a place after this long: the wait is to help, and no file is left out for it.
        bound_ms: u64,
        /// Called every `poll_ms` while waiting: a wait is progress, not a stall.
        waiting: ?Waiting = null,
    };

    pub const Waiting = struct {
        context: ?*anyopaque = null,
        beat: *const fn (context: ?*anyopaque, waited_ms: u64) void,
    };

    pub const poll_ms: u64 = 50;
    const most = 32;

    /// Takes one of the `count` places in `dir`, waiting while all are taken; null when there was none for `options.bound_ms`.
    pub fn take(io: std.Io, dir: std.Io.Dir, count: usize, options: Options) (std.Io.File.OpenError || std.Io.File.LockError)!?Place {
        var files: [most]std.Io.File = undefined;
        var opened: usize = 0;
        var taken: ?usize = null;
        defer for (files[0..opened], 0..) |file, i| if (taken != i) file.close(io);
        while (opened < @min(count, most)) : (opened += 1) {
            var name: [32]u8 = undefined;
            files[opened] = try dir.createFile(io, std.fmt.bufPrint(&name, "server-place-{d}", .{opened}) catch |err| switch (err) {
                error.NoSpaceLeft => unreachable, // 13 letters and two digits
            }, .{ .truncate = false });
        }
        var refused_at: ?i64 = null;
        while (true) {
            for (files[0..opened], 0..) |file, i| {
                if (!try file.tryLock(io, .exclusive)) continue;
                taken = i;
                return .{ .file = file, .waited_ms = if (refused_at) |at| @max(1, elapsedSince(at)) else 0 };
            }
            // Counted from the first refusal, as file_lock.zig's.
            const at = refused_at orelse clock.monotonicMillis();
            refused_at = at;
            const waited = elapsedSince(at);
            if (waited >= options.bound_ms) return null;
            if (options.waiting) |w| w.beat(w.context, waited);
            clock.sleep(poll_ms * std.time.ns_per_ms);
        }
    }

    /// Closing the descriptor gives it back.
    pub fn giveBack(self: Place, io: std.Io) void {
        self.file.close(io);
    }
};

fn elapsedSince(start_ms: i64) u64 {
    return @intCast(@max(0, clock.monotonicMillis() - start_ms));
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

test "a file whose pages send messages by the server is known by the scripts that it names" {
    for ([_][]const u8{
        "<!DOCTYPE html>\n<script src=\"/common/dispatcher/dispatcher.js\"></script>",
        "// META: script=/common/utils.js\n// META: script=/common/dispatcher/dispatcher.js\n\nconst remote = new RemoteContext(token());",
        "// META: script=/html/browsers/browsing-the-web/remote-context-helper/resources/remote-context-helper.js\n",
        "<script src=\"../resources/executor-window.js\"></script><script src='/common/dispatcher/dispatcher.js?pipe=x'></script>",
    }) |source| try testing.expect(sendsByServer(source));
    for ([_][]const u8{
        "",
        "<!DOCTYPE html>\n<title>dispatchEvent</title><script src=\"/resources/testharness.js\"></script>",
        "// META: script=/common/utils.js\nconst dispatcher = new EventTarget();",
    }) |source| try testing.expect(!sendsByServer(source));
}

test "as many files have a place as there are, and the next waits until one is given back" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    const first = (try Place.take(io, tmp.dir, 2, .{ .bound_ms = 60_000 })).?;
    const second = (try Place.take(io, tmp.dir, 2, .{ .bound_ms = 60_000 })).?;
    defer second.giveBack(io);
    try testing.expectEqual(@as(u64, 0), first.waited_ms + second.waited_ms);
    // The third: the first is given back in its fourth look, and not before it has looked.
    const Third = struct {
        first: Place,
        looks: usize = 0,
        fn beat(context: ?*anyopaque, _: u64) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            self.looks += 1;
            if (self.looks == 3) self.first.giveBack(testing.io);
        }
    };
    var third: Third = .{ .first = first };
    const place = (try Place.take(io, tmp.dir, 2, .{ .bound_ms = 60_000, .waiting = .{ .context = &third, .beat = Third.beat } })).?;
    defer place.giveBack(io);
    try testing.expectEqual(@as(usize, 3), third.looks);
    try testing.expect(place.waited_ms > 0);
}

test "a file that finds no place for as long as it may wait runs without one" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const only = (try Place.take(testing.io, tmp.dir, 1, .{ .bound_ms = 60_000 })).?;
    defer only.giveBack(testing.io);
    try testing.expect(try Place.take(testing.io, tmp.dir, 1, .{ .bound_ms = 0 }) == null);
}
