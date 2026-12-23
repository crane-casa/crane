//! How many levels deep a page's event listener or event handler that sends its
//! own event again goes, before V8 refuses the next call (GitHub #911).
//!
//! V8 lets a thread's stack grow by 984 KB, and each level is one trip through
//! the event dispatch and back into script. The call into V8 is in line in the
//! source from the dispatch on (GitHub #650), so a function that holds a copy of
//! it for each kind of handler has them all in its frame, and a page pays for
//! the ones that it does not use: an event handler went 57 levels deep in a
//! release where it had gone 86, and a Debug program could not nest
//! history.replaceState() in `navigate` handlers 16 deep.
//!
//! The floors are for a Debug build, whose frames are several times a release's,
//! and are half of what was counted on Linux: they are here to tell of the next
//! copy.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const browser_mod = @import("browser");

const Case = struct { name: []const u8, script: []const u8, floor: u32 };
const cases = [_]Case{
    .{ .name = "an event listener", .floor = 16, .script = "{ const b = document.createElement('b'); const go = () => b.dispatchEvent(new Event('x')); b.addEventListener('x', () => { levels++; go(); }); go(); }" },
    .{ .name = "an event handler", .floor = 16, .script = "{ const b = document.createElement('b'); const go = () => b.dispatchEvent(new Event('click')); b.onclick = () => { levels++; go(); }; go(); }" },
};

fn count(failure: *?anyerror) void {
    run() catch |err| {
        failure.* = err;
    };
}

fn run() !void {
    const browser = try browser_mod.Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const page = browser.current_context orelse return error.NoPage;
    var low = false;
    for (cases) |case| {
        // The deepest call is refused with a RangeError, which nobody hears:
        // no listener for its report can run there either.
        try page.runScript("globalThis.levels = 0;");
        try page.runScript(case.script);
        const levels_text = try page.evaluateScriptToString("String(levels)", testing.allocator);
        defer testing.allocator.free(levels_text);
        const levels = try std.fmt.parseInt(u32, levels_text, 10);
        if (levels >= case.floor) continue;
        std.debug.print("{s} that sends its own event goes {d} levels deep, and not {d}\n", .{ case.name, levels, case.floor });
        low = true;
    }
    if (low) return error.NestsLessDeep;
}

test "#911: an event listener and an event handler that send their own event again go as deep as one copy of the call into script lets them" {
    // ThreadSanitizer's frames are larger still, and nothing here is between threads.
    if (builtin.sanitize_thread) return error.SkipZigTest;
    var failure: ?anyerror = null;
    const thread = try std.Thread.spawn(.{}, count, .{&failure});
    thread.join();
    if (failure) |err| return err;
}
