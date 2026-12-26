//! What a click on a hyperlink does, for the four elements that make one: HTML's `a` and
//! `area`, MathML's `a`, which has HTML's activation behaviour, and SVG's. Their impls
//! find out whether there is a hyperlink, and come here with it.
//!
//! What the user asks for with the click is the user agent's to say. HTML names one wish,
//! "the user has expressed a preference to download the hyperlink"; the other, a tab of
//! its own, is in no step, and every browser grants it.

const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const user_activation = @import("user_activation.zig");

const Instance = runtime.Instance;
const MouseEvent = interfaces.MouseEvent;

/// The activation behaviour of `subject`, an element of HTML's or of MathML's with an href,
/// for the click `event`. `saves`: it has a download attribute.
pub fn activate(subject: *Instance, event: *Instance, saves: bool) void {
    // 4.6.7: following it sends the element's pings, before the navigation starts (Blink's
    // HTMLAnchorElement::NavigateToHyperlink).
    @import("hyperlink_auditing.zig").audit(subject);
    // Steps 4-7: "Let userInvolvement be event's user navigation involvement", or "browser
    // UI" where the user prefers a download. "If element has a download attribute, or" in
    // that case, "download the hyperlink created by element ... with userInvolvement".
    const prefers_download = prefersDownload(event);
    if (prefers_download or saves) {
        const involvement = if (prefers_download) .browser_ui else user_activation.userNavigationInvolvement(event);
        if (dom.navigables.downloadHyperlink(subject, involvement)) return;
    }
    follow(subject, event);
}

/// "Otherwise, follow the hyperlink created by element": where the click asks for it. SVG's
/// `a` has no more than this.
pub fn follow(subject: *Instance, event: *Instance) void {
    dom.navigables.followHyperlink(subject, if (prefersNewTab(event)) .browser_ui else user_activation.userNavigationInvolvement(event));
}

/// Whether the user prefers a download: a click with the alt key, and with none that asks
/// for a window or a tab. As in Chrome (Blink's NavigationPolicyFromEventModifiers) and in
/// Safari; Firefox has a preference for it, which is off (browser.altClickSave).
fn prefersDownload(event: *Instance) bool {
    if (!isUsersClick(event) or (MouseEvent.get_button(event) catch 0) != 0) return false;
    if (!(MouseEvent.get_altKey(event) catch false)) return false;
    return !(MouseEvent.get_shiftKey(event) catch true) and !(MouseEvent.get_ctrlKey(event) catch true) and !(MouseEvent.get_metaKey(event) catch true);
}

/// Whether the user asks for the hyperlink in a tab of its own: a click with the platform's
/// command key - Meta on a Mac, Control elsewhere - or with Shift, or one of the middle
/// button, which is an auxclick (GitHub #1260). As in Chrome 160 (Blink's
/// NavigationPolicyFromEventModifiers; wpt-results/lanes/cmds1/evidence/popups/
/// newtab-chrome160.txt), in Firefox (BrowserUtils.whereToOpenLink) and in Safari. Shift
/// asks for a window rather than a tab, which are one here.
fn prefersNewTab(event: *Instance) bool {
    if (!isUsersClick(event)) return false;
    if ((MouseEvent.get_button(event) catch 0) == 1 or (MouseEvent.get_shiftKey(event) catch false)) return true;
    return if (@import("user_input.zig").commandKeyIsMeta()) MouseEvent.get_metaKey(event) catch false else MouseEvent.get_ctrlKey(event) catch false;
}

fn isUsersClick(event: *Instance) bool {
    return user_activation.userNavigationInvolvement(event) == .activation and event.implements(MouseEvent.State);
}
