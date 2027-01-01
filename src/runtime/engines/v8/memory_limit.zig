//! [memory_limit] An agent whose script reaches its memory limit is killed,
//! never the process (GH #418, lane oom418; [ruling oom418-1]).
//!
//! HTML 8.1.4.5 "Killing scripts": "User agents may impose resource
//! limitations on scripts, for example CPU quotas, memory limits ... When a
//! script exceeds a limit, the user agent may ... abort the script without an
//! exception". The limit is the isolate's old-generation ceiling
//! (engine.AgentOptions.memory_limit, or V8's own, sized from the machine's
//! memory). V8 names the moment it is reached: before it ends the process
//! with "Reached heap limit" or "Ineffective mark-compacts near heap limit"
//! (15.7.112.43 src/heap/heap.cc Heap::CheckHeapLimitReached and
//! Heap::CheckIneffectiveMarkCompact), it calls the NEWEST near-heap-limit
//! callback (Heap::InvokeNearHeapLimitCallback: near_heap_limit_callbacks_.
//! back()), and a limit returned above the current one is applied and the
//! end skipped. Its OOM error handler is no way out: V8 runs it and then
//! FATALs ("API fatal error handler returned after process out of memory",
//! src/api/api.cc V8::FatalProcessOutOfMemory), which is why Blink's
//! ReportV8OOMError only records crash keys and calls OOM_CRASH
//! (chromium third_party/blink/renderer/bindings/core/v8/v8_initializer.cc).
//!
//! The design is Node's for a Worker, the in-process model (v24.12.0
//! src/node_worker.cc Worker::NearHeapLimit, src/env.cc Environment::ExitEnv;
//! MIT - reproduced, not copied): at the callback, Isolate::TerminateExecution
//! (thread-safe: it only sets the stack guard's flag) and the host told, and
//! the limit raised by a bounded step so the collection in progress - and
//! the unwinding after it - can finish; then nothing of the agent's runs
//! again (Node's can_call_into_js(false)). Chrome has no in-process answer to
//! copy: a renderer's isolates share its process, and an OOM anywhere in it
//! ends the renderer (worker_backing_thread.cc installs no callback).
//!
//! What "nothing runs again" is here, since a TryCatch at call depth zero
//! clears a termination (api.cc TryCatch::~TryCatch) and V8 would run the
//! next script:
//! - every "prepare to run script" of the agent fails (protocol_scripts),
//!   as HTML's "check if we can run script" returns "do not run";
//! - every callback invocation refuses to call (protocol_callbacks
//!   CallbackRealm.runnable: nothing called, thrown or reported);
//! - no microtask checkpoint and no engine task runs (protocol_agents);
//! - no abort's end withdraws the termination (protocol_agents
//!   endInterruptedAbort*, resumeScripts);
//! - and where native code meets the termination, in a call of V8's of its
//!   own, V8 is asked for another (protocol_agents askWhileItRuns);
//! - the agent's end asks the termination again before its final
//!   checkpoints, so V8 deletes the queues unrun (MicrotaskQueue::
//!   RunMicrotasks with execution terminating) - the runaway chain is
//!   never restarted inside the teardown.
//!
//! Two cases it cannot reach: script the debugger runs while it has the agent
//! paused (Runtime.evaluate inside the pause's nested loop), for V8 postpones
//! every interrupt for as long as a pause lasts (15.7.112.43 src/debug/
//! debug.h DebugScope: a PostponeInterruptsScope member), the termination
//! with them; and a loop that V8 has taken the check for interrupts out of, as
//! one that keeps small arrays (GitHub #1612). Such a script runs on past
//! every raise and V8 ends the process - as Chrome's renderer would end; a page's
//! own process ends as soon as its page is killed (Browser.zig
//! windowAgentExceededMemoryLimit), or a worker of it has had one raise
//! (`mostRaises`). Any other runaway, a debugged agent's included, is killed.
//!
//! The limit is also the agent's share of the process's one
//! pointer-compression cage (cage_budget.zig; GH #422): every agent's
//! ceiling is a grant from one budget, taken at its start (`grantAtStart`),
//! asked for again at the callback before any kill (`askMore`), charged for
//! its young generation after every collection (`Callback.chargeStep`), and
//! given back at its end - so agents together can never exhaust the 4 GiB they
//! share. The agent the budget cannot hold is the one that asked and got
//! nothing of the others in two seconds (`takeOfTheOthers`): killed here as at
//! its own limit.
//!
//! V8 calls the callback for more than a heap at its limit. Its last resort
//! for any piece that it did not get comes here (src/heap/heap-allocator.cc
//! RetryCustomAllocate), and a buffer, a resizable one and a WebAssembly
//! memory are such pieces although none of them is in the heap: script hears
//! of their refusal, a RangeError, and goes on. V8 does not say what the piece
//! is. So an agent that may have no more, and whose heap is not near its
//! limit, is not killed at once: it has the room for one piece, and the heap
//! says at the script's next interrupt check whether it took it
//! (`Callback.scriptGoesOn`; GitHub #1941).
//!
//! The flag lives on the agent's record (`AgentRecord.memory_limit`): the
//! callback's data is the record, never a global. The callback runs on the
//! agent's own thread, inside the collection that found the limit, with the
//! isolate entered.

