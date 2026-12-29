//! Global Privacy Control (specs/w3c/gpc.md): one bit with which a person asks that
//! their data be not sold or shared. The preference is the Browser's
//! (fetch.network.NetworkContext.privacyControl); a page has what it was as the page
//! began to load, for as long as it stands: "gpcAtNavigation", section 3.2.
//!
//! It is kept by the page's Window, and not by its navigable as the specification has
//! it: a page that Back brings from the back/forward cache is the one that began then.
//! Its frames, and the dedicated workers that it starts, have the page's.
//!
//! A shared worker and a service worker are no one page's. They have the preference of
//! this moment: "When that preference changes, the user agent SHOULD restart the
//! worker", for which nobody has to be stopped here (docs/deviations.md).

const runtime = @import("runtime");
const browser_state = @import("browser_state.zig");
const global_settings = @import("global_settings.zig");

/// What the person asks now, of the Browser that `realm` is in.
pub fn preferenceOf(realm: runtime.Context) bool {
    const network = browser_state.networkOf(realm) orelse return false;
    return network.privacyControl();
}

/// `navigator.globalPrivacyControl` in `global`, and whether its requests say `Sec-GPC`:
/// a Window's top-level page's, a dedicated worker's owner's. On its thread.
pub fn ofGlobal(global: *runtime.Instance) bool {
    const settings = global_settings.of(global) orelse return preferenceOf(global.ctx);
    const read = settings.privacy_control orelse return preferenceOf(global.ctx);
    return read(global);
}

pub fn ofRealm(realm: runtime.Context) bool {
    const record = realm.getRealm() orelse return preferenceOf(realm);
    return ofGlobal(@ptrCast(@alignCast(record.global_object orelse return preferenceOf(realm))));
}

/// What a navigation of `navigable` begins with, and its request says: a page's own is
/// the preference now, and a frame's is its page's.
pub fn atNavigationOf(navigable: *browser_state.BrowsingContext, realm: runtime.Context) bool {
    const top = navigable.getTop();
    if (top == navigable) return preferenceOf(realm);
    const window = top.getActiveWindow() orelse return preferenceOf(realm);
    return ofGlobal(@ptrCast(@alignCast(window)));
}

/// The page whose Window is `window` began to load with `asked`: before any script of it.
pub fn began(window: *runtime.Instance, asked: bool) void {
    const settings = global_settings.of(window) orelse return;
    if (settings.began_with_privacy_control) |set| set(window, asked);
}
