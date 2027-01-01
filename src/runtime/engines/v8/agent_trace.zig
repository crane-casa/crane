//! What V8 says of its own work while a client records a trace [agent_tracing] (engine.startTrace; GitHub #415): the collections that an
//! agent's scripts wait for, by its collection callbacks, and samples of the scripts, by V8's own profiler for traces, which every
//! isolate has and which the embedder's TracingController wakes (v8_wrapper.cpp CraneTracingController).

const std = @import("std");
const engine = @import("engine");
const platform = @import("platform");
const ffi = @import("ffi.zig");
const waiting_agent = @import("waiting_agent.zig");

const Agent = engine.Agent;
const Hooks = engine.TraceHooks;

/// (An agent that waits for its isolate gets it now: what is to come to it is in the trace. False: it gets none any more.)
pub fn start(agent: *Agent, hooks: *const Hooks, wants: engine.TraceWants) bool {
    const isolate = waiting_agent.isolateOf(agent) orelse return false;
    ffi.v8_Isolate_StartTrace(isolate, &.{ .context = hooks, .collection_begins = collectionBegins, .collection_over = collectionOver, .samples = samples, .now = now }, wants.collections, wants.samples);
    return true;
}

pub fn stopSamples(agent: *Agent) void {
    ffi.v8_Isolate_StopSamples(waiting_agent.existingIsolate(agent) orelse return);
}

pub fn stop(agent: *Agent) void {
    ffi.v8_Isolate_StopTrace(waiting_agent.existingIsolate(agent) orelse return);
}

pub fn setIdle(agent: *Agent, is_idle: bool) void {
    ffi.v8_Isolate_SetIdle(waiting_agent.existingIsolate(agent) orelse return, is_idle);
}

fn now() callconv(.c) i64 {
    return @intCast(platform.monotonicNow().ns / std.time.ns_per_us);
}

fn hooksOf(context: ?*const anyopaque) *const Hooks {
    return @ptrCast(@alignCast(context.?));
}

fn collectionBegins(context: ?*const anyopaque) callconv(.c) void {
    const hooks = hooksOf(context);
    hooks.collection_begins(hooks.context);
}

fn collectionOver(context: ?*const anyopaque, is_young: bool, before: usize, after: usize) callconv(.c) void {
    const hooks = hooksOf(context);
    hooks.collection_over(hooks.context, is_young, before, after);
}

fn samples(context: ?*const anyopaque, profile: u64, begins: bool, data: [*]const u8, length: usize) callconv(.c) void {
    const hooks = hooksOf(context);
    hooks.samples(hooks.context, profile, begins, data[0..length]);
}
