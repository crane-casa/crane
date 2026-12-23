//! Implementation for the NavigatorOnLine mixin (HTML 8.9.1.5):
//! onLine, shared by Navigator and WorkerNavigator.

const runtime = @import("runtime");
const interfaces = @import("interfaces");
const reported = @import("html").navigator_reports;
const NavigatorOnLine = interfaces.NavigatorOnLine;

pub const State = NavigatorOnLine.State;

pub const ImplError = error{
    NotImplemented,
};

pub const InternalState = struct {};

/// onLine (HTML 8.9.1.5), a direct member: a tab's network state as CDP's Network.overrideNetworkState and
/// emulateNetworkConditions set it, else true.
pub fn direct_onLine(navigator: *const runtime.Instance) bool {
    const overrides = reported.tabOverrides(navigator.ctx) orelse return true;
    return !overrides.network_state_offline;
}
