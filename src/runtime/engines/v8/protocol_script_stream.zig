//! engine.scriptStream*: ECMAScript ParseText(sourceText, Script) on a text
//! that arrives in pieces - Fetch's opaque-response-safelist check, step 15,
//! over a body still arriving (whatwg/fetch#1755; GitHub #569, [rulings
//! orb1-17, orb1-18]). The whole-body parse never answers a body that never
//! ends: fetch/api/abort/general.any.js's no-cors response is an endless run
//! of dots (web-platform-tests/wpt#66863). V8's script streaming answers a
//! syntax error as soon as its parser reaches one.
//!
//! And the parse of a script that is going to run, off the thread that runs
//! it (engine.ScriptSource.parsed; GitHub #1369), or of a module
//! (engine.parseStreamedModule): `takeEnded` hands the finished parse to
//! the compile.
//!
//! Each stream is V8's streaming task (v8_wrapper.cpp CraneScriptStream) run
//! on a platform thread of its own (platform.spawnThread), which blocks in
//! GetMoreData for the agent's next push - inside V8's parked region, so it
//! never holds up a collection. Blink runs the same task on a worker of its
//! thread pool for a script arriving over the network
//! (bindings/core/v8/script_streamer.cc).
//!
//! The parse's end wakes the agent's loop (`parseStopped`), which may sleep:
//! nothing else tells it that `scriptStreamState` has a new answer, or that
//! a released stream can be reaped and its slot is free.
//!
//! Bounds ([ruling orb1-18]):
//! - Threads: a stream holds one of the process's slots (v8_wrapper.cpp
//!   scriptStreamSlots) from its begin until its parse stops: four for
//!   Fetch's checks, and for a text that is all there (`Stream.ended`) as
//!   many as V8 has worker threads. One more is Busy, and Fetch's check
//!   waits for a slot or parses the whole body at its end. Never one thread
//!   per response. The
//!   thread is joined when the stream is freed, not when its parse is seen to
//!   have stopped: a thread takes some tenths of a millisecond to end, in
//!   which the page would wait for nothing.
//! - Memory: V8 owns the text that it is handed, and frees it when the parse
//!   stops. The parses that tell their owner (`Stream.ended`) hold 16 MB of
//!   it together at most, in the process ([ruling bst598-92]).
//! - Lifetime: the agent keeps every stream in its record (`Streams`).
//!   Released while its parse runs, a stream is ended at once and reaped on
//!   the agent's turn (`reap`, from runEngineTasks) once its parse stops.
//!   The agent's end (`endAll`, first in protocol_agents.endAgent) ends
//!   every parse and waits for it - a bounded wait of `end_slices_max`
//!   slices of `end_slice_ms`, with a full collection between slices,
//!   because a background V8 thread that asks the isolate's thread for a
//!   collection waits for it (heap/collection-barrier.cc
//!   AwaitCollectionBackground). A stream its owner still holds then is a
//!   shell - rejected, holding nothing of V8's - which the owner's release
//!   frees: Fetch's jobs end after the agent (html AgentHost.deinit).

const std = @import("std");
const builtin = @import("builtin");
const engine = @import("engine");
const platform = @import("platform");
const runtime = @import("runtime");
const ffi = @import("ffi.zig");
const protocol_agents = @import("protocol_agents.zig");
const waiting_agent = @import("waiting_agent.zig");

const log = std.log.scoped(.script_stream);

/// The parse thread's stack: V8's background parse takes its stack limit
/// from the thread's position (BackgroundCompileTask::Run, `stack_size`, 984
/// KB on 64-bit by default), so the thread's stack must be larger.
const thread_stack_size: usize = 4 * 1024 * 1024;

/// The agent's end waits at most this many slices for a parse to stop.
pub const end_slices_max: u32 = 200;
/// One slice of that wait, in milliseconds.
pub const end_slice_ms: u32 = 5;