const std = @import("std");
const engine = @import("engine");
const ffi = @import("ffi.zig");
const cage_budget = @import("cage_budget.zig");
const protocol_agents = @import("protocol_agents.zig");
const builtin = @import("builtin");
const invariant = @import("invariant");

const log = std.log.scoped(.memory_limit);
/// Whether this build has the check of the callback's thread.
const checked = builtin.mode == .debug;

/// How much each call of the callback raises the limit: Node's
/// kExtraHeapAllowance (src/node_worker.cc Worker::NearHeapLimit: "Give the
/// current GC some extra leeway to let it finish rather than crash hard").
pub const raise_step: usize = 16 * 1024 * 1024;

/// And the room that every raise has beside that, for the one piece that the
/// script is asking for: V8 does not say how large it is. It calls the
/// callback once, collects, asks for the piece again and, with no room for it
/// then, ends the process (src/heap/heap-allocator.cc
/// RetryCustomAllocateOrFail, "CALL_AND_RETRY_LAST"); a script ends at its next
/// interrupt check, when it has what it asked for. 16 MiB was room for small
/// objects alone: a page that kept arrays of 40 MB ended the browser at its
/// limit, not itself (GitHub #1231). Node gives a worker the same 16 MiB.
///
/// A gibibyte: V8's largest object, a text of String::kMaxLength (2^29 - 24)
/// characters of two bytes each (include/v8-primitive.h). An array's elements
/// are half of that at most (src/objects/fixed-array.h FixedArrayBase::kMaxSize).
///
/// It is leave to grow and no memory: the heap has the piece, if it is that
/// large, until the script has ended or the next collection. No grant covers
/// it (cage_budget.zig): it is there or it is not, and without it the process
/// would end for certain.
pub const piece_room: usize = 1024 * 1024 * 1024;

/// How many times the limit is raised, at most. A killed agent runs no
/// script, so what it allocates after the kill is the unwinding, the host's
/// end of it and the teardown's - bounded; a native loop that allocates on
/// the engine's heap without an interrupt check (one long built-in) could
/// still reach the raised limit again. Past this, the callback leaves the
/// limit as it is and V8 ends the process, as without the callback - the
/// last resort.
///
/// V8 takes the check for interrupts out of some loops, and a script in one of
/// them never hears that it is over: small arrays without end go through all
/// four, and then V8 ends the process at 4 GB (GitHub #1612). Where nothing
/// but the agent's own page is lost with that, there is one raise and no more
/// (`mostRaises`).
pub const max_raises: u8 = 4;

/// `max_raises`, or 1 in a process whose agents end together
/// (engine.EngineOptions.agents_end_together): room for the piece that the agent
/// asks for as it is killed, so that one that hears of it ends alone.
fn mostRaises() u8 {
    return if (cage_budget.process().agents_end_together.load(.monotonic)) 1 else max_raises;
}

/// An agent's memory-limit state, a field of its record.
pub const State = struct {
    /// The agent is killed for good: its script reached its limit, or its
    /// host ended it (engine.killAgent, `markKilled`: a shutdown, as a
    /// browser terminates a renderer). Written by the callback on the
    /// agent's thread, or by the host's kill from any thread before it asks
    /// the termination; read on the agent's thread at every script entry
    /// and before every withdrawal of a termination.
    exceeded: std.atomic.Value(bool) = .init(false),
    /// How many times the callback raised the limit (`max_raises`).
    raises: u8 = 0,
    /// The callback is installed on the isolate (`install`).
    installed: bool = false,
    /// [cage budget] What the agent holds of the process's budget
    /// (cage_budget.zig), while `installed`: its old generation's ceiling
    /// and its young generation's charge. Written on the agent's thread
    /// only: at its start, in the callback and in a collection's epilogue.
    old_ceiling: usize = 0,
    young_charge: usize = 0,
    /// V8's limit is above that ceiling, by the room for the piece that the
    /// agent asked for when it got it (`piece_room`), or above the agent's own
    /// limit, by such a piece: until a collection has taken it back
    /// (`takeRoomBack`).
    has_room: bool = false,
    /// V8 asked for a piece, and the callback could not tell whether for one of
    /// the heap: `Callback.scriptGoesOn` sees when the script goes on. The
    /// agent's thread only.
    unknown_piece: bool = false,
    /// The last full collection left the agent more than its own limit
    /// (`takeRoomBack`).
    over_limit: bool = false,
    /// The young generation's most: V8's MaxReserved less the old
    /// generation's ceiling, fixed for the isolate's life.
    young_max: usize = 0,
    /// The old generation's ceiling past which no grant goes: the agent's
    /// own limit (AgentOptions.memory_limit), or V8's.
    cap: usize = 0,
    /// The callbacks' data (the agent's record), which taking the epilogue
    /// off names again.
    data: ?*anyopaque = null,
    /// A checking build: the agent's thread, the only one that may call back
    /// (`Callback.call`).
    thread: if (checked) std.Thread.Id else void = if (checked) 0 else {},

    pub inline fn isExceeded(self: *const State) bool {
        return self.exceeded.load(.monotonic);
    }
};

