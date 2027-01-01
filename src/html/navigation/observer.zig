//! A Browser's navigation observer: the one listener told each navigation
//! milestone of its navigables, at the spec step, on the Browser's window
//! thread (lane life1; the CDP design tmp/plans/cdp-part1-design.md section
//! 3.3, N2-N5, agreed with lanes cdph and cdpt through the integrator,
//! 2026-11-21).
//!
//! A generic host hook, not a CDP one: a host that shows navigation progress,
//! an automation protocol (CDP's Page and Network events: frameStartedLoading,
//! frameNavigated, lifecycleEvent, the Page.navigate reply), a test. There is
//! ONE slot per Browser (`Navigables.observer`): the Browser sets its own
//! dispatcher there and fans out to its listeners. Nobody observing costs one
//! null check per milestone.
//!
//! The observer is told synchronously, inside the step. It must not run
//! script, re-enter navigation or free anything the milestone borrows: it
//! records, or enqueues work for later. Everything a milestone carries is
//! BORROWED for the call.
//!
//! Identities: `navigable_id` is the navigable's browsing context id (a
//! top-level traversable's is its TabId; CDP derives its frame ids from it).
//! `navigation_id` is navigate step 7's navigation ID - CDP's loaderId, and
//! its navigation request's requestId - 0 for a document no navigation made
//! (an initial about:blank). A document is named by identity and slab
//! generation, never dereferenced by the observer: a document the observer
//! saw committed carries its navigation id from then on (N4) - the observer
//! keys its own documents, so a Document carries no field for it.
//!
//! The hold point (N3, CDP's waitForDebuggerOnStart): a tab that a host holds
//! (`hold_first_navigation`) begins no navigation before `release`. Where it
//! waits is `Hold`'s, and Chrome's: a target that the client made at
//! WillStartRequest, where TargetHandler's throttle defers it, and a tab that a
//! page opened before anything of its navigation, on its empty first document,
//! which answers the client meanwhile (GitHub #1245). window.open() waits for
//! the second in its caller's script (`waitWhileHeld`).
const std = @import("std");
const browsing_context = @import("../window/browsing_context.zig");

const Navigables = browsing_context.Navigables;
pub const NotRestoredReasons = @import("not_restored_reasons.zig").NotRestoredReasons;

/// Who started a navigation (HTML navigate's user involvement "browser UI",
/// or a document - a script, a link, a form, a frame's element).
pub const Initiator = enum { browser_ui, document };

/// What in a document asked for a navigation (Blink's ClientNavigationReason;
/// CDP Page.frameRequestedNavigation).
pub const Reason = enum {
    /// Script: location's, navigation.navigate(), an attribute of the frame's.
    script,
    hyperlink,
    form_get,
    form_post,
    /// A declarative refresh, of a meta element or of the Refresh header.
    meta_refresh,
    header_refresh,
    /// window.open().
    window_open,
    /// location.reload() and history.go(0).
    reload,
};

/// What a started navigation is to the session history.
pub const StartKind = enum {
    /// To a URL: a new entry, or one in place of the current one.
    navigate,
    /// To the document of an entry that a traversal goes to.
    traverse,
    /// To the current entry's again.
    reload,
};

/// What a navigation's response makes, decided when it is ready to commit.
pub const ReadyOutcome = enum {
    /// A document, which becomes the navigable's active document.
    document,
    /// A network error: an error document is committed (HTML "display
    /// inline content"); `error_text` says why.
    network_error,
    /// A 204 or 205: no document, the navigable keeps the one it has.
    no_document,
    /// A response handed to external software (a download): no document.
    download,
};

/// How a same-document navigation moved (HTML "URL and history update
/// steps", "navigate to a fragment", a same-document traversal, the
/// navigation API's intercept). `open`: document.open() gave the document the
/// URL of the one that called it, which is no navigation, and is
/// `document_opened` next.
pub const SameDocumentKind = enum { fragment, push, replace, traverse, intercept, open };

