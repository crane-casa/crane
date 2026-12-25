//! engine.setSystemTimeZone [system_time_zone] on V8 (GitHub #718): which zone a
//! tab has. What brings it into force for the script of the tab's realms, on an
//! engine whose time zone is ICU's and one for the process, is v8_wrapper.cpp's
//! (its section "[system_time_zone]").

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");

const ffi = @import("ffi.zig");
const context_manager = @import("context_manager.zig");
const protocol_agents = @import("protocol_agents.zig");

/// The zones of an agent's tabs (AgentRecord.tab_time_zones), on the agent's
/// thread: each is its tab's (`TabZone`), listed here for as long as the agent
/// lives.
pub const TabZones = struct {
    tabs: std.DoublyLinkedList = .{},

    /// Whether a tab of the agent has a zone of its own.
    fn any(self: *const TabZones) bool {
        var node = self.tabs.first;
        while (node) |one| : (node = one.next) if (TabZone.of(one).zone != null) return true;
        return false;
    }

    /// The end of the agent begins, with its isolate entered: its tabs' scopes
    /// may outlive it, and its zones do not.
    pub fn end(self: *TabZones, isolate: *ffi.Isolate) void {
        const asked = self.any();
        while (self.tabs.popFirst()) |node| {
            const tab = TabZone.of(node);
            tab.agent = null;
            tab.zone = null;
        }
        if (asked) ffi.v8_Isolate_SetTimeZoneOfRealm(isolate, null);
    }
};

/// One tab's zone: its scope's (runtime.TabScope.Slot.time_zone) from the first
/// that it is given to its end.
pub const TabZone = struct {
    /// The zone, the isolate's (v8_Isolate_TimeZoneNamed); null: the machine's.
    zone: ?*const ffi.TimeZone = null,
    /// Its agent; null once that has ended.
    agent: ?*protocol_agents.AgentRecord,
    node: std.DoublyLinkedList.Node = .{},

    fn of(node: *std.DoublyLinkedList.Node) *TabZone {
        return @alignCast(@fieldParentPtr("node", node));
    }

    /// The tab closes (TabScope.close).
    pub fn deinit(self: *TabZone) void {
        const agent = self.agent orelse return;
        agent.tab_time_zones.tabs.remove(&self.node);
        if (self.zone != null) changed(agent);
    }
};

/// A tab of `agent`, whose isolate is entered or not, has another zone.
fn changed(agent: *protocol_agents.AgentRecord) void {
    const entered = protocol_agents.EnteredIsolate.of(@ptrCast(agent.isolate));
    defer entered.leave();
    ffi.v8_Isolate_SetTimeZoneOfRealm(agent.isolate, if (agent.tab_time_zones.any()) zoneOfRealm else null);
}

/// V8 is about to call into the realm of `entry`: its tab's zone, null for the
/// machine's. False for a realm of no tab, whose script goes on in the zone that is
/// in force: one that has ended, whose functions a page still holds.
fn zoneOfRealm(entry: *anyopaque, zone: *?*const ffi.TimeZone) callconv(.c) bool {
    const named: *context_manager.ContextEntry = @ptrCast(@alignCast(entry));
    if (!named.registered) return false;
    const tab = runtime.TabScope.ofRealm(&named.runtime_ctx) orelse return false;
    zone.* = if (tab.get(.time_zone, TabZone)) |own| own.zone else null;
    return true;
}

pub fn setSystemTimeZone(agent: *engine.Agent, tab: ?*runtime.TabScope, identifier: ?[]const u8) engine.SystemTimeZoneError!void {
    const entered = protocol_agents.EnteredIsolate.of(agent);
    defer entered.leave();
    const isolate = entered.isolate;
    const zone: ?*const ffi.TimeZone = if (identifier) |name|
        ffi.v8_Isolate_TimeZoneNamed(isolate, name.ptr, name.len) orelse return error.InvalidTimeZone
    else
        null;
    const scope = tab orelse {
        const realms = protocol_agents.realmsOf(isolate) orelse return;
        var each = realms.contexts.valueIterator();
        const realm = each.next() orelse return;
        return ffi.v8_Isolate_SetSystemTimeZone(isolate, realm.*.v8_ctx, zone);
    };
    const own = scope.get(.time_zone, TabZone) orelse made: {
        if (zone == null) return;
        // An agent whose end has begun has no tab that runs script.
        const record = protocol_agents.recordOf(isolate) orelse return;
        const made = try scope.allocator.create(TabZone);
        made.* = .{ .agent = record };
        record.tab_time_zones.tabs.append(&made.node);
        // A tab that has closed takes nothing.
        if (!scope.put(.time_zone, TabZone, made)) return;
        break :made made;
    };
    const record = own.agent orelse return;
    own.zone = zone;
    changed(record);
}