/// engine.killAgent's half of the state (protocol_agents.killAgent): the
/// agent is killed for good, as at its limit, but the host is not told - it
/// asked. Any thread, before the termination is asked, so that whatever
/// would withdraw that termination on the agent's thread already reads the
/// agent as killed: the agent's thread takes the termination under V8's
/// ExecutionAccess lock, which the asking thread took after this store, so
/// the monotonic reads after it see the store. A later limit finds it
/// killed and tells no one.
pub fn markKilled(state: *State) void {
    state.exceeded.store(true, .release);
    // It may be in the middle of a wait for the budget (`takeOfTheOthers`).
    cage_budget.process().wake();
}

/// What the callback needs of the agent, found from its data: the record's
/// isolate, its hook and host, and this state. Passed by the record so this
/// file does not name AgentRecord's other fields.
pub const Agent = struct {
    isolate: *ffi.Isolate,
    /// What its host knows it by.
    name: *engine.Agent,
    hooks: *const engine.HostHooks,
    host: ?*anyopaque,
    state: *State,
};

/// [cage budget] What an agent takes of the process's budget at its start:
/// its old generation's ceiling (`old`, the isolate's ResourceConstraints
/// max_old_generation_size), its young generation's charge, its cap, and the
/// most that its young generation may ever come to (`young_max`,
/// max_young_generation_size).
pub const Grant = struct {
    old: usize,
    young: usize,
    cap: usize,
    young_max: usize,

    /// The grant of an agent that waited with the least (`grantToWait`) and gets its isolate
    /// now: what its start would have come to here, if the budget has that, and else what it
    /// has. Nothing waits and nobody is asked: the least is enough to start.
    pub fn grown(self: Grant, young_max: usize) Grant {
        const budget = cage_budget.process();
        const own = self.old + self.young;
        const of_others = budget.grantedBytes() -| own;
        var to = self;
        const start = cage_budget.startOld(self.cap, of_others, budget.capacityBytes());
        if (start > self.old and budget.take(start - self.old)) to.old = start;
        to.young_max = cage_budget.youngMaxAt(young_max, budget.capacityBytes() -| of_others);
        return to;
    }
};

/// [cage budget] The start of an agent whose own limit is `memory_limit`
/// (null: V8's), in a build that lets a young generation come to `young_max`
/// bytes: its share of what the budget has free, at most V8's own ceiling
/// and at least the floor (cage_budget.startOld). When the budget cannot
/// give even the floor, the other agents are nudged (their collections give
/// back what their ceilings hold above their live heaps) and the start
/// waits for them, up to cage_budget.Budget.waitNs; null after that -
/// the agent is not made (createAgent's OutOfMemory). On the thread making
/// the agent, outside any collection.
pub fn grantAtStart(memory_limit: ?usize, young_max: usize) ?Grant {
    return admit(memory_limit, young_max, .its_share);
}

/// [cage budget] `grantAtStart` for an agent that waits for its isolate: refused exactly where
/// that would be, so a Browser that finds no room is not made; but it has the least that a
/// start is, for it has no heap whose collection could give the rest back when others are
/// short. It takes more with its isolate (`Grant.grown`), or gives this back at its end.
pub fn grantToWait(memory_limit: ?usize, young_max: usize) ?Grant {
    return admit(memory_limit, young_max, .the_least);
}