/// One streaming parse: engine.ScriptStream.
pub const Stream = struct {
    /// V8's side; null once it was freed (a shell).
    native: ?*ffi.ScriptStream,
    /// Null once it was joined, and for one that never ran.
    thread: ?platform.Thread = null,
    /// The agent's turn has seen that the parse stopped.
    settled: bool = false,
    allocator: std.mem.Allocator,
    /// The agent's list while V8's side lives; null for a shell.
    list: ?*Streams,
    /// Its owner released it while its parse ran: the agent frees it.
    released: bool = false,
    /// Whom the agent's turn tells that the parse has stopped, until it has.
    ended: ?engine.ScriptStreamEnded = null,
    /// V8 has made a script of it, which it does once.
    taken: bool = false,
    prev: ?*Stream = null,
    next: ?*Stream = null,
    /// What the agent's loop sleeps on (AgentOptions.engine_task_sink), this stream's own reference: the parse's thread uses it last of
    /// all, when the agent may be ending.
    sink: ?*runtime.TaskSink = null,
    probe: Probe = .{},

    fn of(stream: *engine.ScriptStream) *Stream {
        return @ptrCast(@alignCast(stream));
    }

    fn handle(self: *Stream) *engine.ScriptStream {
        return @ptrCast(self);
    }

    /// Its parse has stopped (or never started).
    fn stopped(self: *const Stream) bool {
        const native = self.native orelse return true;
        if (self.thread == null) return true;
        return ffi.v8_ScriptStream_WaitReturned(native, 0);
    }

    /// The agent's turn sees that the parse has stopped.
    fn settle(self: *Stream) void {
        if (self.settled) return;
        self.settled = true;
        if (self.list) |list| list.running -= 1;
    }

    /// Its owner waits to be told: the agent's loop is not idle until then (`runtime.TaskSink.sources`).
    fn awaitEnd(self: *Stream, ended: engine.ScriptStreamEnded) void {
        self.ended = ended;
        if (self.sink) |sink| sink.addSource();
    }

    /// Its owner is not to be told any more.
    fn forgetOwner(self: *Stream) void {
        if (self.ended == null) return;
        self.ended = null;
        if (self.sink) |sink| sink.removeSource();
        if (self.list) |list| list.telling -= 1;
    }

    /// V8's side freed, its thread joined (the parse has stopped): the
    /// stream leaves its agent's list.
    fn freeNative(self: *Stream) void {
        if (self.thread) |thread| platform.joinThread(thread);
        self.thread = null;
        self.settle();
        self.forgetOwner();
        if (self.sink) |sink| sink.release();
        self.sink = null;
        if (self.native) |native| ffi.v8_ScriptStream_Delete(native);
        self.native = null;
        if (self.list) |list| list.remove(self);
        self.list = null;
    }
};

/// The parse's thread. The stream is freed only once this has returned (`freeNative` joins it).
fn runThread(context: ?*anyopaque) callconv(.c) void {
    const stream: *Stream = @ptrCast(@alignCast(context.?));
    if (comptime builtin.is_test) if (stream.probe.before_run) |hold| hold.call(hold.context);
    ffi.v8_ScriptStream_Run(stream.native.?);
    parseStopped(stream);
    if (comptime builtin.is_test) if (stream.probe.before_end) |hold| hold.call(hold.context);
}

/// `scriptStreamState` says from now on that the parse has stopped, so the agent's loop looks again. On the parse's thread: one wake, as
/// for a task that the engine posts from another thread (protocol_agents.wakeEngineLoop), which allocates nothing.
fn parseStopped(stream: *Stream) void {
    if (stream.sink) |sink| sink.notify();
}

/// What a test build holds: a parse's thread before the parse, so that a test chooses what comes first, the parse's end or the sleep of
/// the loop that waits for it (tests/html/evt657_parsed_answer_test.zig). Nothing outside a test build.
pub const Probe = if (builtin.is_test) struct {
    before_run: ?runtime.task_sink.Hold = null,
    /// And once it has told the agent's loop that the parse has stopped: the thread has only its end left.
    before_end: ?runtime.task_sink.Hold = null,
} else struct {};

