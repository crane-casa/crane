//! The files of a site in a profile directory (File System; GitHub #273): the steps of a page and of a worker run on the storage sequence, the next
//! Browser on the profile finds what was closed and nothing of what was not, and a page that ends with steps under way leaves nothing behind.

const std = @import("std");
const testing = std.testing;
const Browser = @import("browser").Browser;
const storage = @import("storage");
const profile_page = @import("profile_page.zig");

fn openPage(profile: []const u8) !*Browser {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "", .profile_dir = profile });
    errdefer browser.deinit();
    const ctx = browser.current_context orelse return error.NoContext;
    try ctx.loadHTML("<!DOCTYPE html><title>files</title>", .{ .base_url = "https://example.test/" });
    return browser;
}

fn launch(browser: *Browser, comptime body: []const u8) !void {
    const ctx = browser.current_context orelse return error.NoContext;
    const source = "globalThis.answer = 'pending'; (async () => {" ++ body ++ "})().then(r => { answer = String(r); }, e => { answer = 'threw:' + (e && e.name || e); }); 'ok'";
    testing.allocator.free(try ctx.evaluateScriptToString(source, testing.allocator));
}

/// Expects what `body`, an async function in the page, comes to.
fn expectInPage(browser: *Browser, comptime body: []const u8, want: []const u8) !void {
    try launch(browser, body);
    const answer = try profile_page.awaitAnswer(browser);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(want, answer);
}

/// A job that holds the Browser's storage sequence until its gate is set.
const Held = struct {
    job: storage.sequence.Job = .{ .run = run, .drop = drop },
    gate: storage.sequence.Done = .{},

    fn run(job: *storage.sequence.Job) void {
        const self: *Held = @fieldParentPtr("job", job);
        self.gate.wait();
    }

    fn drop(job: *storage.sequence.Job) void {
        _ = job;
    }
};

fn steps() !void {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(base);
    const profile = try std.fs.path.join(testing.allocator, &.{ base, "profile" });
    defer testing.allocator.free(profile);
    const names = "const out = []; for await (const [n, h] of await navigator.storage.getDirectory()) out.push(n + ':' + (h.kind === 'file' ? await (await h.getFile()).text() : h.kind));";
    {
        const first = try openPage(profile);
        defer first.deinit();
        try expectInPage(first,
            \\const root = await navigator.storage.getDirectory();
            \\const write = async (dir, name, data) => { const s = await (await dir.getFileHandle(name, { create: true })).createWritable(); await s.write(data); await s.close(); };
            \\await write(root, 'a', 'kept');
            \\await write(await root.getDirectoryHandle('d', { create: true }), 'b', new Blob(['in ', 'a directory']));
            \\globalThis.open = await (await root.getFileHandle('a')).createWritable({ keepExistingData: true });
            \\await open.write('lost');
        ++ names ++ "return out.join();", "a:kept,d:directory");
        // A worker's steps answer on its own loop.
        try expectInPage(first,
            \\const w = new Worker(URL.createObjectURL(new Blob([`(async () => { const d = await (await navigator.storage.getDirectory()).getDirectoryHandle('d'); const f = await (await d.getFileHandle('b')).getFile(); postMessage(await f.text()) })()`])));
            \\const said = await new Promise(done => w.onmessage = e => done(e.data)); w.terminate(); return said;
        , "in a directory");
        // The page ends with these on the way: no promise of them settles, and nothing of them stays.
        const sequence = first.scope.profile.?.existing(storage.StorageSequence) orelse return error.NoSequence;
        var held: Held = .{};
        defer held.gate.set();
        sequence.post(&held.job);
        try launch(first,
            \\const root = await navigator.storage.getDirectory();
            \\root.getFileHandle('late', { create: true }); (await root.getFileHandle('a')).createWritable();
        );
        for (0..10) |_| _ = try first.runEventLoopBlocking(5);
        const ctx = first.current_context orelse return error.NoContext;
        const answer = try ctx.evaluateScriptToString("globalThis.answer", testing.allocator);
        defer testing.allocator.free(answer);
        try testing.expectEqualStrings("pending", answer);
    }
    const second = try openPage(profile);
    defer second.deinit();
    try expectInPage(second, names ++ "return out.join();", "a:kept,d:directory,late:");
    // Nobody has anything open.
    try expectInPage(second, "const root = await navigator.storage.getDirectory(); await root.removeEntry('a'); await root.removeEntry('d', { recursive: true }); await root.removeEntry('late'); return (await navigator.storage.estimate()).usage;", "0");
}

test "what a site wrote into files is there for the next Browser on the profile, and what was not closed is not" {
    const Run = struct {
        failure: ?anyerror = null,

        fn thread(self: *@This()) void {
            steps() catch |err| {
                if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
                self.failure = err;
            };
        }
    };
    var run: Run = .{};
    const thread = try std.Thread.spawn(.{}, Run.thread, .{&run});
    thread.join();
    if (run.failure) |err| return err;
}
