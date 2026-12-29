//! The Debugger domain on page sessions: the engine's inspector (user ruling D3;
//! design 3.4), every method through `dispatchRaw` - V8's own Debugger agent
//! answers (htmx's runner: precise coverage and script sources; Vue's
//! browser-mode tests: HeapProfiler.collectGarbage), as Chrome hands it to
//! V8 (Blink's DevToolsSession and V8InspectorSession::canDispatchMethod).

const std = @import("std");
const PageSession = @import("../page_session.zig").PageSession;
const json_rpc = @import("../json_rpc.zig");

/// Per-session state of the domain: none of Crane's (the inspector session
/// keeps the domain's).
pub const State = struct {};

pub fn dispatchRaw(session: *PageSession, _: std.mem.Allocator, command: *const json_rpc.Command) bool {
    const is_debugging = &session.states.Runtime.is_debugging;
    if (std.mem.eql(u8, command.method, "Debugger.enable")) is_debugging.* = true;
    if (std.mem.eql(u8, command.method, "Debugger.disable")) is_debugging.* = false;
    return @import("runtime.zig").passToInspector(session, command);
}