/// An agent's streams (AgentRecord `script_streams`). Reached on the agent's
/// own thread only.
pub const Streams = struct {
    head: ?*Stream = null,
    count: usize = 0,
    /// Those whose parse nobody has seen stop (`Stream.settled`).
    running: usize = 0,
    /// Those whose owner waits to be told (`Stream.ended`).
    telling: usize = 0,
    /// For the streams made from now on.
    probe: Probe = .{},

    fn add(self: *Streams, stream: *Stream) void {
        stream.prev = null;
        stream.next = self.head;
        if (self.head) |head| head.prev = stream;
        self.head = stream;
        self.count += 1;
        self.running += @intFromBool(!stream.settled);
        self.telling += @intFromBool(stream.ended != null);
    }

    fn remove(self: *Streams, stream: *Stream) void {
        if (stream.prev) |prev| prev.next = stream.next else self.head = stream.next;
        if (stream.next) |next| next.prev = stream.prev;
        stream.prev = null;
        stream.next = null;
        self.count -= 1;
    }

    /// Every stream whose parse has stopped is seen to have, and freed where
    /// it was released.
    pub fn reap(self: *Streams) void {
        if (self.running == 0) return;
        var at = self.head;
        while (at) |stream| {
            at = stream.next;
            if (stream.settled or !stream.stopped()) continue;
            stream.settle();
            if (!stream.released) continue;
            stream.freeNative();
            stream.allocator.destroy(stream);
        }
    }

    /// The agent's turn: `reap`, and the owners that wait for a parse are told that it has stopped, the one that began first before the others.
    /// Whether any was.
    pub fn turn(self: *Streams) bool {
        self.reap();
        var told = false;
        // The steps may begin and release streams: the list is read from its head after each.
        while (self.oldestToTell()) |stream| {
            const ended = stream.ended.?;
            stream.forgetOwner();
            ended.steps(ended.context);
            told = true;
        }
        return told;
    }

    fn oldestToTell(self: *const Streams) ?*Stream {
        if (self.telling == 0) return null;
        var oldest: ?*Stream = null;
        var at = self.head;
        while (at) |stream| : (at = stream.next) {
            if (stream.ended != null and stream.settled) oldest = stream;
        }
        return oldest;
    }

    /// The agent's end: every parse still running ends, and the agent waits
    /// for it - `end_slices_max` slices at most, each `end_slice_ms`, with a
    /// full collection after each slice that did not see every parse stop
    /// (a parse may wait for this thread to collect). Released streams are
    /// freed; one its owner holds becomes a shell its release frees.
    pub fn endAll(self: *Streams, isolate: *ffi.Isolate) EndReport {
        var report: EndReport = .{ .streams = self.count };
        var at = self.head;
        while (at) |stream| : (at = stream.next) {
            stream.forgetOwner();
            if (stream.native) |native| ffi.v8_ScriptStream_EndInput(native, true);
        }
        while (!self.allStopped(0)) {
            if (report.slices >= end_slices_max) {
                // Never seen: V8's parse of at most one chunk past its input's
                // end takes milliseconds. Join regardless - V8's side must
                // not outlive the isolate - and say so.
                log.err("{d} streaming parse(s) still running after {d} ms at the agent's end: joining", .{ self.count, end_slices_max * end_slice_ms });
                break;
            }
            report.slices += 1;
            if (self.allStopped(end_slice_ms)) break;
            ffi.v8_Isolate_RequestGarbageCollection(isolate);
            report.low_memory_notifications += 1;
        }
        while (self.head) |stream| {
            stream.freeNative();
            if (stream.released) stream.allocator.destroy(stream);
        }
        return report;
    }

    /// Whether every parse has stopped, waiting up to `ms` for the first one
    /// that has not.
    fn allStopped(self: *Streams, ms: u32) bool {
        var at = self.head;
        while (at) |stream| : (at = stream.next) {
            const native = stream.native orelse continue;
            if (stream.thread == null) continue;
            if (!ffi.v8_ScriptStream_WaitReturned(native, ms)) return false;
        }
        return true;
    }
};

/// What an agent's end waited (`endAll`): the streams it ended, the slices
/// it waited and the collections it made between them.
pub const EndReport = struct {
    streams: usize = 0,
    slices: u32 = 0,
    low_memory_notifications: u32 = 0,
};

/// engine.scriptStreamBegin.
pub fn scriptStreamBegin(agent: *engine.Agent, kind: engine.ScriptStreamKind, ended: ?engine.ScriptStreamEnded) error{ NotSupported, Busy, OutOfMemory }!*engine.ScriptStream {
    const isolate = waiting_agent.isolateOf(agent) orelse return error.NotSupported;
    const record = protocol_agents.recordOf(isolate) orelse return error.NotSupported;
    const list = &record.script_streams;
    // The agent's turn may not have come since a parse stopped.
    list.reap();
    const allocator = record.allocator;
    const stream = try allocator.create(Stream);
    errdefer allocator.destroy(stream);
    const entered = ffi.v8_Isolate_GetCurrent() != isolate;
    if (entered) ffi.v8_Isolate_Enter(isolate);
    defer if (entered) ffi.v8_Isolate_Exit(isolate);
    var status: c_int = 0;
    const native = ffi.v8_ScriptStream_New(isolate, ended != null, kind == .module, &status) orelse return switch (status) {
        -1 => error.Busy,
        else => error.OutOfMemory,
    };
    // Whole before its thread runs, which reads it.
    stream.* = .{ .native = native, .allocator = allocator, .list = list, .sink = if (record.engine_task_sink) |sink| sink.retain() else null, .probe = list.probe };
    errdefer if (stream.sink) |sink| sink.release();
    stream.thread = platform.spawnThread(.{ .name = .from("crane-script-stream"), .stack_size = thread_stack_size, .qos = .user_initiated }, runThread, stream) catch {
        ffi.v8_ScriptStream_Delete(native);
        // A thread the platform would not make now: the caller waits, as for
        // a slot.
        return error.Busy;
    };
    if (ended) |owner| stream.awaitEnd(owner);
    list.add(stream);
    return stream.handle();
}

