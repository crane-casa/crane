//! Implementation for the NavigatorOnLine mixin (HTML 8.10.1.3):
//! onLine, shared by Navigator and WorkerNavigator.

const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const reported = html.navigator_reports;
const NavigatorOnLine = interfaces.NavigatorOnLine;

pub const State = NavigatorOnLine.State;

pub const ImplError = error{
    NotImplemented,
};

pub const InternalState = struct {};

/// onLine (HTML 8.10.1.3), a direct member: a tab's network state as CDP's Network.overrideNetworkState and
/// emulateNetworkConditions set it, in its windows and in its workers (html.emulated_network), else true.
pub fn direct_onLine(navigator: *const runtime.Instance) bool {
    if (reported.tabOverrides(navigator.ctx)) |overrides| return !overrides.network_state_offline;
    return !html.worker_host.isOffLine(navigator.ctx);
}