fn admit(memory_limit: ?usize, young_max: usize, much: enum { its_share, the_least }) ?Grant {
    const budget = cage_budget.process();
    const cap = memory_limit orelse cage_budget.v8_default_old_bytes;
    const young = cage_budget.startYoung(young_max);
    const floor = @min(cap, cage_budget.floor_old_bytes);
    var wait: ?cage_budget.Wait = null;
    defer if (wait) |*it| it.end();
    while (true) {
        const seen = budget.changes.load(.acquire);
        const start = switch (much) {
            .its_share => cage_budget.startOld(cap, budget.grantedBytes(), budget.capacityBytes()),
            .the_least => floor,
        };
        const old = if (budget.take(start + young)) start else if (floor < start and budget.take(floor + young)) floor else 0;
        if (old != 0) return .{ .old = old, .young = young, .cap = cap, .young_max = cage_budget.youngMaxAt(young_max, budget.capacityBytes() -| budget.grantedBytes()) };
        if (wait) |*it| {
            if (it.isOver()) break;
        } else {
            wait = .begin(budget, floor + young, .{ .nudge = protocol_agents.nudgeAgents, .except = null }, budget.waitNs());
            wait.?.nudge();
        }
        wait.?.forGive(seen);
    }
    log.warn("an agent was not made: the process's JavaScript heap budget ({d} MiB) holds no start for it", .{budget.capacityBytes() >> 20});
    return null;
}

/// [cage budget] Give back a grant no agent took (createAgent failed).
pub fn giveBack(grant: Grant) void {
    cage_budget.process().reclaimed(grant.old + grant.young);
}

/// Install the callback on `isolate`, with `data` (the agent's record, from
/// which `agentOf` finds an `Agent`), and the agent's `grant` with it: the
/// state holds the grant from here on, and a collection's epilogue keeps its
/// young generation's charge. On the agent's thread, once.
pub fn install(isolate: *ffi.Isolate, state: *State, data: *anyopaque, comptime agentOf: fn (*anyopaque) Agent, grant: Grant) void {
    state.old_ceiling = grant.old;
    state.young_charge = grant.young;
    state.cap = grant.cap;
    state.data = data;
    if (checked) state.thread = std.Thread.getCurrentId();
    var heap_size_limit: usize = 0;
    var used: usize = 0;
    ffi.v8_Isolate_HeapSizeLimit(isolate, &heap_size_limit, &used);
    state.young_max = heap_size_limit -| grant.old;
    ffi.v8_Isolate_SetYoungGenerationMost(isolate, state.young_max);
    // The young generation as V8 made it: the start's charge was the build's.
    _ = chargeYoung(cage_budget.process(), state, ffi.v8_Isolate_YoungSemispace(isolate), true);
    ffi.v8_Isolate_AddNearHeapLimitCallback(isolate, Callback(agentOf).call, data);
    ffi.v8_Isolate_AddCollectionEpilogue(isolate, Callback(agentOf).afterCollection, data);
    state.installed = true;
    _ = cage_budget.process().isolates.fetchAdd(1, .monotonic);
}

/// Take the callback off `isolate` - before its record goes, which is its
/// data - and give the agent's grant back. Another one takes its place, which
/// needs no data, for the agent's last collections (`roomForTheEnd`).
pub fn uninstall(isolate: *ffi.Isolate, state: *State, comptime agentOf: fn (*anyopaque) Agent) void {
    if (!state.installed) return;
    // A test build checks here, in the middle of the agent's end - its end
    // began (`ending`), its isolate not yet disposed - that a nudge skips it
    // (tests/v8/oom422_cage_budget_test.zig reads the counts).
    if (builtin.is_test) cage_budget.process().noteEndingNudge(protocol_agents.nudgeable(isolate));
    state.installed = false;
    ffi.v8_Isolate_RemoveCollectionEpilogue(isolate, Callback(agentOf).afterCollection, state.data);
    ffi.v8_Isolate_RemoveNearHeapLimitCallback(isolate, Callback(agentOf).call, 0);
    ffi.v8_Isolate_AddNearHeapLimitCallback(isolate, roomForTheEnd, null);
    cage_budget.process().reclaimed(state.old_ceiling + state.young_charge);
    state.old_ceiling = 0;
    state.young_charge = 0;
}

/// The near-heap-limit callback of an agent that ends, there until its isolate
/// is gone. Its last collections - for its finalizers
/// (protocol_agents.endAgent), and V8's own as the isolate goes
/// (Heap::StartTearDown) - can find the heap at its limit: they move the young
/// objects that live to the old generation, and an agent that its host ended
/// near its limit, not the callback at it, has had no raise. With nobody to
/// raise the limit then, V8 ends the process, every tab with it
/// (src/heap/heap.cc CheckHeapLimitReached, "Reached heap limit"). The agent
/// runs no script any more, so it takes no more than those collections need,
/// and its heap goes right after them (GitHub #1854).
fn roomForTheEnd(_: ?*anyopaque, current_heap_limit: usize, _: usize) callconv(.c) usize {
    return current_heap_limit +| (raise_step + piece_room);
}