/// Why a started navigation ended without committing.
pub const AbortReason = enum {
    /// A later navigation of the navigable replaced it.
    superseded,
    /// Stopped (window.stop(), the browser's stop, a traversal's update-only
    /// change) or ended with nothing to commit.
    stopped,
    /// Its beforeunload was canceled.
    canceled_by_beforeunload,
    /// Its navigable went (removed, closed, its Browser ended).
    navigable_gone,
    /// A policy refused it before its request, and nothing commits
    /// ([ruling capi1-13], GitHub #532): the navigation rate limit (HTML
    /// navigate step 12, "allowed to perform a navigation or history
    /// update"), a web page's navigation to a file: URL, a frame's
    /// self-referential navigation. The first two are refused before the
    /// navigation started: their `aborted` comes with no `started`, and no
    /// `stopped_loading` follows (HTML's step 12 likewise reports WebDriver
    /// BiDi "navigation failed" for a navigation BiDi never heard started).
    /// A policy whose answer is an error document - CSP, frame-ancestors,
    /// X-Frame-Options, COEP and CORP, mixed content: a network error the
    /// navigation commits ("create navigation params by fetching") - is
    /// `ready_to_commit` network_error then `committed`, not an abort; a
    /// navigation sandboxing refuses (navigate step 6.2) never exists.
    blocked,
};

/// Who made a top-level traversable.
pub const CreatedBy = enum { host, page };

/// Where a navigable's first navigation waits for the host.
pub const Hold = enum {
    /// It does not wait.
    none,
    /// Once it has begun, before its fetch.
    before_fetch,
    /// Before it begins.
    before_start,
};

/// Why a document was committed - Blink's CommitReason
/// (third_party/blink/renderer/core/loader/frame_loader_types.h, BSD). Only
/// a regular commit is a page load for what a browser keeps per page:
/// Blink's DocumentLoader::DidCommitNavigation returns before
/// probe::DidCommitLoad and Page::DidCommitLoad (which clears the page's
/// console message storage) for every other reason.
pub const CommitKind = enum {
    /// A navigation's document - a response, an error page, about:blank or
    /// srcdoc navigated to (kRegular).
    regular,
    /// A navigable's initial about:blank document, made with it
    /// (kInitialization).
    initialization,
    /// A javascript: URL's String result replacing the navigable's document
    /// ("navigate to a javascript: URL" step 13; kJavascriptUrl).
    javascript_url,
    /// An XSLT transformation's result replacing an XML document (kXSLT).
    /// Crane runs no XSLT processing instruction yet (xml-stylesheet loads
    /// CSS only), so nothing commits one; the kind is named for the host
    /// that reads it when one does.
    xslt,
};

/// A document, by identity and slab generation: compared, never
/// dereferenced by the observer.
pub const DocumentRef = struct {
    document: *anyopaque,
    generation: u64,
};

/// A network quiet milestone's document and when its quiet began: the
/// process's monotonic clock in nanoseconds (platform.monotonicNow), the
/// timestamp CDP's lifecycleEvent carries.
pub const NetworkQuiet = struct {
    document: DocumentRef,
    at_ns: i64,
};

/// One milestone of one navigable.
pub const Milestone = struct {
    navigable_id: u64,
    /// Navigate step 7's navigation ID (CDP's loaderId); 0 when no
    /// navigation is involved.
    navigation_id: u64 = 0,
    event: Event,
};