/// engine.scriptStreamPush.
pub fn scriptStreamPush(handle: *engine.ScriptStream, utf8: []const u8) error{OutOfMemory}!void {
    const native = Stream.of(handle).native orelse return;
    if (ffi.v8_ScriptStream_Push(native, utf8.ptr, utf8.len) != 1) return error.OutOfMemory;
}

/// engine.scriptStreamEnd.
pub fn scriptStreamEnd(handle: *engine.ScriptStream) void {
    const native = Stream.of(handle).native orelse return;
    ffi.v8_ScriptStream_EndInput(native, false);
}

/// engine.scriptStreamState. A shell - its agent ended - is rejected.
pub fn scriptStreamState(handle: *engine.ScriptStream) engine.ScriptStreamState {
    const native = Stream.of(handle).native orelse return .rejected;
    return switch (ffi.v8_ScriptStream_State(native)) {
        0 => .parsing,
        2 => .ended,
        else => .rejected,
    };
}

/// engine.scriptStreamFinish.
pub fn scriptStreamFinish(agent: *engine.Agent, handle: *engine.ScriptStream, source_text: []const u8) error{OutOfMemory}!bool {
    const native = takeEnded(handle) orelse return false;
    const isolate = waiting_agent.existingIsolate(agent) orelse return false;
    const entered = ffi.v8_Isolate_GetCurrent() != isolate;
    if (entered) ffi.v8_Isolate_Enter(isolate);
    defer if (entered) ffi.v8_Isolate_Exit(isolate);
    if (source_text.len > std.math.maxInt(c_int)) return error.OutOfMemory;
    return switch (ffi.v8_ScriptStream_Finish(isolate, protocol_agents.patternMatcherOf(isolate), native, source_text.ptr, @intCast(source_text.len))) {
        1 => true,
        0, -3 => false,
        else => error.OutOfMemory,
    };
}

/// V8's side of a parse that has read its text to the end, for the one script or module that V8 makes of it; null for any other: one that stopped at an error, or has not
/// stopped, one that a script was made of already, and a shell.
pub fn takeEnded(handle: *engine.ScriptStream) ?*ffi.ScriptStream {
    const stream = Stream.of(handle);
    const native = stream.native orelse return null;
    if (stream.taken or ffi.v8_ScriptStream_State(native) != 2) return null;
    stream.taken = true;
    return native;
}

/// engine.scriptStreamRelease: freed now when its parse stopped; else ended
/// at once and left to the agent, which frees it once it stops.
pub fn scriptStreamRelease(agent: *engine.Agent, handle: *engine.ScriptStream) void {
    _ = agent;
    const stream = Stream.of(handle);
    if (stream.native == null) {
        // A shell: its agent's end freed V8's side.
        stream.allocator.destroy(stream);
        return;
    }
    stream.forgetOwner();
    if (stream.stopped()) {
        stream.freeNative();
        stream.allocator.destroy(stream);
        return;
    }
    ffi.v8_ScriptStream_EndInput(stream.native.?, true);
    stream.released = true;
}

/// How many streams `agent` keeps - its owners' and the released ones still
/// running (tests).
pub fn liveStreams(agent: *engine.Agent) usize {
    const record = protocol_agents.recordOf(agent) orelse return 0;
    return record.script_streams.count;
}

/// How many of the process's slots streaming parses hold (tests).
pub fn slotsInUse() usize {
    return @intCast(ffi.v8_ScriptStream_SlotsInUse());
}

/// The bytes of text that the process's parses hold copies of (tests).
pub fn bytesHeld() usize {
    return ffi.v8_ScriptStream_BytesHeld();
}

/// What the agent's end does first, for a test to read its report: every
/// stream of `agent` ended (`Streams.endAll`).
pub fn endAllOf(agent: *engine.Agent) EndReport {
    const isolate = waiting_agent.existingIsolate(agent) orelse return .{};
    const record = protocol_agents.recordOf(isolate) orelse return .{};
    const entered = ffi.v8_Isolate_GetCurrent() != isolate;
    if (entered) ffi.v8_Isolate_Enter(isolate);
    defer if (entered) ffi.v8_Isolate_Exit(isolate);
    return record.script_streams.endAll(isolate);
}