/// [cage budget] Charge the young generation at `semispace` (V8's figure for
/// its semispaces' capacity) and one growth step: what it can commit before
/// V8 can grow it again. `force`: take it whatever the budget says (the
/// agent's start, whose charge was the build's estimate). 0: it is charged; else
/// the bytes for which the budget has no room, and nothing has changed.
fn chargeYoung(budget: *cage_budget.Budget, state: *State, semispace: usize, force: bool) usize {
    const young = cage_budget.youngCharge(cage_budget.semispacePages(semispace), state.young_max);
    if (young > state.young_charge) {
        const more = young - state.young_charge;
        if (force) {
            _ = budget.granted.fetchAdd(more, .acq_rel);
        } else if (!budget.take(more)) return more;
    } else budget.give(state.young_charge - young);
    state.young_charge = young;
    return 0;
}

/// [cage budget] `cage_budget.Budget.takeOfTheOthers` for the agent of `state`,
/// on its own thread and in a collection's callback: it holds nothing there that
/// another agent needs for its collection.
fn takeOfTheOthers(state: *const State, isolate: *ffi.Isolate, want: usize, at_least: usize) usize {
    const budget = cage_budget.process();
    const got = budget.takeOfTheOthers(want, at_least, .{ .nudge = protocol_agents.nudgeAgents, .except = isolate, .ended = &state.exceeded }, budget.waitNs());
    if (got == 0 and !state.isExceeded()) {
        var heap_size_limit: usize = 0;
        var used: usize = 0;
        ffi.v8_Isolate_HeapSizeLimit(isolate, &heap_size_limit, &used);
        // (A warning, as a refused start is: it is the tabs beside it that this one is ended for.)
        log.warn("the process's JavaScript heap budget has no {d} MiB more for an agent that uses {d} MiB; it has {d} MiB for its old generation and {d} MiB for its young one, and {d} of the process's {d} MiB are granted", .{ at_least >> 20, used >> 20, state.old_ceiling >> 20, state.young_charge >> 20, budget.grantedBytes() >> 20, budget.capacityBytes() >> 20 });
    }
    return got;
}

/// [cage budget] The agent at its ceiling `current` asks the budget for
/// more: twice it (cage_budget.raiseTarget), or what is free if that is
/// worth having; the new ceiling, or null - the budget cannot hold it, and
/// the agent is the asker.
fn askMore(state: *State, isolate: *ffi.Isolate, current: usize) ?usize {
    const budget = cage_budget.process();
    _ = budget.asks.fetchAdd(1, .monotonic);
    if (current >= state.cap) return null;
    const target = cage_budget.raiseTarget(@max(current, state.old_ceiling), state.cap, budget.grantedBytes(), budget.capacityBytes());
    if (target <= state.old_ceiling) return null;
    const want = target - state.old_ceiling;
    var got = budget.takeUpTo(want, @min(want, @max(want / 8, cage_budget.min_raise_bytes)));
    // Short: the other agents give back what they have to spare.
    if (got < want) {
        budget.markShort();
        budget.nudge(.{ .nudge = protocol_agents.nudgeAgents, .except = isolate });
        if (got == 0) got = takeOfTheOthers(state, isolate, want, @min(want, cage_budget.min_raise_bytes));
    }
    if (got == 0) return null;
    state.old_ceiling += got;
    if (state.old_ceiling <= current) return null;
    return state.old_ceiling;
}

/// Whether the heap of the agent has more than the agent's own limit already,
/// so that no grant is for it: V8 never refuses the first large object of a
/// young generation, whatever its size (src/heap/large-spaces.cc
/// NewLargeObjectSpace::AllocateRaw), and asks when a collection has moved it.
fn hasMoreThanItsLimit(state: *const State, isolate: *ffi.Isolate) bool {
    var heap_size_limit: usize = 0;
    var used: usize = 0;
    ffi.v8_Isolate_HeapSizeLimit(isolate, &heap_size_limit, &used);
    return used > state.cap;
}

/// The agent runs nothing until its host says so: what its old generation was promised and
/// has no use for goes back to the budget, for it makes no collection at which others could
/// have it (`afterCollection`), and a nudge reaches nobody there (GitHub #2458: three pages
/// with twenty workers each in the back/forward cache, and no worker could start any more). It
/// asks for more when it goes on, as any agent at its ceiling.
pub fn rest(isolate: *ffi.Isolate, state: *State, comptime agentOf: fn (*anyopaque) Agent) void {
    if (!state.installed or state.isExceeded()) return;
    cage_budget.process().give(Callback(agentOf).spare(isolate, state, std.math.maxInt(usize), .twice));
}

/// What the agent's old generation may come to, without the room for a piece.
fn ceilingOf(state: *const State) usize {
    return @min(state.old_ceiling, state.cap);
}

