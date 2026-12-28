//! Whether a client has taken a tab off line (CDP Network.overrideNetworkState and
//! emulateNetworkConditions, which Playwright's `setOffline()` and Puppeteer's
//! `setOfflineMode()` send): what navigator.onLine says in every window of the tab and in
//! the workers that its pages started, dedicated, nested and shared (GitHub #1688). What
//! their requests come to is another matter (html_core.window.host_overrides
//! `network_rules`).
//!
//! HTML 8.10.1.3: "When the value that would be returned by the navigator.onLine attribute
//! of a Window or WorkerGlobalScope changes from true to false, the user agent must queue a
//! global task on the networking task source given the relevant global object to fire an
//! event named offline at the Window or WorkerGlobalScope object", and `online` the other
//! way. Safari does so (WebKit WorkerMessagingProxy::notifyNetworkStateChange, asked as
//! WebKit 27.2). Chrome 160 gives its workers the value and no event (Blink's
//! NetworkStateNotifier is the renderer process's), and Firefox 162 neither. A service
//! worker is of no tab here, as for the time zone (emulated_region.zig): it has what its own
//! DevTools sessions say.

const runtime = @import("runtime");
const html_core = @import("html_core");
const registriesOf = @import("emulated_region.zig").registriesOf;

const BrowsingContext = html_core.window.browsing_context.BrowsingContext;
const Owner = html_core.window.host_overrides.Owner;

/// `traversable`'s tab is off line from here, as `owner` says, or on line again (HostOverrides
/// .setNetworkStateOffline). Its workers hear of it. Whether that changed it: the caller
/// tells its windows then. On the window thread of the Browser whose `scope` it is.
pub fn setOffLine(scope: *runtime.BrowserScope, traversable: *BrowsingContext, owner: Owner, off_line: bool) bool {
    const top = traversable.getTop();
    if (!top.host_overrides.setNetworkStateOffline(owner, off_line)) return false;
    for (registriesOf(scope)) |registry| if (registry) |r| r.setTabOffLine(top.id, off_line);
    return true;
}