pub const Event = union(enum) {
    /// A cross-document navigation started loading: past its navigate event,
    /// before beforeunload and its fetch (CDP frameStartedLoading, and
    /// frameRequestedNavigation for one a document started). A traversal's
    /// or reload's population is one too, and so is a traversal to a document
    /// that the back/forward cache shows again, which fetches nothing: its
    /// `committed` and `stopped_loading` have the navigation's id.
    /// `reason`: of one that a document asked for.
    started: struct { url: []const u8, initiator: Initiator, kind: StartKind = .navigate, reason: Reason = .script },
    /// A started navigation's request starts: past its beforeunload (a
    /// traversal's or reload's population had its own before it started),
    /// before its fetch and before a held target's wait for the debugger.
    /// Chrome's DidStartNavigation point: Navigator::Navigate runs the
    /// beforeunload handler first and calls NavigationRequest::
    /// BeginNavigation from its answer, then StartNavigation tells the
    /// delegate (content/browser/renderer_host/navigator.cc,
    /// navigation_request.cc; chromium/src 65b1b80ff52b), and the DevTools
    /// throttle that waits for the debugger acts later, at WillStartRequest.
    /// From here until the navigation commits or ends, CDP holds the
    /// commands a page answers (devtools/held_commands.zig). Every
    /// navigation that reports it reports `committed` or `aborted` after.
    request_started,
    /// Its response is in and decided, before anything unloads (CDP
    /// Page.navigate's reply: loaderId, errorText, isDownload). `body`: for
    /// the `.download` outcome only - HTML "load a document"'s "handing the
    /// resource off to external software" - the response's whole body, for a
    /// host that is that software and says so (`Observer.takes_downloads`;
    /// GitHub #465: the CLI prints a text/markdown answer as served, [ruling
    /// md1-11]): the response waits until it has arrived. "" for every other
    /// host, whose downloads go to their files as they come (html.downloads),
    /// and for every other outcome. BORROWED for the call, as every field: a
    /// host copies what it keeps. Nothing of it reaches the page.
    ready_to_commit: struct { url: []const u8, outcome: ReadyOutcome, status: u16 = 0, mime_type: []const u8 = "", error_text: []const u8 = "", body: []const u8 = "" },
    /// The new document is its Window's associated Document and the
    /// navigable's active document, before its parser runs a script (CDP
    /// executionContextsCleared, lifecycleEvent init/commit, frameNavigated).
    /// Also an initial about:blank document, with navigation_id 0, and a
    /// document the back/forward cache shows again (`restored`; its own id is
    /// the one of the navigation that made it, not this one's). `kind` says
    /// why the document was made (a restored one was made before: its kind is
    /// `regular` and means nothing). `not_restored`: a traversal loaded a
    /// top-level document again, and this is why the back/forward cache had
    /// none to show (HTML's not restored reasons of the entry; nothing in it
    /// when nobody knows); null for every other commit.
    committed: struct { url: []const u8, document: DocumentRef, mime_type: []const u8, error_page: bool = false, restored: bool = false, kind: CommitKind = .regular, not_restored: ?*const NotRestoredReasons = null },
    /// The document that the back/forward cache shows again has been told
    /// so: its pageshow listeners have run, and its frames' (HTML "reactivate
    /// a document"). Every restore reports it, whatever those listeners did,
    /// unless they closed its navigable. (CDP frameNavigated, type
    /// BackForwardCacheRestore: Blink's InspectorPageAgent::
    /// DidRestoreFromBackForwardCache.)
    reactivated: struct { document: DocumentRef },
    /// A tab that a page opened stays at its initial about:blank: nothing gave
    /// it another address (window.open() with none, or with about:blank). Told
    /// once, as that document's load begins, for nothing navigates; `url` is the
    /// document's. (CDP frameNavigated: Chrome loads such a tab with another
    /// about:blank, which commits there and then.)
    stayed: struct { url: []const u8, document: DocumentRef },
    /// A same-document navigation updated the URL (CDP
    /// navigatedWithinDocument). One of kind `intercept` goes on until the
    /// navigation API's event is done, and the navigable has then
    /// `stopped_loading`. `traverses`: a traversal's, intercepted or not.
    /// `reason`: of a step to a place in the page that the page asked for.
    same_document: struct { url: []const u8, kind: SameDocumentKind, initiator: Initiator = .document, traverses: bool = false, reason: ?Reason = null },
    /// A document's declarative refresh has begun to wait, and `started` follows
    /// `delay_ms` later, with this `reason` - or `refresh_given_up`, where the
    /// page is stopped (CDP frameScheduledNavigation: Blink's
    /// HttpRefreshScheduler). Another document's `committed` ends it too.
    refresh_scheduled: struct { url: []const u8, delay_ms: u64, reason: Reason },
    refresh_given_up,
    /// A document asked for a javascript: URL, whose script runs in the document
    /// that is there: it is over once its task has run.
    script_address: struct { url: []const u8, reason: Reason },
    /// A started navigation ended without committing (CDP loadingFailed) -
    /// or, never reported `started`, one refused before it started
    /// (AbortReason.blocked), and one that a host asked for and was told the ID
    /// of (navigate_steps.Outcome) that ended before it started.
    aborted: struct { reason: AbortReason },
    /// A document's DOMContentLoaded fired (HTML "the end" step 6).
    dom_content_loaded: struct { document: DocumentRef },
    /// A document's load fired (HTML "the end" step 9).
    load: struct { document: DocumentRef },
    /// Something of the document was first seen, and something of its content (Paint Timing 5.3.2; dom.paint_timing), at the moment `at_ns` on the Browser's
    /// clock. Each once for the document's life, in this order (CDP lifecycleEvent firstPaint and firstContentfulPaint, and the trace events of these names).
    painted: struct { document: DocumentRef, what: enum { first, contentful }, at_ns: i64 },
    /// A larger text or picture of it was first seen than each before (Largest Contentful Paint 4.2; dom.largest_paint), the `index`th, counted from 1. Told only
    /// where a script or a client asked for the largest paint of the page. `element`: BORROWED for the call.
    largest_painted: struct { document: DocumentRef, element: *anyopaque, size: u32, index: u32, is_picture: bool, at_ns: i64 },
    /// The document's network has been almost quiet - no more than two of
    /// its fetches in flight, its icon's aside - for 500 ms (idleness.zig, Blink's
    /// IdlenessDetector: LocalFrame::NetworkBecameAlmostIdle; CDP
    /// lifecycleEvent networkAlmostIdle, Puppeteer's networkidle2). Once
    /// for the document's life; not for a document that no navigation's
    /// DOMContentLoaded or a host's wait started its detector for. Comes
    /// when the check finds it, which may be later than the 500 ms; `at_ns`
    /// is when the quiet began (GitHub #529).
    network_almost_idle: NetworkQuiet,
    /// The same with none of its fetches in flight (LocalFrame::
    /// NetworkBecameIdle; CDP lifecycleEvent networkIdle, Puppeteer's
    /// networkidle0). After network_almost_idle when both are due at once.
    network_idle: NetworkQuiet,
    /// The navigable is done loading: its document's load has run and no
    /// navigation of it is in flight, or a navigation - one that the
    /// navigation API intercepted too - ended with nothing left loading (CDP
    /// frameStoppedLoading). With a navigation_id: the traversal's that a
    /// restore ended.
    stopped_loading,
    /// A navigable was made: a child navigable (parent_id set), or a
    /// top-level traversable (opener_id: the tab its opener is in, null for
    /// noopener or a host-made one; opened_by: who opened it, noopener or
    /// not; created_by). A page-made traversable's `url` is
    /// where its first navigation goes - the window open steps' urlRecord, a
    /// hyperlink's or form's URL - known where "the rules for choosing a
    /// navigable" make it; "about:blank" when it stays on its initial
    /// document, and for a host-made one, whose host knows its own (GitHub
    /// #535). BORROWED for the call.
    navigable_created: struct { parent_id: ?u64 = null, opener_id: ?u64 = null, opened_by: ?browsing_context.OpenedBy = null, created_by: CreatedBy = .page, url: []const u8 = "about:blank" },
    /// A tab is being closed, and its documents are unloaded next, those of its
    /// frames first (HTML "definitely close" step 3.2): their listeners run, and
    /// what was theirs ends.
    unloading,
    /// They have been: what follows, until `navigable_destroyed`, takes apart
    /// what no script or user meets again.
    unloaded,
    /// A navigable is gone - after its close steps: its documents unloaded
    /// and destroyed. Never sent while the navigable still runs. Each one of
    /// the Browser's is told once, children first. `with`: the document of
    /// this navigable had it, or had a frame that did, and went for good - it
    /// was left, or the back/forward cache let it go; null for one whose own
    /// container was removed, or its container's frame, and for a tab.
    navigable_destroyed: struct { with: ?u64 = null },
    /// document.open() ran the document open steps on the navigable's
    /// active document - no navigation: its URL may now be the entry
    /// document's (CDP Page.documentOpened and lifecycleEvent init; Blink's
    /// FrameLoader::DidExplicitOpen -> probe::DidOpenDocument).
    document_opened: struct { url: []const u8, document: DocumentRef },
};