/// Whether the heap is near the agent's limit, by V8's own measure: 95 % of
/// it, from where on V8 takes collections that free little for a full heap
/// (src/flags/flag-definitions.h ineffective_gc_size_threshold, src/heap/heap.cc
/// IsIneffectiveMarkCompact). `current_heap_limit`, V8's limit as it asks, may
/// have the room for a piece in it, which the ceiling has not. The heap holds
/// its old generation's pages, which are what V8 compares with that limit
/// (Heap::CanExpandOldGeneration).
fn isNearItsLimit(state: *const State, isolate: *ffi.Isolate, current_heap_limit: usize) bool {
    const limit = @min(current_heap_limit, ceilingOf(state));
    return ffi.v8_Isolate_OldGenerationPages(isolate) >= limit - limit / 20;
}

/// The room for a piece that came with the agent's grant ends: V8's limit is
/// the agent's ceiling again, or what V8 leaves a heap that has come to more with
/// that piece (Heap::RestoreHeapLimit: a quarter above its objects), and then
/// that is its ceiling and the budget is asked for the difference. False - the
/// agent is killed - when the budget cannot hold it, or when two full collections
/// (`full`) one after the other leave the agent more than its own limit. One says
/// too little: its marking may have begun while the piece's predecessor, a smaller
/// table of the same Map, was still in use. Until then the next collection comes
/// here again. `restore` sets V8's limit.
fn takeRoomBack(state: *State, isolate: *ffi.Isolate, full: bool, restore: *const fn (isolate: *ffi.Isolate, limit: usize, data: *anyopaque) void) bool {
    restore(isolate, @min(state.old_ceiling, state.cap), state.data.?);
    var heap_size_limit: usize = 0;
    var used: usize = 0;
    ffi.v8_Isolate_HeapSizeLimit(isolate, &heap_size_limit, &used);
    if (full) {
        const over = used > state.cap;
        if (over and state.over_limit) return false;
        state.over_limit = over;
    }
    const limit = heap_size_limit -| state.young_max;
    state.has_room = limit > state.cap;
    const budget = cage_budget.process();
    if (limit > state.old_ceiling) {
        const more = limit - state.old_ceiling;
        if (!budget.take(more) and takeOfTheOthers(state, isolate, more, more) == 0) return false;
    } else if (limit < state.old_ceiling) budget.reclaimed(state.old_ceiling - limit);
    state.old_ceiling = limit;
    return true;
}

/// The agent is killed for good: the termination asked, and the host told
/// once (record and post only).
fn kill(agent: Agent, current_heap_limit: usize, initial_heap_limit: usize) void {
    ffi.v8_Isolate_TerminateExecution(agent.isolate);
    if (!agent.state.exceeded.swap(true, .monotonic)) {
        // Native code may meet that one in a call of its own (GitHub #1587).
        protocol_agents.askWhileItRuns(agent.isolate);
        log.info("an agent's script reached its memory limit ({d} MiB of heap; {d} MiB at the start; the process's budget {d} of {d} MiB granted): the agent is killed (HTML 8.1.4.5), not the process", .{ current_heap_limit >> 20, initial_heap_limit >> 20, cage_budget.process().grantedBytes() >> 20, cage_budget.process().capacityBytes() >> 20 });
        // Record and post only (HostHooks.scriptExceededMemoryLimit).
        if (agent.hooks.scriptExceededMemoryLimit) |hook| hook(agent.host, agent.name);
    }
}

/// Re-install the callback on top of any added after it - the inspector's
/// (V8Debugger::enable adds its own near-heap-limit callback, which V8 would
/// call instead of this one: V8 calls only the newest). Its own entry is
/// taken off and added again, so it is the newest. No-op when not installed.
pub fn raiseAbove(isolate: *ffi.Isolate, state: *State, data: *anyopaque, comptime agentOf: fn (*anyopaque) Agent) void {
    if (!state.installed) return;
    ffi.v8_Isolate_RemoveNearHeapLimitCallback(isolate, Callback(agentOf).call, 0);
    ffi.v8_Isolate_AddNearHeapLimitCallback(isolate, Callback(agentOf).call, data);
}

