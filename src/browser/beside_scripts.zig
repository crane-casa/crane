//! What the clients of an agent ask while a script of it runs, or stands at a breakpoint: a window's agent (BrowserHost) and a worker's
//! (src/devtools/worker_relay.zig) have one each.
//!
//! - A message that needs nothing of the script (devtools held_commands.goesBesideDialogs) is run beside it: between two steps of one that runs
//!   on and on, and where one waits in a synchronous request (GitHub #1863, #2210). This follows Blink's
//!   InspectorTaskRunner (third_party/blink/renderer/core/inspector/inspector_task_runner.cc at Chromium 160.0.8195.19, BSD-3-Clause:
//!   THIRD_PARTY_NOTICES.md), whose tasks interrupt a script that runs, but for the time that a script has here before they do.
//! - A message that the debugger's pause runs may run a script of its own, which has its own requests to be stopped (`ScriptAbort.turn`) and is
//!   stopped by them (engine.runInPause; GitHub #1891).

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const ScriptAbort = @import("BrowserHost.zig").ScriptAbort;
const BlockingWait = @import("fetch").internal.BlockingWait;

pub const BesideScripts = struct {
    /// What stops and interrupts the agent's scripts.
    abort: *ScriptAbort,
    /// What the agent's thread waits in for a synchronous request.
    blocking: *BlockingWait,
    /// The messages of the agent's clients, while its thread takes them. The agent's thread only.
    messages: ?*runtime.BrowserPause = null,

    /// How long a script holds up what goes beside it: that of a "long task" (Long Tasks API 2.1, "50 ms"). In this time the messages of a
    /// session keep their order, which most scripts leave them; and a client whose page has a loop in it waits no longer. (Chrome 160 answers most
    /// of these in its browser process at once, whatever the page has been told before, and has the page's thread interrupted at once for the rest.)
    const after_ms = 50;

    /// The agent's thread: it takes `messages` from here on.
    pub fn begin(self: *BesideScripts, messages: *runtime.BrowserPause) void {
        self.messages = messages;
        messages.around = .{ .context = self, .run = runInPause };
        self.blocking.meanwhile = .{ .context = self, .run = besideAWait };
    }

    /// The agent's thread: it takes none any more.
    pub fn end(self: *BesideScripts) void {
        self.messages = null;
        self.blocking.meanwhile = null;
    }

    /// Any thread: a message that goes beside scripts was posted (BrowserPause.postMessageBesideDialogs).
    pub fn posted(self: *BesideScripts) void {
        self.abort.between(besideScripts, self, after_ms);
        self.blocking.wake();
    }

    /// The agent's thread, between two steps of a script that has run for a while (engine.requestInterruptLater): it stands here as it would in a
    /// dialog.
    fn besideScripts(agent: *engine.Agent, data: ?*anyopaque) callconv(.c) void {
        const self: *BesideScripts = @ptrCast(@alignCast(data.?));
        const messages = self.messages orelse return;
        // The engine asks in the host's own calls too, with no script there: the next one may be the one that runs on.
        if (engine.hasRunningScript(agent)) return self.run();
        if (messages.hasMessageBesideDialogs()) self.abort.between(besideScripts, self, after_ms);
    }

    /// `blocking`'s `meanwhile`: the thread waits for a synchronous request's answer.
    fn besideAWait(context: *anyopaque) void {
        const self: *BesideScripts = @ptrCast(@alignCast(context));
        self.run();
    }

    fn run(self: *BesideScripts) void {
        const messages = self.messages orelse return;
        while (messages.takeMessageBesideDialogs()) |message| message.run(message.data);
    }

    /// runtime.BrowserPause's `around`: a message of a client's, inside the script that the debugger has paused.
    fn runInPause(context: *anyopaque, message: runtime.task_sink.CrossThreadTask) void {
        const self: *BesideScripts = @ptrCast(@alignCast(context));
        const agent = self.abort.agentHere() orelse return message.run(message.data);
        if (comptime engine.capabilities.script_interrupt == .unsupported) return message.run(message.data);
        const Its = struct {
            fn run(data: ?*anyopaque) callconv(.c) void {
                const its: *const runtime.task_sink.CrossThreadTask = @ptrCast(@alignCast(data.?));
                its.run(its.data);
            }
        };
        const outer = self.abort.beginTurn();
        defer self.abort.endTurn(outer);
        var its = message;
        engine.runInPause(agent, Its.run, &its);
    }
};
