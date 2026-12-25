//! What a style read of a navigable's document reads outside its style engine
//! and its document (GitHub #598): where each value lives, and what it was
//! when the reads the engine's ReadProof holds were validated. A read
//! answered before anything is prepared (engine.provenRead) reads the live
//! values through it and compares, instead of finding each one again through
//! the realm, its tab and its Window.
//!
//! The values are read at their source, never reported: a writer that says
//! nothing cannot make a proof stale, which a counter each writer must move
//! can (the platform's preferences and screen are answered new before their
//! event's task runs; the quirks mode has three writers, the scripting flag
//! four).
//!
//! What keeps each pointer alive, checked by `holds` before it reads one -
//! a document can outlive its tab, its Window and its frame, held by
//! another page's script:
//! - `registry` is in the tab's frame clock, a slot of its TabScope, which
//!   ends with the tab's record (TabScope.close). The realm of a live Window
//!   retains the scope and names it (ContextData.tab_scope, cleared at the
//!   Window's end), so the scope is read through the realm, and the slot
//!   lives while it is not closed.
//! - `focus_visible_revision` is in the tab's top-level browsing context,
//!   which its Window holds until its end (BrowsingContext.holdForWindow).
//!   Before that end the tab's end has destroyed its document and every
//!   document framed in it, whatever holds them.
//! - `layout_inputs` and `browser` are the Browser's, which every realm it
//!   made ends before.
//! Debug builds find each again and check.

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const runtime = @import("runtime");
const platform = @import("platform");
const document_state = @import("../document_state.zig");
const MediaStamp = @import("../kept_media.zig").MediaStamp;
const Registry = @import("../animations/registry.zig").Registry;

pub const ReadEnvironment = struct {
    /// The document's default view.
    window: *runtime.Instance,
    /// Whether the document is a child navigable's: its container and its
    /// viewport are asked at each read (engine.frameHolds) - its viewport is
    /// its container's box in its parent's layout, which no counter names.
    framed: bool,
    /// Navigables.layout_inputs: the viewport, the host's overrides, the
    /// reported screen, which Window is active.
    layout_inputs: *const u64,
    /// BrowsingContext.focus_visible_revision.
    focus_visible_revision: *const u64,
    /// The realm's tab: what `registry` lives in. Compared before it is
    /// read; the realm retains the one it names.
    tab: *const runtime.TabScope,
    /// The tab's animations.
    registry: *Registry,
    /// The Browser's platform, for its preferences, its screen and its
    /// environment variables; null without one.
    browser: ?*platform.BrowserPlatform,
    /// What the media values the active sheets were chosen with were built
    /// from (kept_media).
    media: MediaStamp,

    /// Whether the document of `state`, of `realm`, still shows the window
    /// these are of in the tab they are of, and its media values' inputs are
    /// where they were. True: the pointers may be read.
    pub fn holds(self: *const ReadEnvironment, state: *const document_state.InternalState, realm: runtime.Context) bool {
        if (state.destroyed or state.default_view != self.window) return false;
        const tab = realm.tab_scope orelse return false;
        if (tab != self.tab or tab.closed) return false;
        if (self.layout_inputs.* != self.media.layout_inputs) return false;
        // HTML 8.1.3.4 "scripting is enabled", as Document.isScriptingEnabled
        // for a document with a view.
        if ((state.scripting_enabled and !state.active_sandboxing_flags.scripts and tab.scripting_disabled == 0) != self.media.scripting) return false;
        const browser = self.browser orelse return true;
        if (!MediaStamp.samePreferences(self.media.preferences, platform.userPreferences(browser))) return false;
        const screen = self.media.screen orelse return true;
        return MediaStamp.sameScreen(screen, platform.screenInfo(browser));
    }

    /// The document's environment variables' revision (hooks.
    /// environmentRevision).
    pub fn variablesRevision(self: *const ReadEnvironment) u64 {
        const browser = self.browser orelse return 0;
        return platform.cssEnvironmentRevision(browser, self.tab.id);
    }

    /// Debug: these are where a lookup finds them now.
    pub fn check(self: *const ReadEnvironment, found: ?ReadEnvironment) void {
        if (builtin.mode != .debug) return;
        const now = found orelse invariant.fail(@src(), "a proven style read of a document no read can be proven for");
        invariant.assert(self.window == now.window and self.framed == now.framed and self.layout_inputs == now.layout_inputs and self.focus_visible_revision == now.focus_visible_revision and
            self.registry == now.registry and self.browser == now.browser and self.tab == now.tab and self.media.eql(now.media), @src());
    }
};