/// The near-heap-limit callback: V8's NearHeapLimitCallback shape.
pub fn Callback(comptime agentOf: fn (*anyopaque) Agent) type {
    return struct {
        pub fn call(data: ?*anyopaque, current_heap_limit: usize, initial_heap_limit: usize) callconv(.c) usize {
            const agent = agentOf(data.?);
            const state = agent.state;
            // V8 has made a handle scope of the agent's by now, and noted that its
            // host runs: on any other thread the agent's own scopes are broken by it.
            // V8's compile threads came here (GitHub #1231) until V8 was told to make
            // no code there: snapshot_loader.zig, `--no-maglev-build-code-on-background`.
            if (checked) invariant.assert(state.thread == std.Thread.getCurrentId(), @src());
            // [cage budget] Below its own limit, the agent asks the budget
            // first; granted, it goes on with the higher ceiling - and with
            // the room for what it is asking for, which may be more than twice
            // the ceiling was, until the next collection.
            if (state.installed and !state.isExceeded() and !hasMoreThanItsLimit(state, agent.isolate)) {
                if (askMore(state, agent.isolate, current_heap_limit)) |limit| {
                    state.has_room = true;
                    return limit +| piece_room;
                }
                // It may have no more. A heap that is not near its limit is
                // not full, and V8 asks for one piece, of the heap or not:
                // with the room for the largest the heap has it, if it is one
                // of its own, and that is seen as soon as the script goes on.
                if (!isNearItsLimit(state, agent.isolate, current_heap_limit)) {
                    state.has_room = true;
                    if (!state.unknown_piece) {
                        state.unknown_piece = true;
                        protocol_agents.lookWhenScriptGoesOn(agent.isolate);
                    }
                    return current_heap_limit +| piece_room;
                }
            }
            // The termination again on every call: one that has unwound
            // (V8 ends it at call depth zero) is asked anew while anything
            // of the agent still allocates. Its raises come out of the
            // budget's headroom, never a grant.
            kill(agent, current_heap_limit, initial_heap_limit);
            // One long call that had the room for a piece, and has not come
            // back to its script since, has had the first raise with it.
            if (state.unknown_piece) state.raises += 1;
            state.unknown_piece = false;
            if (state.raises >= mostRaises()) return current_heap_limit;
            state.raises += 1;
            return current_heap_limit +| (raise_step + piece_room);
        }

        /// The agent's script goes on after the callback gave it the room for a
        /// piece that it did not know (`State.unknown_piece`): an interrupt of
        /// V8's, on the agent's thread. A piece of the heap is in it now, and
        /// takes it past what the agent may have, or V8 had not asked: the
        /// agent is killed, as at its limit. A piece outside the heap has left
        /// it as it was, whether the agent got it or not: the room for it
        /// ends, and nothing else has happened.
        pub fn scriptGoesOn(data: *anyopaque) void {
            const agent = agentOf(data);
            const state = agent.state;
            if (!state.unknown_piece) return;
            state.unknown_piece = false;
            if (!state.installed or state.isExceeded()) return;
            var heap_size_limit: usize = 0;
            var used: usize = 0;
            ffi.v8_Isolate_HeapSizeLimit(agent.isolate, &heap_size_limit, &used);
            if (used > ceilingOf(state) or (state.has_room and !takeRoomBack(state, agent.isolate, false, &restore))) kill(agent, state.old_ceiling, state.old_ceiling);
        }

        /// V8's limit for the old generation is `limit`, or what V8 leaves it
        /// that has more (Heap::RestoreHeapLimit through
        /// RemoveNearHeapLimitCallback, as V8's inspector restores its own
        /// raise: src/inspector/v8-debugger.cc V8Debugger::disable).
        fn restore(isolate: *ffi.Isolate, limit: usize, data: *anyopaque) void {
            ffi.v8_Isolate_RemoveNearHeapLimitCallback(isolate, call, limit);
            ffi.v8_Isolate_AddNearHeapLimitCallback(isolate, call, data);
        }

        /// V8's limit, and the agent's ceiling with it, down to `ceiling`: what
        /// came off. (V8 leaves a heap a quarter above its objects: `restore`.)
        fn lowerTo(isolate: *ffi.Isolate, state: *State, ceiling: usize) usize {
            restore(isolate, ceiling, state.data.?);
            var heap_size_limit: usize = 0;
            var used: usize = 0;
            ffi.v8_Isolate_HeapSizeLimit(isolate, &heap_size_limit, &used);
            const lowered = @min(state.old_ceiling, heap_size_limit -| state.young_max);
            defer state.old_ceiling = lowered;
            return state.old_ceiling - lowered;
        }

        /// Up to `most` bytes off the agent's ceiling, of what it has to spare
        /// (cage_budget.spareOld): what came off. Nothing while V8's limit has the
        /// room for a piece (`State.has_room`), which this would take back.
        fn spare(isolate: *ffi.Isolate, state: *State, most: usize, keep: cage_budget.Keep) usize {
            if (state.has_room) return 0;
            var heap_size_limit: usize = 0;
            var used: usize = 0;
            ffi.v8_Isolate_HeapSizeLimit(isolate, &heap_size_limit, &used);
            const bytes = @min(most, cage_budget.spareOld(state.old_ceiling, used, ffi.v8_Isolate_OldGenerationPages(isolate), state.cap, keep));
            return if (bytes == 0) 0 else lowerTo(isolate, state, state.old_ceiling - bytes);
        }

        /// [cage budget] The young generation charged at its size after a
        /// collection, and one growth step: V8 grows it only at a collection
        /// (heap.cc ExpandNewSpaceSize). Where the budget has no room for that, the
        /// agent pays out of what its own old generation has to spare, which asks as
        /// at any ceiling when it needs that after all (`askMore`): first what is
        /// above twice its heap, and where the overdraft has not the rest, what is
        /// above the least that V8 works in. Only for what is missing then are the
        /// others asked. False: the agent is the asker that the budget cannot hold.
        fn chargeStep(isolate: *ffi.Isolate, state: *State) bool {
            const budget = cage_budget.process();
            const semispace = ffi.v8_Isolate_YoungSemispace(isolate);
            var missing = chargeYoung(budget, state, semispace, false);
            if (missing == 0) return true;
            state.young_charge += spare(isolate, state, missing, .twice);
            missing = chargeYoung(budget, state, semispace, false);
            if (missing == 0) return true;
            budget.markShort();
            if (budget.takeOverdrawn(missing, missing) != 0) {
                state.young_charge += missing;
                return true;
            }
            state.young_charge += spare(isolate, state, missing, .least);
            missing = chargeYoung(budget, state, semispace, false);
            if (missing == 0) return true;
            const got = takeOfTheOthers(state, isolate, missing, missing);
            state.young_charge += got;
            return got != 0;
        }

        /// [cage budget] After every scavenge and full collection, on the
        /// agent's thread (V8's GC epilogue): the young generation's step is
        /// charged, and an agent whose step the budget cannot hold is killed;
        /// what others want is given back, as far as the agent has it to spare
        /// (cage_budget.Budget.wanted); and, while the budget is short, after a
        /// full collection, a ceiling over eight times the live heap lowered to
        /// four times it (cage_budget.reclaimTarget), the rest given back. A
        /// nudge (cage_budget.zig) asks exactly this collection of an idle agent.
        ///
        /// The room that a grant had for a piece ends here too - but not with
        /// the collections that V8 makes for that very piece, its last resort,
        /// which come between the callback and the piece.
        pub fn afterCollection(isolate: *ffi.Isolate, gc_type: c_int, flags: c_int, data: ?*anyopaque) callconv(.c) void {
            const agent = agentOf(data.?);
            const state = agent.state;
            if (!state.installed or state.isExceeded()) return;
            const full = gc_type & ffi.gc_type_mark_sweep_compact != 0;
            if (state.has_room and flags & ffi.gc_callback_flag_last_resort == 0 and !takeRoomBack(state, isolate, full, &restore)) {
                kill(agent, state.old_ceiling, state.old_ceiling);
                return;
            }
            if (!chargeStep(isolate, state)) {
                kill(agent, state.old_ceiling, state.old_ceiling);
                return;
            }
            const budget = cage_budget.process();
            const wanted = budget.wanted();
            if (wanted != 0) budget.give(spare(isolate, state, wanted, .twice));
            // (Not in the last resort for a piece whose room this would take.)
            if (!full or !budget.isShort() or state.has_room) return;
            var heap_size_limit: usize = 0;
            var used: usize = 0;
            ffi.v8_Isolate_HeapSizeLimit(isolate, &heap_size_limit, &used);
            const target = cage_budget.reclaimTarget(state.old_ceiling, used, state.cap) orelse return;
            const lowered = lowerTo(isolate, state, @max(target, @min(state.old_ceiling, ffi.v8_Isolate_OldGenerationPages(isolate))));
            if (lowered != 0) budget.reclaimed(lowered);
        }
    };
}