/// The Browser's observer (`Navigables.observer`).
pub const Observer = struct {
    context: *anyopaque,
    notify: *const fn (context: *anyopaque, milestone: *const Milestone) void,
    /// Whether the navigable's navigation must wait until `release`, and where
    /// (N3: a target created paused - CDP waitForDebuggerOnStart - holds its
    /// first navigation). Asked as each navigation begins, and again before its
    /// fetch, for as long as the navigable is paused. Null never holds.
    hold_first_navigation: ?*const fn (context: *anyopaque, navigable_id: u64) Hold = null,
    /// Run the host's messages, and nothing else, until navigable
    /// `navigable_id` is held no longer: for a script of tab `opener`, which
    /// opened it. It ends too when one of the two tabs is to be closed. The
    /// messages may run script. Null does not wait.
    wait_while_held: ?*const fn (context: *anyopaque, navigable_id: u64, opener: u64) void = null,
    /// Whether the host is the external software that HTML hands a download
    /// to: `ready_to_commit` has the whole body of one then, and Crane saves
    /// none. Null never is.
    takes_downloads: ?*const fn (context: *anyopaque) bool = null,
};

/// Tell `navigables`' observer, if it has one.
pub fn notify(navigables: ?*const Navigables, milestone: Milestone) void {
    const list = navigables orelse return;
    const observer = list.observer orelse return;
    observer.notify(observer.context, &milestone);
}

