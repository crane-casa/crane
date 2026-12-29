//! A client's messages to a page have their turns among the tasks of its Browser's thread, in the order in which both came
//! (BrowserHost.postSessionMessage). Some run before their turn: with a navigation's message, which goes ahead of the thread's tasks
//! (`postSessionMessageUrgent`), or in a pause. The turn that such a one leaves is nobody's: a message that comes later would have it, ahead
//! of the tasks that came before that one, and would find a page as it was before them (GitHub #2204).

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const Browser = browser_mod.Browser;
const BrowserHost = browser_mod.BrowserHost;

/// A poisoning leak-checker (tests/AGENTS.md: never a bare std.heap.DebugAllocator).
const LeakChecked = @import("root").poisoning.DebugAllocator(.{ .thread_safe = true, .stack_trace_frames = 0 });

/// The names of what has run on the Browser's thread, in its order.
const Log = struct {
    said: std.Io.Writer,
    count: u32 = 0,
};

/// A command, or a client's message, that says its name.
const Named = struct {
    log: *Log,
    name: []const u8,

    fn run(context: ?*anyopaque, _: *Browser) void {
        const self: *const Named = @ptrCast(@alignCast(context.?));
        self.log.said.print("{s} ", .{self.name}) catch @panic("the log is full");
        self.log.count += 1;
    }

    fn drop(_: ?*anyopaque) void {
        @panic("the Browser is there");
    }
};

/// A task in which the thread stands until the test has said what comes behind it, and pauses in between, until one message has run.
const Stand = struct {
    host: *BrowserHost,
    log: *const Log,
    pauses: Pauses,
    has_begun: std.Io.Event = .unset,
    goes_on: std.Io.Event = .unset,
    has_paused: std.Io.Event = .unset,
    ends: std.Io.Event = .unset,

    const Pauses = enum { never, in_the_debugger, for_a_dialog };

    fn run(context: ?*anyopaque, _: *Browser) void {
        const self: *Stand = @ptrCast(@alignCast(context.?));
        self.has_begun.set(testing.io);
        self.goes_on.waitUncancelable(testing.io);
        switch (self.pauses) {
            .never => {},
            .in_the_debugger => self.host.pause.?.pauseUntil(.{ .context = self, .met = oneHasRun }, .debugger),
            .for_a_dialog => self.host.pause.?.pauseUntil(.{ .context = self, .met = oneHasRun }, .dialog),
        }
        self.has_paused.set(testing.io);
        self.ends.waitUncancelable(testing.io);
    }

    fn oneHasRun(context: *anyopaque) bool {
        const self: *const Stand = @ptrCast(@alignCast(context));
        return self.log.count == 1;
    }
};

fn nothing(_: ?*anyopaque, _: *Browser) void {}

/// (runtime.BrowserPause.Ready)
fn needsNothing(_: ?*anyopaque) bool {
    return true;
}

test "a message that has run ahead of its turn leaves it to none that comes later: the tasks between the two go first" {
    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const host = try BrowserHost.start(gpa.allocator(), .{});
    defer host.stop();
    for ([_]struct { Stand.Pauses, []const u8 }{
        .{ .never, "first navigation task later " },
        .{ .in_the_debugger, "first task later " },
        .{ .for_a_dialog, "first task later " },
    }) |case| {
        const pauses, const expected = case;
        var buffer: [64]u8 = undefined;
        var log: Log = .{ .said = .fixed(&buffer) };
        var first: Named = .{ .log = &log, .name = "first" };
        var navigation: Named = .{ .log = &log, .name = "navigation" };
        var task: Named = .{ .log = &log, .name = "task" };
        var later: Named = .{ .log = &log, .name = "later" };
        var stand: Stand = .{ .host = host, .log = &log, .pauses = pauses };
        try testing.expect(host.post(&stand, Stand.run, Named.drop));
        // (What comes from here on is the loop's to take when that is over, and none of it what the loop takes with it.)
        stand.has_begun.waitUncancelable(testing.io);
        // (One that a dialog does not hold up, for the pause in one.)
        try testing.expect(host.postSessionMessageBesideDialogs(&first, Named.run, Named.drop, needsNothing));
        if (pauses == .never) try testing.expect(host.postSessionMessageUrgent(&navigation, Named.run, Named.drop));
        try testing.expect(host.post(&task, Named.run, Named.drop));
        stand.goes_on.set(testing.io);
        stand.has_paused.waitUncancelable(testing.io);
        try testing.expect(host.postSessionMessage(&later, Named.run, Named.drop));
        stand.ends.set(testing.io);
        try host.call(null, nothing);
        try testing.expectEqualStrings(expected, log.said.buffered());
    }
}