test "a young generation's step is charged whole or not at all, and one that shrinks gives back without answering a shortage" {
    const mib = cage_budget.mib;
    var budget: cage_budget.Budget = .{ .capacity = .init(320 * mib) };
    try std.testing.expect(budget.take(318 * mib));
    budget.markShort();
    var state: State = .{ .installed = true, .young_max = 24 * mib, .young_charge = 6 * mib };
    // V8 grew the semispaces to 2 MiB: the next step is three spaces of 4 MiB, 6 MiB more, and the budget has 2.
    try std.testing.expectEqual(@as(usize, 6 * mib), chargeYoung(&budget, &state, 2 * mib, false));
    try std.testing.expectEqual(@as(usize, 6 * mib), state.young_charge);
    try std.testing.expectEqual(@as(usize, 318 * mib), budget.grantedBytes());
    budget.give(10 * mib);
    try std.testing.expectEqual(@as(usize, 0), chargeYoung(&budget, &state, 2 * mib, false));
    try std.testing.expectEqual(@as(usize, 12 * mib), state.young_charge);
    try std.testing.expectEqual(@as(usize, 314 * mib), budget.grantedBytes());
    try std.testing.expectEqual(@as(usize, 0), chargeYoung(&budget, &state, 1 * mib, false));
    try std.testing.expectEqual(@as(usize, 6 * mib), state.young_charge);
    try std.testing.expectEqual(@as(usize, 308 * mib), budget.grantedBytes());
    try std.testing.expect(budget.isShort());
}
