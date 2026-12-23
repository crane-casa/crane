//! Implementation for the NavigatorID mixin (HTML 8.9.1.1):
//! appCodeName, appName, appVersion, platform, product, productSub,
//! userAgent, vendor, vendorSub, oscpu, and taintEnabled, shared by
//! Navigator and WorkerNavigator.

const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const reported = @import("html").navigator_reports;
const user_agent = @import("fetch").internal.user_agent;
const platform = @import("platform");
const NavigatorID = interfaces.NavigatorID;

pub const State = NavigatorID.State;

pub const ImplError = error{
    NotImplemented,
};

pub const InternalState = struct {};

// Direct members (codegen direct_members.zig): the text each names, borrowed from what says it.

/// appCodeName: "Must return the string "Mozilla"."
pub fn direct_appCodeName(_: *const runtime.Instance) []const u8 {
    return "Mozilla";
}

/// appName: "Must return the string "Netscape"."
pub fn direct_appName(_: *const runtime.Instance) []const u8 {
    return "Netscape";
}

/// appVersion, of the environment default `User-Agent` value of this's relevant settings object (its Browser's).
pub fn direct_appVersion(navigator: *const runtime.Instance) []const u8 {
    const network = dom.browser_state.networkOf(navigator.ctx) orelse return user_agent.app_version;
    return network.appVersion();
}

pub fn direct_platform(navigator: *const runtime.Instance) []const u8 {
    return reported.platform(navigator.ctx);
}

/// product: "Must return the string "Gecko"."
pub fn direct_product(_: *const runtime.Instance) []const u8 {
    return "Gecko";
}

/// productSub, in the Chrome and WebKit compatibility modes.
pub fn direct_productSub(_: *const runtime.Instance) []const u8 {
    return "20030107";
}

pub fn direct_userAgent(navigator: *const runtime.Instance) []const u8 {
    return reported.userAgent(navigator.ctx);
}

/// vendor.
/// DEVIATION, by the user's ruling of 2026-11-21 7:32 PM ET: Crane returns
/// its own name, "Crane", in place of Chrome mode's "Google Inc.".
pub fn direct_vendor(_: *const runtime.Instance) []const u8 {
    return "Crane";
}

/// vendorSub: "Must return the empty string."
pub fn direct_vendorSub(_: *const runtime.Instance) []const u8 {
    return "";
}

/// oscpu ([Exposed=Window]).
pub fn direct_oscpu(_: *const runtime.Instance) []const u8 {
    return platform.identity.oscpu.slice();
}

/// Operation: taintEnabled (HTML 8.9.1.1, [Exposed=Window]).
pub fn call_taintEnabled(instance: *runtime.Instance) anyerror!bool {
    _ = instance;
    return error.NotImplemented;
}
