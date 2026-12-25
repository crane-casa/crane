//! The time zone that a client gives a tab (CDP Emulation.setTimezoneOverride,
//! which Playwright's `timezoneId` and Puppeteer's `emulateTimezone()` send; GitHub
//! #718): what script of the tab takes for the machine's, in every realm of it and
//! in the workers that its pages start.
//!
//! The scope is Gecko's, which gives every window of the tab the zone, and its
//! dedicated and shared workers (docshell/base/BrowsingContext.cpp
//! DidSet(IDX_TimezoneOverride), dom/workers/WorkerPrivate.cpp
//! UpdateTimezoneOverrideInternal). Blink's zone is its renderer process's
//! (third_party/blink/renderer/core/timezone/timezone_controller.cc), and so that of
//! every page and worker that happens to be in it - a popup, and not a service
//! worker. A service worker is of no tab here either ([ruling cmds1-1]).
//!
//! `document.lastModified` and a date control's calendar stay the machine's, as in
//! Chrome 160.

const std = @import("std");
const engine = @import("engine");
const runtime = @import("runtime");
const html_core = @import("html_core");
const SharedWorkerManager = @import("shared_worker_manager.zig").SharedWorkerManager;
const WorkerRegistry = @import("worker_registry.zig").WorkerRegistry;

const BrowsingContext = html_core.window.browsing_context.BrowsingContext;
const host_overrides = html_core.window.host_overrides;
const TimeZoneName = host_overrides.TimeZoneName;

/// Whether the engine can do it (engine.capabilities.system_time_zone).
pub const supported = engine.capabilities.system_time_zone != .unsupported;

/// `name` is the time zone of `traversable`'s tab, as `owner` says; an empty one gives
/// the machine's back, where `owner` had set another. Another owner's stays, and
/// `error.AlreadyInEffect` says so - unless `name` is the one in force, which is no
/// change (Blink's InspectorEmulationAgent::setTimezoneOverride). On the window
/// thread of the Browser whose `scope` and `agent` they are.
pub fn set(scope: *runtime.BrowserScope, agent: *engine.Agent, traversable: *BrowsingContext, owner: host_overrides.Owner, name: []const u8) (engine.SystemTimeZoneError || error{AlreadyInEffect})!void {
    const top = traversable.getTop();
    const overrides = &top.host_overrides;
    if (name.len == 0) return clear(scope, agent, top, owner);
    if (overrides.time_zone) |*now| {
        if (std.mem.eql(u8, now.slice(), name)) return;
        if (overrides.time_zone_owner != owner) return error.AlreadyInEffect;
    }
    const zone = TimeZoneName.of(name) orelse return error.InvalidTimeZone;
    try engine.setSystemTimeZone(agent, top.tabScope() orelse return error.OutOfMemory, name);
    overrides.setTimeZone(owner, zone);
    tellWorkers(scope, top, zone);
}

/// The machine's time zone is the tab's again, if `owner` had set another.
pub fn clear(scope: *runtime.BrowserScope, agent: *engine.Agent, traversable: *BrowsingContext, owner: host_overrides.Owner) void {
    const top = traversable.getTop();
    if (owner == 0 or top.host_overrides.time_zone_owner != owner) return;
    top.host_overrides.setTimeZone(0, null);
    if (top.tabScope()) |tab| engine.setSystemTimeZone(agent, tab, null) catch |err| switch (err) {
        // No name is asked for, and nothing is made to go back.
        error.InvalidTimeZone, error.OutOfMemory => {},
    };
    tellWorkers(scope, top, null);
}

/// The tab's workers: the Browser's own, and the shared ones that its Profile runs
/// (SharedWorkerManager.Home) with those that they started.
fn tellWorkers(scope: *runtime.BrowserScope, top: *BrowsingContext, zone: ?TimeZoneName) void {
    const own = scope.existing(WorkerRegistry);
    if (own) |registry| registry.setTimeZoneOfTab(top.id, zone);
    const manager = scope.existing(SharedWorkerManager) orelse return;
    const home = manager.home orelse return;
    const profiles = home.scope.existing(WorkerRegistry) orelse return;
    if (profiles != own) profiles.setTimeZoneOfTab(top.id, zone);
}
