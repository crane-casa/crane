//! An agent that waits for its isolate (engine.AgentOptions.waits; GitHub #1981).
//!
//! An isolate is a third of what a page without a script costs, V8's start with the
//! process another part, and such a page needs neither. So an agent may be made as its
//! record alone (protocol_agents.AgentRecord): its host and hooks, its realms that wait
//! (waiting_realm.zig), its queue of teardowns. The isolate comes where somebody asks for
//! it, and whoever asks need not know (`isolateOf`).
//!
//! The name that the host has for an agent (engine.Agent) is its isolate's address where
//! the agent began with one: a worker's, a test's. An agent that waits has none, and its
//! name has to stay when it gets one, for realms, loops and other threads keep it. So it
//! is its record's address, with the lowest bit set, which no isolate's has. An isolate
//! names its agent too, whichever that is (`protocol_agents.recordOf`): V8 calls back with
//! nothing else, and what goes on to the host from there is the agent's own name
//! (`protocol_agents.nameOf`), as the host compares it.
//!
//! Chrome makes the isolate of a page's process as that starts, before anybody knows of a
//! script (blink::Platform::CreateMainThreadAndInitialize); Safari its VM where something
//! first asks (WebCore commonVM); Firefox its runtime with each process that has pages.

const std = @import("std");
const engine = @import("engine");
const invariant = @import("invariant");
const hot = invariant.hot;

const ffi = @import("ffi.zig");
const protocol_agents = @import("protocol_agents.zig");

const Agent = engine.Agent;
const AgentRecord = protocol_agents.AgentRecord;

const mark: usize = 1;

/// The name of the agent of `record`, which waits, for its life.
pub fn nameOfWaiting(record: *AgentRecord) *Agent {
    return @ptrFromInt(@intFromPtr(record) | mark);
}

/// The record that `agent` is the name of; null for one that an isolate names. BORROWED,
/// on the agent's thread and until its end: a name says nothing of whether it still lives
/// (`protocol_agents.recordOf` does, from any thread).
pub fn recordNamed(agent: *const anyopaque) callconv(hot) ?*AgentRecord {
    const address = @intFromPtr(agent);
    return if (address & mark != 0) @ptrFromInt(address - mark) else null;
}

/// The isolate of `agent` if it has one. On its thread.
pub fn existingIsolate(agent: *Agent) callconv(hot) ?*ffi.Isolate {
    const record = recordNamed(agent) orelse return @ptrCast(agent);
    return record.isolate;
}

/// The isolate of `agent`, made now if it waited for one. Null where it cannot be made, and
/// for one that never gets one any more: it was killed, or its end has begun. On its thread.
pub fn isolateOf(agent: *Agent) callconv(hot) ?*ffi.Isolate {
    const record = recordNamed(agent) orelse return @ptrCast(agent);
    return record.isolate orelse protocol_agents.makeIsolateOf(record);
}

/// What an agent that waits keeps for its isolate, on its record.
pub const Waiting = struct {
    /// What it was made with, and what its isolate is.
    options: engine.AgentOptions,
    young_generation_limit: ?usize,
    /// The least that its start may have of the process's one reservation for V8's heaps
    /// (memory_limit.grantToWait), counted for it from the beginning.
    grant: @import("memory_limit.zig").Grant,
    /// The host's native frames that stand (engine.enterNativeFrame): the isolate's call
    /// roots have as many from the start, so that what these frames hand to a script is
    /// kept until they are left (dom_algorithm.enterNative).
    native_frames: u32 = 0,
    /// The nodes that something on its way will touch (engine.keepPlatformObjectAlive):
    /// the isolate's registry of node wrappers takes them over.
    node_keeps: @import("node_wrappers.zig").Keeps = .{},
    /// Tests alone: V8 has no isolate for it (crane_test_refuse_engine_agent).
    refused_for_test: if (@import("builtin").is_test) bool else void = if (@import("builtin").is_test) false else {},
};
