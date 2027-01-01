//! What the engine of a Browser's agent says of its own work while a client records a trace (dom.trace; GitHub #415): its collections, and
//! where the agent's scripts are from moment to moment. The Browser's thread asks it to begin and to end, beside whatever script runs, and
//! owns this with the host, which is there for as long as the agent is.
//!
//! And whether the callbacks of its pages are timed for the trace (dom.performance_monitor), which is that thread's to say too.

const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const Browser = @import("Browser.zig").Browser;

const Recorder = dom.trace.Recorder;

const is_supported = engine.capabilities.agent_tracing != .unsupported and engine.capabilities.script_interrupt != .unsupported;

/// The Browser's thread alone, but for the hooks.
pub const EngineTrace = struct {
    recorder: ?*Recorder = null,
    hooks: engine.TraceHooks = undefined,
    collection_began_ns: i64 = 0,
    /// Who hears that it has ended.
    over: ?Over = null,
    /// How many interrupts have been asked for that tell of an end.
    asked: u32 = 0,

    pub const Over = struct { context: *anyopaque, recording: u64, run: *const fn (context: *anyopaque, recording: u64) void };

    /// `recorder` records what `browser` does: BORROWED until `end` has called back, or `drop`.
    pub fn begin(self: *EngineTrace, browser: *Browser, recorder: *Recorder) void {
        self.drop(browser);
        dom.performance_monitor.Monitor.setTraced(browser.scope, true);
        if (comptime !is_supported) return;
        const wants: engine.TraceWants = .{ .collections = recorder.wants(.minor_gc), .samples = recorder.wants(.profile_chunk) };
        if (!wants.collections and !wants.samples) return;
        const agent = browser.agent orelse return;
        self.hooks = .{ .context = self, .collection_begins = collectionBegins, .collection_over = collectionOver, .samples = samples };
        // (Its hooks read it.)
        self.recorder = recorder;
        if (!engine.startTrace(agent, &self.hooks, wants)) self.recorder = null;
    }

    /// Nothing more is recorded once `over` has been called, here or as soon as V8 has said the last of its samples: where the script
    /// that runs on stands, or by a task of its own. (Where the thread stands in a dialog or at a breakpoint nothing of that comes
    /// before the script goes on: what has been said is all.)
    pub fn end(self: *EngineTrace, browser: *Browser, over: Over) void {
        const recorder = self.recorder orelse {
            self.drop(browser);
            return over.run(over.context, over.recording);
        };
        dom.performance_monitor.Monitor.setTraced(browser.scope, false);
        self.over = over;
        // (`begin` had it.)
        const agent = browser.agent.?;
        if (comptime !is_supported) return self.isOver(agent);
        const is_paused = if (browser.scope.existing(runtime.BrowserPause)) |pause| pause.isPaused() else false;
        if (is_paused or !recorder.wants(.profile_chunk)) return self.isOver(agent);
        self.asked += 1;
        engine.stopSamples(agent);
        engine.requestInterrupt(agent, hasSaid, self);
    }

    /// Nothing more is recorded, and nobody hears of it: the recorder goes, or the Browser.
    pub fn drop(self: *EngineTrace, browser: *Browser) void {
        dom.performance_monitor.Monitor.setTraced(browser.scope, false);
        self.over = null;
        if (browser.agent) |agent| self.stop(agent);
    }

    fn stop(self: *EngineTrace, agent: *engine.Agent) void {
        if (self.recorder == null) return;
        // (Behind it no other thread reads that.)
        if (comptime is_supported) engine.stopTrace(agent);
        self.recorder = null;
    }

    fn hasSaid(agent: *engine.Agent, data: ?*anyopaque) callconv(.c) void {
        const self: *EngineTrace = @ptrCast(@alignCast(data.?));
        self.asked -= 1;
        // (One of an end before this one, which was dropped, comes first.)
        if (self.asked == 0 and self.over != null) self.isOver(agent);
    }

    fn isOver(self: *EngineTrace, agent: *engine.Agent) void {
        const over = self.over.?;
        self.over = null;
        self.stop(agent);
        over.run(over.context, over.recording);
    }

    fn of(context: *anyopaque) *EngineTrace {
        return @ptrCast(@alignCast(context));
    }

    fn collectionBegins(context: *anyopaque) void {
        of(context).collection_began_ns = dom.trace.nowNs();
    }

    fn collectionOver(context: *anyopaque, is_young: bool, before: u64, after: u64) void {
        const self = of(context);
        const recorder = self.recorder orelse return;
        const event: dom.trace.Event = if (is_young) .{ .minor_gc = .{ .before = before, .after = after } } else .{ .major_gc = .{ .before = before, .after = after } };
        recorder.span(event, self.collection_began_ns, dom.trace.nowNs());
    }

    /// Of the thread that samples: `recorder` was there before it began, and goes after it has ended.
    fn samples(context: *anyopaque, profile: u64, begins: bool, data: []const u8) void {
        const recorder = of(context).recorder orelse return;
        recorder.mark(if (begins) .{ .profile = .{ .id = profile, .data = data } } else .{ .profile_chunk = .{ .id = profile, .data = data } }, dom.trace.nowNs());
    }
};
