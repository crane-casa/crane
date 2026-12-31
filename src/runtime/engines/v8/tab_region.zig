//! engine.setSystemTimeZone [system_time_zone] (GitHub #718) and
//! engine.setDefaultLocale [default_locale] (GitHub #1306) on V8: which time zone
//! and which locale a tab has. What brings them into force for the script of the
//! tab's realms - V8 has one of each for an isolate, which has many tabs - is
//! v8_wrapper.cpp's (its section "[system_time_zone, default_locale]").

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");

const ffi = @import("ffi.zig");
const context_manager = @import("context_manager.zig");
const protocol_agents = @import("protocol_agents.zig");

/// What an agent's tabs have (AgentRecord.tab_regions), on the agent's thread:
/// each is its tab's (`TabRegion`), listed here for as long as the agent lives.
pub const TabRegions = struct {
    tabs: std.DoublyLinkedList = .{},

    /// Whether a tab of the agent has a zone or a locale of its own.
    fn any(self: *const TabRegions) bool {
        var node = self.tabs.first;
        while (node) |one| : (node = one.next) if (TabRegion.of(one).isSet()) return true;
        return false;
    }

    /// The end of the agent begins, with its isolate entered: its tabs' scopes
    /// may outlive it, and what it made for them does not.
    /// (`isolate` null: it never got one.)
    pub fn end(self: *TabRegions, isolate: ?*ffi.Isolate) void {
        const asked = self.any();
        while (self.tabs.popFirst()) |node| {
            const tab = TabRegion.of(node);
            tab.agent = null;
            tab.region = .{};
        }
        if (asked) if (isolate) |iso| ffi.v8_Isolate_SetRegionOfRealm(iso, null);
    }
};

/// What one tab has: its scope's (runtime.TabScope.Slot.region) from the first
/// that it is given to its end.
pub const TabRegion = struct {
    /// Both the isolate's (v8_Isolate_TimeZoneNamed, v8_Isolate_LocaleNamed);
    /// null: the machine's.
    region: ffi.Region = .{},
    /// Its agent; null once that has ended.
    agent: ?*protocol_agents.AgentRecord,
    node: std.DoublyLinkedList.Node = .{},

    fn of(node: *std.DoublyLinkedList.Node) *TabRegion {
        return @alignCast(@fieldParentPtr("node", node));
    }

    fn isSet(self: *const TabRegion) bool {
        return self.region.zone != null or self.region.locale != null;
    }

    /// The tab closes (TabScope.close).
    pub fn deinit(self: *TabRegion) void {
        const agent = self.agent orelse return;
        agent.tab_regions.tabs.remove(&self.node);
        if (self.isSet()) changed(agent);
    }
};

/// A tab of `agent`, whose isolate is entered or not, has another zone or locale.
fn changed(agent: *protocol_agents.AgentRecord) void {
    const isolate = agent.isolate orelse return;
    const entered = protocol_agents.EnteredIsolate.of(isolate);
    defer entered.leave();
    ffi.v8_Isolate_SetRegionOfRealm(isolate, if (agent.tab_regions.any()) regionOfRealm else null);
}

/// V8 is about to call into the realm of `entry`: what its tab has. False for a
/// realm of no tab, whose script goes on with what is in force: one that has ended,
/// whose functions a page still holds.
fn regionOfRealm(entry: *anyopaque, region: *ffi.Region) callconv(.c) bool {
    const named: *context_manager.ContextEntry = @ptrCast(@alignCast(entry));
    if (!named.registered) return false;
    const tab = runtime.TabScope.ofRealm(&named.runtime_ctx) orelse return false;
    region.* = if (tab.get(.region, TabRegion)) |own| own.region else .{};
    return true;
}

/// What `scope`'s tab has, in the agent of `isolate`: made, where it has nothing yet
/// and is `given` something. Null where nothing changes: a tab that has closed, and
/// one of an agent whose end has begun, runs no script.
fn regionOf(scope: *runtime.TabScope, isolate: *ffi.Isolate, given: bool) error{OutOfMemory}!?*TabRegion {
    if (scope.get(.region, TabRegion)) |own| return if (own.agent != null) own else null;
    if (!given) return null;
    const agent = protocol_agents.recordOf(isolate) orelse return null;
    const made = try scope.allocator.create(TabRegion);
    made.* = .{ .agent = agent };
    agent.tab_regions.tabs.append(&made.node);
    return if (scope.put(.region, TabRegion, made)) made else null;
}

pub fn setSystemTimeZone(agent: *engine.Agent, tab: ?*runtime.TabScope, identifier: ?[]const u8) engine.SystemTimeZoneError!void {
    // The machine's is what an agent that waits for its isolate has, and which another is
    // V8 knows.
    if (identifier == null and @import("waiting_agent.zig").existingIsolate(agent) == null) return;
    const entered = protocol_agents.EnteredIsolate.ofAgent(agent) orelse return error.OutOfMemory;
    defer entered.leave();
    const isolate = entered.isolate;
    const zone: ?*const ffi.TimeZone = if (identifier) |name|
        ffi.v8_Isolate_TimeZoneNamed(isolate, name.ptr, name.len) orelse return error.InvalidTimeZone
    else
        null;
    const scope = tab orelse {
        const realms = protocol_agents.realmsOf(isolate) orelse return;
        // Any realm's context will do: one that is there, before one that is made for it.
        var each = realms.contexts.valueIterator();
        const context = while (each.next()) |realm| {
            if (realm.*.v8_ctx) |context| break context;
        } else made: {
            each = realms.contexts.valueIterator();
            const realm = each.next() orelse return;
            break :made @as(*ffi.Context, @ptrCast(@alignCast(realm.*.runtime_ctx.engineContext() orelse return)));
        };
        return ffi.v8_Isolate_SetSystemTimeZone(isolate, context, zone);
    };
    const own = try regionOf(scope, isolate, zone != null) orelse return;
    own.region.zone = zone;
    changed(own.agent.?);
}

pub fn setDefaultLocale(agent: *engine.Agent, tab: ?*runtime.TabScope, identifier: ?[]const u8) engine.DefaultLocaleError!void {
    // The machine's is what an agent that waits for its isolate has, and which another is
    // V8 knows.
    if (identifier == null and @import("waiting_agent.zig").existingIsolate(agent) == null) return;
    const entered = protocol_agents.EnteredIsolate.ofAgent(agent) orelse return error.OutOfMemory;
    defer entered.leave();
    const isolate = entered.isolate;
    const locale: ?*const ffi.LocaleTag = if (identifier) |name|
        ffi.v8_Isolate_LocaleNamed(isolate, name.ptr, name.len) orelse return error.InvalidLocale
    else
        null;
    const scope = tab orelse return ffi.v8_Isolate_SetDefaultLocale(isolate, locale);
    const own = try regionOf(scope, isolate, locale != null) orelse return;
    own.region.locale = locale;
    changed(own.agent.?);
}
