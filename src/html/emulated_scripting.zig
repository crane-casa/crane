//! A client switches the scripts of a tab off (CDP Emulation.
//! setScriptExecutionDisabled, which Playwright's `javaScriptEnabled: false` and
//! Puppeteer's `setJavaScriptEnabled(false)` send; GitHub #1001).
//!
//! It is HTML 8.1.3.4's "the user has disabled scripting": runtime.TabScope.
//! scripting_disabled, which "scripting is enabled" asks (Document.isScriptingEnabled)
//! - for a script element, the parser, an event handler's text, `javascript:` and the
//! `scripting` media feature - and the engine before it calls back
//! (protocol_callbacks.zig `realmRunnable`), as Blink's IsCallbackFunctionRunnable does.
//! From here on no script and no callback of the pages runs, on the page that is there
//! too; jobs of promises that settle meanwhile do, in Chrome 160 as well. The client's
//! own evaluations run, and what its isolated worlds listen for.
//!
//! An event handler's text (`onclick="..."`) that a page was parsed with meanwhile works
//! once the scripts are on again: HTML compiles it for its first event, and asks then
//! ("getting the current value of the event handler" step 3). Chrome asks as it parses, and
//! such a handler is dead until the next page: half of the page's scripts would be on.

const html_core = @import("html_core");
const dom = @import("dom");
const runtime = @import("runtime");

const BrowsingContext = html_core.window.browsing_context.BrowsingContext;

/// One client more has switched the scripts of `traversable`'s tab off, or
/// (`disabled` false) one that had has them on again: they run while none has. On the
/// Browser's window thread.
pub fn setDisabled(traversable: *BrowsingContext, disabled: bool) void {
    const top = traversable.getTop();
    const tab = top.tabScope() orelse return;
    const was = tab.scripting_disabled != 0;
    if (disabled) tab.scripting_disabled += 1 else tab.scripting_disabled -= 1;
    if ((tab.scripting_disabled != 0) == was) return;
    // The answers that are kept: the media values of the tab's documents, and that a
    // realm's callbacks run.
    top.host_overrides.mediaInputMoved();
    const document: *runtime.Instance = @ptrCast(@alignCast(top.getActiveDocument() orelse return));
    dom.document_activity.changed(document.ctx);
    // `matchMedia('(scripting)')` hears of it at the next update of the rendering.
    dom.update_the_rendering.requestFrame(document);
}
