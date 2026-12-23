//! Implementation for HTMLTableSectionElement interface

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const HTMLTableSectionElement = interfaces.HTMLTableSectionElement;
const tables = @import("html").tables;
const dom = @import("dom");

pub const State = HTMLTableSectionElement.State;

pub const ImplError = error{
    NotImplemented,
};

/// The element's collections, made when script first asks for one. Kept by
/// value in this interface's own State (runtime.OwnState): the State block
/// takes it back whichever exit the element leaves by, and the element's
/// Browser's final sweep - an element removed from its tree while nothing
/// wrapped it, an orphan nothing deinits - releases a collection a native
/// read made (`deinit`, which needs no element). It once stayed, with a
/// block of the arena, past the arena's per-block heap (GH #411).
pub const InternalState = struct {
    rows: dom.same_object_cache.KeptCollection = .{},

    pub const embedded_in_state = true;

    /// Made by the first read of a collection; nothing to end until then
    /// (dom.plain_teardown).
    pub const plain_teardown: dom.plain_teardown.Level = .nothing_until_made;

    /// What the state owns, with no element, realm or engine call: the
    /// final sweep's (`sweepRemaining`).
    pub fn deinit(self: *InternalState) void {
        self.rows.orphaned();
    }
};

const Own = runtime.OwnState(State, InternalState);

/// The hooks this type owns, installed once, at process start, through the
/// generated interface: the final sweep of the states no deinit reached.
pub fn installHooks() void {
    dom.teardown_sweeps.install(.element_types, &sweepRemaining);
}

/// `dom.teardown_sweeps`: the collections of every element of `scope` no
/// deinit reached.
fn sweepRemaining(scope: *runtime.BrowserScope) void {
    Own.deinitAllAndClear(scope);
}

fn internalState(instance: *runtime.Instance) !*InternalState {
    if (Own.get(instance)) |internal| return internal;
    const internal = try Own.create(instance);
    internal.* = .{};
    return internal;
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    if (Own.get(instance)) |internal| {
        internal.rows.end(instance, "rows");
    }
    Own.remove(instance);
    interfaces.HTMLElement.deinit(instance);
}

/// Constructor implementation
/// This is called when the interface is constructed from JavaScript
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
    // TODO: Implement constructor logic with parameters
}

/// `rows`, while the collection made lives (engines/v8 direct_members.zig answerKept).
pub inline fn kept_rows(state: *const State) ?*runtime.Instance {
    const internal = Own.ofState(state) orelse return null;
    return internal.rows.live();
}

/// Getter for rows
pub fn get_rows(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return tables.collection(&(try internalState(instance)).rows, instance, .section_rows, "rows");
}

/// Operation: deleteRow
pub fn call_deleteRow(instance: *runtime.Instance, index: i32) anyerror!void {
    try tables.deleteChild(instance, .section_rows, index);
}

/// Operation: insertRow
pub fn call_insertRow(instance: *runtime.Instance, index: webidl.Opt(i32)) anyerror!*runtime.Instance {
    return tables.insertChild(instance, .section_rows, "tr", if (index.wasPassed()) index.value else -1);
}
