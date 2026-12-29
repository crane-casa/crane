//! A blocking fetch's way out (GitHub #1820). It waits on its agent's own
//! thread - a synchronous XMLHttpRequest, importScripts(), the static imports
//! of a module worker - so nothing else of the agent runs, and what ends a
//! script that loops, a check in the engine, does not come to a thread that is
//! in the network. A server that does not answer held the thread for good, and
//! with it the end of its tab, its worker and the browser.
//!
//! Whoever ends the agent says so here, from any thread, and the thread that
//! waits wakes and looks whether that is meant for it.
//!
//! - Blink gives the synchronous load of a worker an event that the worker's
//!   end signals, and the load ends (platform/loader/fetch/url_loader/
//!   sync_load_context.cc `terminate_sync_load_event`, core/workers/
//!   threaded_messaging_proxy_base.cc TerminateGlobalScope); a page's thread is
//!   ended with its process. Chromium, BSD-3: the design, not the code.
//! - Gecko waits in a nested event loop, which the end of the worker stops
//!   (dom/workers/WorkerPrivate.cpp StopSyncLoop, dom/xhr/XMLHttpRequestWorker.
//!   cpp); a page's in SpinEventLoopUntil.
//! - WebKit runs a worker's loop in a mode of the load's own until it is done
//!   or the loop is told to end (loader/WorkerThreadableLoader.cpp
//!   loadResourceSynchronously, MessageQueueTerminated); a page's process is
//!   ended.
//!
//! Crane's agents are threads of one process, a page's too, so the page's has
//! what the others give a worker's.

const std = @import("std");

/// One for each agent, or thread that fetches for one: the worker's link has a
/// worker's (html.WorkerLink), the Browser's host its window agent's
/// (browser.BrowserHost.ScriptAbort). It outlives the agent.
pub const BlockingWait = struct {
    /// Protects `sleeper`. Held while it is woken, so that nobody wakes it once
    /// `leave` has returned. A leaf: nothing is taken under it but what waking
    /// takes.
    lock: std.Io.Mutex = .init,
    /// What the thread sleeps in now.
    sleeper: ?Sleeper = null,
    /// The agent ends: no blocking fetch of it waits from now on.
    ended: std.atomic.Value(bool) = .init(false),
    /// Whether the script that waits is to be aborted, asked on its own thread
    /// each time that it wakes. Null: nobody aborts a script of this agent
    /// without ending the agent.
    aborted: ?Question = null,
    /// What the thread does each time that it wakes, before it looks whether it
    /// is to go on: a script that waits here keeps nothing waiting that needs
    /// nothing of it (BrowserHost.besideScripts; GitHub #1863). Null: nothing.
    meanwhile: ?Meanwhile = null,

    pub const Sleeper = struct {
        context: *anyopaque,
        /// Ends the sleep that the thread is in, or its next one. Any thread.
        wake: *const fn (context: *anyopaque) void,
    };

    pub const Question = struct {
        context: *anyopaque,
        ask: *const fn (context: *anyopaque) bool,
    };

    pub const Meanwhile = struct {
        context: *anyopaque,
        run: *const fn (context: *anyopaque) void,
    };

    /// The agent ends, for good. Any thread.
    pub fn end(self: *BlockingWait) void {
        self.ended.store(true, .release);
        self.wake();
    }

    /// The thread, if it waits, looks whether it is to go on (`over`). Any
    /// thread.
    pub fn wake(self: *BlockingWait) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        if (self.sleeper) |sleeper| sleeper.wake(sleeper.context);
    }

    /// The agent's thread: whether what it waits for is wanted no more. Asked
    /// before each sleep, after `enter`.
    pub fn over(self: *BlockingWait) bool {
        if (self.ended.load(.acquire)) return true;
        if (self.meanwhile) |meanwhile| meanwhile.run(meanwhile.context);
        const question = self.aborted orelse return false;
        return question.ask(question.context);
    }

    /// The agent's thread, before it asks `over` and sleeps: from here on
    /// `sleeper` is woken, so that nothing which is said between the two is
    /// missed.
    pub fn enter(self: *BlockingWait, sleeper: Sleeper) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        self.sleeper = sleeper;
    }

    /// The agent's thread, before the sleeper goes.
    pub fn leave(self: *BlockingWait) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        self.sleeper = null;
    }
};

test "a blocking wait: its sleeper is woken between enter and leave only, and it is over once the agent ends or its script is aborted" {
    const Seen = struct {
        woken: u32 = 0,
        abort: bool = false,
        fn wake(context: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.woken += 1;
        }
        fn asked(context: *anyopaque) bool {
            const self: *@This() = @ptrCast(@alignCast(context));
            return self.abort;
        }
    };
    var seen: Seen = .{};
    var wait: BlockingWait = .{ .aborted = .{ .context = &seen, .ask = Seen.asked } };
    wait.wake();
    try std.testing.expectEqual(0, seen.woken);
    wait.enter(.{ .context = &seen, .wake = Seen.wake });
    try std.testing.expect(!wait.over());
    wait.wake();
    try std.testing.expectEqual(1, seen.woken);
    try std.testing.expect(!wait.over());
    seen.abort = true;
    try std.testing.expect(wait.over());
    seen.abort = false;
    wait.end();
    try std.testing.expectEqual(2, seen.woken);
    try std.testing.expect(wait.over());
    wait.leave();
    wait.wake();
    try std.testing.expectEqual(2, seen.woken);
    // For good: the next blocking fetch does not begin to wait.
    try std.testing.expect(wait.over());
}