/// Whether `navigables`' observer holds navigable `navigable_id`'s
/// navigation, and where.
pub fn holds(navigables: ?*const Navigables, navigable_id: u64) Hold {
    const list = navigables orelse return .none;
    const observer = list.observer orelse return .none;
    const hold = observer.hold_first_navigation orelse return .none;
    return hold(observer.context, navigable_id);
}

/// Wait in a script of tab `opener` until navigable `navigable_id`, which it
/// has opened, is held no longer (`Observer.wait_while_held`). Script may run.
pub fn waitWhileHeld(navigables: ?*const Navigables, navigable_id: u64, opener: u64) void {
    if (holds(navigables, navigable_id) == .none) return;
    const observer = navigables.?.observer.?;
    if (observer.wait_while_held) |wait| wait(observer.context, navigable_id, opener);
}

/// Whether `navigables`' observer takes the downloads of their navigations.
pub fn takesDownloads(navigables: ?*const Navigables) bool {
    const observer = (navigables orelse return false).observer orelse return false;
    const takes = observer.takes_downloads orelse return false;
    return takes(observer.context);
}

/// Resume what navigable `navigable_id` has held (CDP
/// Runtime.runIfWaitingForDebugger): each navigation, and the load of an
/// initial about:blank that it stays at, goes on from a task of its event
/// loop. The window thread.
pub fn release(navigables: *Navigables, navigable_id: u64) void {
    @import("dom").navigables.resumeHeldNavigations(navigables, navigable_id);
}
