//! What a site takes of a profile directory, and that it is to be kept, is there when the next Browser begins (GitHub #1565): an estimate
//! counts what an earlier one wrote, and a site that asked for its storage to be kept, with leave, does not ask again.

const std = @import("std");
const testing = std.testing;
const Browser = @import("browser").Browser;
const permissions = @import("permissions");
const profile_page = @import("profile_page.zig");

fn openPage(profile: []const u8) !*Browser {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .profile_dir = profile });
    errdefer browser.deinit();
    const ctx = browser.current_context orelse return error.NoContext;
    try ctx.loadHTML("<!DOCTYPE html><title>estimate</title>", .{ .base_url = "https://example.test/" });
    return browser;
}

/// Expects what `body`, an async function in the page, comes to.
fn expectInPage(browser: *Browser, comptime body: []const u8, want: []const u8) !void {
    const ctx = browser.current_context orelse return error.NoContext;
    const launch = "globalThis.answer = 'pending'; (async () => {" ++ body ++ "})().then(r => { answer = String(r); }, e => { answer = 'threw:' + e; }); 'ok'";
    testing.allocator.free(try ctx.evaluateScriptToString(launch, testing.allocator));
    const answer = try profile_page.awaitAnswer(browser);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(want, answer);
}

test "an estimate counts what an earlier Browser on the profile wrote, and its storage is kept still" {
    const Run = struct {
        failure: ?anyerror = null,

        fn thread(self: *@This()) void {
            steps() catch |err| {
                if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
                self.failure = err;
            };
        }

        fn steps() !void {
            var tmp = testing.tmpDir(.{});
            defer tmp.cleanup();
            const base = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
            defer testing.allocator.free(base);
            const profile = try std.fs.path.join(testing.allocator, &.{ base, "profile" });
            defer testing.allocator.free(profile);
            const details = "const e = await navigator.storage.estimate(); return `${Object.keys(e.usageDetails).sort()} ${e.usage > 300000 && e.usage < 303000} ${await navigator.storage.persisted()}`;";
            {
                const first = try openPage(profile);
                defer first.deinit();
                const changed = try (try first.scope.of(permissions.BrowserStore)).set("https://example.test", .simple(.persistent_storage), .granted);
                changed.release();
                try expectInPage(first,
                    \\localStorage.k = 'v'.repeat(100000);
                    \\await new Promise((done, failed) => { const r = indexedDB.open('d', 1); r.onerror = failed; r.onupgradeneeded = () => r.result.createObjectStore('s').put(new Uint8Array(100000), 1); r.onsuccess = () => { r.result.close(); done() } });
                    \\await (await caches.open('c')).put('/x', new Response('y'.repeat(100000)));
                    \\return `${await navigator.storage.persisted()} ${await navigator.storage.persist()}`;
                , "false true");
                try expectInPage(first, details, "caches,indexedDB,localStorage true true");
            }
            const second = try openPage(profile);
            defer second.deinit();
            try expectInPage(second, details, "caches,indexedDB,localStorage true true");
        }
    };
    var run: Run = .{};
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&run});
    thread.join();
    if (run.failure) |err| return err;
}
