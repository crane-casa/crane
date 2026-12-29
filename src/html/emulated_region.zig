//! The time zone and the locale that a client gives a tab in the place of the
//! machine's (CDP Emulation.setTimezoneOverride, which Playwright's `timezoneId` and
//! Puppeteer's `emulateTimezone()` send, GitHub #718; Emulation.setLocaleOverride,
//! Playwright's `locale`, GitHub #1306): what script of the tab takes for them, in
//! every realm of it and in the workers that its pages start.
//!
//! The scope is Gecko's, which gives every window of the tab the two, and its
//! dedicated and shared workers (docshell/base/BrowsingContext.cpp
//! DidSet(IDX_TimezoneOverride), DidSet(IDX_LanguageOverride);
//! dom/workers/WorkerPrivate.cpp UpdateTimezoneOverrideInternal). Blink's are its
//! renderer process's (third_party/blink/renderer/core/timezone/
//! timezone_controller.cc, core/inspector/locale_controller.cc), and so those of
//! every page and worker that happens to be in it - a popup, and not a service
//! worker; WebKit's are its web process's, given as it starts. A service worker is of
//! no tab here either ([ruling cmds1-1]).
//!
//! `document.lastModified` stays the machine's, as in Chrome 160, Firefox 162 and
//! WebKit 27.2, and so does a date control's calendar.

const std = @import("std");
const engine = @import("engine");
const runtime = @import("runtime");
const html_core = @import("html_core");
const SharedWorkerManager = @import("shared_worker_manager.zig").SharedWorkerManager;
const WorkerRegistry = @import("worker_registry.zig").WorkerRegistry;

const BrowsingContext = html_core.window.browsing_context.BrowsingContext;
const host_overrides = html_core.window.host_overrides;
const RegionName = host_overrides.RegionName;

/// Whether the engine can do it (engine.capabilities).
pub const has_time_zones = engine.capabilities.system_time_zone != .unsupported;
pub const has_locales = engine.capabilities.default_locale != .unsupported;

/// `name` is the time zone of `traversable`'s tab, as `owner` says; an empty one gives
/// the machine's back, where `owner` had set another. Another owner's stays, and
/// `error.AlreadyInEffect` says so - unless `name` is the one in force, which is no
/// change (Blink's InspectorEmulationAgent::setTimezoneOverride). On the window
/// thread of the Browser whose `scope` and `agent` they are.
pub fn setTimeZone(scope: *runtime.BrowserScope, agent: *engine.Agent, traversable: *BrowsingContext, owner: host_overrides.Owner, name: []const u8) (engine.SystemTimeZoneError || error{AlreadyInEffect})!void {
    const top = traversable.getTop();
    const overrides = &top.host_overrides;
    if (name.len == 0) return clearTimeZone(scope, agent, top, owner);
    if (overrides.region.time_zone) |*now| {
        if (std.mem.eql(u8, now.slice(), name)) return;
        if (overrides.time_zone_owner != owner) return error.AlreadyInEffect;
    }
    const zone = RegionName.of(name) orelse return error.InvalidTimeZone;
    try engine.setSystemTimeZone(agent, top.tabScope() orelse return error.OutOfMemory, name);
    overrides.setTimeZone(owner, zone);
    giveWorkers(scope, top.id, .{ .region = top.host_overrides.region });
}

/// The machine's time zone is the tab's again, if `owner` had set another.
pub fn clearTimeZone(scope: *runtime.BrowserScope, agent: *engine.Agent, traversable: *BrowsingContext, owner: host_overrides.Owner) void {
    const top = traversable.getTop();
    if (owner == 0 or top.host_overrides.time_zone_owner != owner) return;
    top.host_overrides.setTimeZone(0, null);
    if (top.tabScope()) |tab| engine.setSystemTimeZone(agent, tab, null) catch |err| switch (err) {
        // No name is asked for, and nothing is made to go back.
        error.InvalidTimeZone, error.OutOfMemory => {},
    };
    giveWorkers(scope, top.id, .{ .region = top.host_overrides.region });
}

/// `setTimeZone`, of the locale. While another owner's is in force, whatever is asked
/// for is `error.AlreadyInEffect`: the same one and an empty one too (Blink's
/// LocaleController::SetLocaleOverride).
pub fn setLocale(scope: *runtime.BrowserScope, agent: *engine.Agent, traversable: *BrowsingContext, owner: host_overrides.Owner, name: []const u8) (engine.DefaultLocaleError || error{AlreadyInEffect})!void {
    const top = traversable.getTop();
    const overrides = &top.host_overrides;
    if (overrides.region.locale != null and overrides.locale_owner != owner) return error.AlreadyInEffect;
    if (name.len == 0) return clearLocale(scope, agent, top, owner);
    const locale = RegionName.of(name) orelse return error.InvalidLocale;
    try engine.setDefaultLocale(agent, top.tabScope() orelse return error.OutOfMemory, name);
    overrides.setLocale(owner, locale);
    giveWorkers(scope, top.id, .{ .region = top.host_overrides.region });
}

/// The machine's locale is the tab's again, if `owner` had set another.
pub fn clearLocale(scope: *runtime.BrowserScope, agent: *engine.Agent, traversable: *BrowsingContext, owner: host_overrides.Owner) void {
    const top = traversable.getTop();
    if (owner == 0 or top.host_overrides.locale_owner != owner) return;
    top.host_overrides.setLocale(0, null);
    if (top.tabScope()) |tab| engine.setDefaultLocale(agent, tab, null) catch |err| switch (err) {
        // As in clearTimeZone.
        error.InvalidLocale, error.OutOfMemory => {},
    };
    giveWorkers(scope, top.id, .{ .region = top.host_overrides.region });
}

/// `given` is for the workers of the tab `tab`, wherever they are: among the Browser's own,
/// among the shared ones that its Profile runs (SharedWorkerManager.Home) with those that they
/// started, and in other processes (SharedWorkerManager.Away).
pub fn giveWorkers(scope: *runtime.BrowserScope, tab: u64, given: WorkerRegistry.Given) void {
    const own = scope.existing(WorkerRegistry);
    if (own) |registry| registry.give(tab, null, given);
    const manager = scope.existing(SharedWorkerManager) orelse return;
    if (manager.home) |home| if (home.scope.existing(WorkerRegistry)) |registry| if (registry != own) registry.give(tab, null, given);
    if (manager.away) |away| away.give(away.context, tab, given);
}
