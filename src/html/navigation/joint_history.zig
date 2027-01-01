//! A traversable navigable's session history (HTML 7.4.1), flattened: every
//! session history entry of the traversable and of its descendant navigables
//! in one list, each tagged with its navigable and its step
//! (history_entries.zig, which finds them).
//!
//! Spec: https://html.spec.whatwg.org/multipage/browsing-the-web.html#session-history
//!
//! The spec nests a child navigable's entries in the document state of the
//! document it is in ("nested histories"). Here they are in the one list too,
//! and a record for each child navigable (`NestedHistory`) says which document
//! state lists it. So "get session history entries" of a
//! navigable is the entries tagged with it, and "get all used history steps"
//! is every entry's step. The entries of a frame outlive its navigable when
//! its document goes: the document that the state gets next - a traversal's
//! back to it, a reload's - gives them to the frame that is the same one
//! (`NestedHistory`, `takeUp`).
//!
//! Each entry also carries what the navigation API reads (HTML 7.2.6): its
//! navigation API key and ID, its navigation API state, and its document
//! state's origin, serialized, which decides the contiguous same-origin run
//! of entries `navigation.entries()` shows.
//!
//! What a document's script reads of the session history - its History
//! object's length and index, and its navigation API's entry list and
//! current entry - is its navigable's `View`, and History, Navigation and
//! NavigationHistoryEntry read only that. HTML keeps these per document and
//! writes them only at given moments ("update document for history step
//! application" steps 3-4 and 6, "apply the history step" step 18, the URL
//! and history update steps, "initialize/update the navigation API
//! entries"), so a leaving document keeps seeing the history it last saw
//! while the traversable's history moves on. One view per navigable is one
//! per document here: only a navigable's active document - the fully active
//! one - reads its history (the History members throw, and the navigation
//! API has entries and events disabled, for any other).
//!
//! A view is the history as it is when it is read, but while a traversal holds
//! it (`holdView`): then it is what it was as the traversal began. So a change
//! of the history writes no view: the length and the index are asked for, and
//! the entry list is written when it is read or held and one of the
//! navigable's own entries has changed since the last time. (Each change
//! wrote every view until GitHub #943: a page's frames, at each of theirs, went
//! over every entry of every page the tab had shown.)
//! docs/lessons/architecture-the-order-of-a-history-update-is-observable-
//! only-through-each-documents-view.md has why there are views.
//!
//! Synchronous navigations (lane nav2 E): "the URL and history update steps"
//! and "navigate to a fragment" make their new entry the navigable's ACTIVE
//! session history entry at once (`navigateSameDocument`), but the entry is
//! LISTED - given a step, in the joint history's steps and every traversal
//! endpoint - only by "finalize a same-document navigation" on the traversal
//! queue (`finalizeSameDocument`). Until then it is a PENDING entry: in
//! `entries`, flagged, with no meaningful step; `entryById`, `activeEntry`,
//! `currentEntry` and the state-wide setters see it; `entryAt`, `usedSteps`,
//! `stepByDelta` and `lengthAndIndex` do not. A navigable's pending entries
//! form a FIFO chain (see `finalizeSameDocument`). The views read the
//! history as the pending entries will make it once listed
//! (`shownLengthAndIndex`, `writeApiView`), so what script reads moves at once;
//! only the traversal endpoints wait.
//!
//! Engine-free: documents are opaque, and a state is bytes (the
//! StructuredSerializeForStorage wire format, or a primitive), with the
//! serialization's engine-free attachments sidecar when it has one.

const std = @import("std");
const history_entries = @import("history_entries.zig");
const HistoryEntries = history_entries.HistoryEntries;
const Allocator = std.mem.Allocator;

/// A policy container, as a document state's history policy container keeps
/// one (Fetch's: CSP list, referrer policy).
pub const PolicyContainer = @import("fetch").internal.PolicyContainer;
pub const NotRestoredReasons = @import("not_restored_reasons.zig").NotRestoredReasons;
pub const NotRestoredReason = @import("not_restored_reasons.zig").Reason;
pub const ReferrerPolicy = @import("fetch").internal.ReferrerPolicy;

/// Whether a document whose referrer policy is `policy` hides its URL from
/// the navigation API of the documents after it: "no-referrer" or "origin".
pub fn protectsUrl(policy: ReferrerPolicy) bool {
    return policy == .no_referrer or policy == .origin;
}

extern "c" fn getentropy(buf: [*]u8, len: usize) c_int;

/// Serialized state: a primitive, a string, or the engine's serialization of
/// an object - "StructuredSerializeForStorage" output. Owned by the entry.
pub const SerializedState = union(enum) {
    undefined,
    null,
    boolean: bool,
    number: f64,
    string: []u8,
    /// A serialization whose records are all inline.
    bytes: []u8,
    /// A serialization with an attachments sidecar: a file-backed Blob or
    /// File in the state is a handle there - its retained file.BlobData -
    /// and not its bytes, so its file is read only when script reads the
    /// deserialized File (lane blobsync1). The records name the sidecar's
    /// handles by index: these bytes deserialize only with it.
    attached: Attached,

    /// `bytes` and one reference to the serialization's attachments sidecar,
    /// both owned. Each copy of a state (`clone`) holds a reference of its
    /// own, and lets it go with its `deinit`: the entry's when its state is
    /// replaced, when it is pruned, and when the traversable's session
    /// history ends. The sidecar is engine-free and holds no realm, so an
    /// entry keeps it after its document is gone - "restore the history
    /// object state" (HTML 7.4.6.2) reads the entry's state into a later
    /// document's realm, a File on the same file ([ruling blobsync1-1]:
    /// Gecko's nsStructuredCloneContainer keeps the BlobImpls,
    /// StructuredCloneData::WriteIPCParams sending them with the state,
    /// dom/ipc/StructuredCloneData.cpp, firefox ee23a38e8518; WebKit's
    /// FrameState.sessionStateObject carries the SerializedScriptValue and
    /// its blob handles, WebKit/WebProcess/WebCoreSupport/
    /// SessionStateConversion.cpp, WebKit ba8d19ff9f74; Chrome's
    /// HistoryItem::Create(PageState), core/loader/history_item.cc, keeps
    /// wire bytes only, and V8ScriptValueDeserializer::GetBlobDataHandle
    /// then fails - "never succeeded with blobs", V8ScriptValueSerializer::
    /// AttachBlob, chromium a2f044cad5e0 - a limitation, not a choice; the
    /// spec keeps the state whole). The last reference to a file's BlobData
    /// releases its platform token, which the Browser's end does before its
    /// platform state: the session history goes with its tab, and every tab
    /// and context before html.platform_state.destroy (Browser.deinit).
    pub const Attached = struct {
        bytes: []u8,
        /// The sidecar - a runtime.SerializedAttachments, which html_core
        /// cannot name (it imports no runtime) - held through `sidecar`.
        attachments: *anyopaque,
        sidecar: *const Sidecar,
    };

    /// How a state holds its sidecar: thread-safe retain and release, which
    /// never touch an engine (navigation_entries makes these states).
    pub const Sidecar = struct {
        retain: *const fn (attachments: *anyopaque) void,
        release: *const fn (attachments: *anyopaque) void,
    };

    pub fn deinit(self: *SerializedState, allocator: Allocator) void {
        switch (self.*) {
            .string => |s| allocator.free(s),
            .bytes => |b| allocator.free(b),
            .attached => |a| {
                allocator.free(a.bytes);
                a.sidecar.release(a.attachments);
            },
            else => {},
        }
        self.* = .null;
    }

    pub fn clone(self: SerializedState, allocator: Allocator) !SerializedState {
        return switch (self) {
            .string => |s| .{ .string = try allocator.dupe(u8, s) },
            .bytes => |b| .{ .bytes = try allocator.dupe(u8, b) },
            .attached => |a| blk: {
                const bytes = try allocator.dupe(u8, a.bytes);
                a.sidecar.retain(a.attachments);
                break :blk .{ .attached = .{ .bytes = bytes, .attachments = a.attachments, .sidecar = a.sidecar } };
            },
            else => self,
        };
    }
};

/// URL Fragment Text Directives 3.3.1 "directive state": "holds the value of the fragment directive at the time the session history entry was created".
/// Entries that share one have its id; 0, without a value, is that of an entry which no directive came to.
pub const DirectiveState = struct {
    id: u64 = 0,
    value: ?[]const u8 = null,
};

/// A session history entry.
pub const Entry = struct {
    /// Unique among this history's entries, for the engine to hold across
    /// turns (the navigation that repopulates an entry).
    id: u64,
    /// The navigable it belongs to (a browsing context's id).
    navigable: u64,
    step: u32,
    /// Its URL, serialized. Owned.
    url: []u8,
    /// What was behind the `:~:` of its URL. Owned.
    directive: DirectiveState = .{},
    /// Entries sharing a document state - a document and the pushState or
    /// fragment entries on it - share this.
    document_state: u64,
    /// The document state's document, or null once it is gone.
    document: ?*anyopaque,
    /// Classic history API state (history.state).
    state: SerializedState = .null,
    /// Navigation API state (navigation.currentEntry.getState()), initially
    /// the serialization of undefined.
    api_state: SerializedState = .undefined,
    /// Navigation API key - shared with the entries a "replace" put in its
    /// place - and ID, each a random UUID.
    api_key: [36]u8 = undefined,
    api_id: [36]u8 = undefined,
    /// Its document state's origin, serialized. Owned.
    origin: []u8 = &.{},
    /// The document state's resource when it is a string: an iframe srcdoc
    /// document's markup, which a traversal loads again rather than the
    /// srcdoc attribute's current value. Owned.
    resource: ?[]u8 = null,
    /// It had such markup, and the history was told without it: a tab's next
    /// page, where one ended, has that of the pages that were nearest
    /// (devtools/held_tab.zig). The attribute's current value stands in for it.
    markup_left_out: bool = false,
    /// The document state's about base URL (HTML "document state"): the
    /// initiator's document base URL snapshotted when the navigation to
    /// about:srcdoc or about:blank started, restored on back/forward traversal
    /// even if the parent's base URL changed in the meantime (whatwg/html#9506).
    /// Shared by the entries of the document state, each holding its own copy.
    /// Owned.
    about_base_url: ?[]u8 = null,
    /// The document state's initiator origin and request referrer (HTML
    /// "document state"), serialized: what the navigation that populated it
    /// sent, which a traversal that populates it again sends too ("create
    /// navigation params by fetching" step 3: the request's origin is the
    /// document state's initiator origin, its referrer the document state's
    /// request referrer). Shared by the entries of the document state, each
    /// holding its own copy. Owned.
    initiator_origin: ?[]u8 = null,
    request_referrer: ?[]u8 = null,
    /// The document state's history policy container: the policy container
    /// its document was made with, when the document's URL "requires storing
    /// the policy container in history" (an about: or data: URL) - for a
    /// traversal back to it ("determining navigation params policy
    /// container" step 1). Shared by the entries of the document state, each
    /// holding its own clone. Owned.
    history_policy_container: ?PolicyContainer = null,
    /// "Scroll restoration mode" is "manual".
    scroll_restoration_manual: bool = false,
    /// "Scroll position data": the viewport's scroll position (x, y) when
    /// the entry was last left; null until then. Of the restorable scrollable
    /// regions it has the viewport alone, as Chrome's and Safari's have, read
    /// and written through the Window's scroll position.
    scroll_position: ?[2]f64 = null,
    /// Its document's referrer policy was "no-referrer" or "origin" when the
    /// document went (`forgetDocument`): a NavigationHistoryEntry for it,
    /// read from another document, has a null url (HTML
    /// NavigationHistoryEntry url getter step 4, as the browsers key it - see
    /// forgetDocument). Shared by the entries of the document state.
    protect_url: bool = false,
    /// What the navigation that committed its document state's document
    /// recorded for that document's navigation.activation - on one entry of
    /// the state (`setActivation`). Owned.
    activation: ?*Activation = null,
    /// The document state's not restored reasons (HTML "document state"
    /// item): why its document was not kept in the back/forward cache, built
    /// when it was unloaded as a top-level traversable's active document
    /// (`setNotRestoredReasons`). The document a back/forward traversal
    /// makes for the state reports them. Shared by the entries of the
    /// document state, each holding its own copy. Owned.
    not_restored_reasons: ?NotRestoredReasons = null,
    /// Its document came from a GET of an HTTP(S) URL answered 200: what the
    /// back/forward cache keeps (Blink's eligibility, BackForwardCacheImpl
    /// CanStoreDocument: kHTTPStatusNotOK, kSchemeNotHTTPOrHTTPS,
    /// kHTTPMethodNotGET). Recorded at the commit; shared by the entries of
    /// the document state.
    keepable_response: bool = false,
    /// A synchronous navigation made it its navigable's active entry and its
    /// "finalize a same-document navigation" has not listed it yet: it has
    /// no step in the joint history (`step` means nothing until then; see
    /// the file comment).
    pending: bool = false,
    /// A pending entry's history handling: a push - which clears the forward
    /// history when it is listed - or a replace of the entry whose id is
    /// `pending_replaces`.
    pending_push: bool = false,
    pending_replaces: u64 = 0,
    /// A pending top-level push the browser itself made (a "browser UI"
    /// fragment navigation: CDP Page.navigate, the address bar): the
    /// transition its step's record takes when it is listed - typed, or
    /// the one Page.navigate named - in place of a page's link
    /// (`setPendingTransition`). Null for every other entry.
    pending_transition: ?NavigationEntryRecord.Transition = null,
    /// HTML "persisted user state" (implementation-defined): its document's
    /// form control states when the document was left - "save persisted
    /// state" step 2 (html.forms.form_state, dom.saved_form_state's bytes),
    /// which a back/forward traversal back to the entry gives the document
    /// it makes. Owned.
    persisted_user_state: ?[]u8 = null,
    /// This entry introduced its step: the browser's record of the step
    /// (`NavigationEntryRecord` - user agent data, recorded, never
    /// consulted). Null on every other entry. Owned.
    navigation_entry: ?NavigationEntryRecord = null,
    /// The last step it is its navigable's entry at: the entry of a replace
    /// that took the place of one step alone, between steps the replaced
    /// entry goes on in (`replacesStepAlone`). Null for every other entry,
    /// which is its navigable's until the navigable's next one.
    until: ?u32 = null,
    /// A pending entry of a navigable's initial about:blank document that
    /// stands in for the entry of the nested history its navigable took up
    /// (`takeUp`), until a navigation of the navigable commits.
    stands_in: bool = false,
    /// `HistoryEntries.version` as what is told of it last changed (`HistoryEntries.changed`).
    version: u64 = 0,
    /// Where the history has it (`HistoryEntries`).
    links: history_entries.Links = .{},

    pub fn deinit(self: *Entry, allocator: Allocator) void {
        if (self.navigation_entry) |*record| record.deinit(allocator);
        if (self.persisted_user_state) |bytes| allocator.free(bytes);
        allocator.free(self.url);
        if (self.directive.value) |value| allocator.free(value);
        self.state.deinit(allocator);
        self.api_state.deinit(allocator);
        allocator.free(self.origin);
        if (self.resource) |r| allocator.free(r);
        if (self.about_base_url) |u| allocator.free(u);
        self.dropInitiator(allocator);
        self.dropHistoryPolicyContainer();
        self.dropActivation(allocator);
        self.dropNotRestoredReasons(allocator);
    }

    /// Whether `step` is one of the steps the entry can be its navigable's
    /// at: from its own on, or that one alone (`until`). Not whether it is
    /// listed (`pending`), nor whether a later entry has the step.
    pub fn showsAt(self: *const Entry, step: u32) bool {
        if (self.step > step) return false;
        return if (self.until) |last| step <= last else true;
    }

    fn dropInitiator(self: *Entry, allocator: Allocator) void {
        if (self.initiator_origin) |o| allocator.free(o);
        if (self.request_referrer) |r| allocator.free(r);
        self.initiator_origin = null;
        self.request_referrer = null;
    }

    fn dropNotRestoredReasons(self: *Entry, allocator: Allocator) void {
        if (self.not_restored_reasons) |*reasons| reasons.deinit(allocator);
        self.not_restored_reasons = null;
    }

    fn dropHistoryPolicyContainer(self: *Entry) void {
        if (self.history_policy_container) |*container| container.deinit();
        self.history_policy_container = null;
    }

    fn dropActivation(self: *Entry, allocator: Allocator) void {
        const activation = self.activation orelse return;
        activation.deinit(allocator);
        allocator.destroy(activation);
        self.activation = null;
    }

    /// A copy of the entry in `allocator` as `Saved` keeps it, past its
    /// document: no document and no activation (both its document's). A
    /// state with an attachments sidecar is kept as null: its sidecar's file
    /// handles end with their Browser's platform state
    /// (`SerializedState.Attached`), which a saved history outlives - as
    /// Chrome's PageState keeps wire bytes only, whose blobs never
    /// deserialize again (V8ScriptValueSerializer::AttachBlob, chromium
    /// a2f044cad5e0). Not pending, whatever the entry is: `ahead` says so itself.
    fn cloneSaved(self: *const Entry, allocator: Allocator) !Entry {
        var copy: Entry = .{
            .id = self.id,
            .navigable = self.navigable,
            .step = self.step,
            .url = &.{},
            .document_state = self.document_state,
            .document = null,
            .api_key = self.api_key,
            .api_id = self.api_id,
            .scroll_restoration_manual = self.scroll_restoration_manual,
            .scroll_position = self.scroll_position,
            .protect_url = self.protect_url,
            .keepable_response = self.keepable_response,
            .until = self.until,
            .markup_left_out = self.markup_left_out,
        };
        errdefer copy.deinit(allocator);
        copy.url = try allocator.dupe(u8, self.url);
        if (self.directive.value) |value| copy.directive = .{ .id = self.directive.id, .value = try allocator.dupe(u8, value) };
        copy.origin = try allocator.dupe(u8, self.origin);
        copy.state = try savedState(self.state, allocator);
        copy.api_state = try savedState(self.api_state, allocator);
        if (self.resource) |r| copy.resource = try allocator.dupe(u8, r);
        if (self.about_base_url) |u| copy.about_base_url = try allocator.dupe(u8, u);
        if (self.initiator_origin) |o| copy.initiator_origin = try allocator.dupe(u8, o);
        if (self.request_referrer) |r| copy.request_referrer = try allocator.dupe(u8, r);
        if (self.history_policy_container) |*container| copy.history_policy_container = try container.clone(allocator);
        if (self.persisted_user_state) |bytes| copy.persisted_user_state = try allocator.dupe(u8, bytes);
        if (self.navigation_entry) |record| copy.navigation_entry = try record.clone(allocator);
        if (self.not_restored_reasons) |*reasons| copy.not_restored_reasons = try reasons.clone(allocator);
        return copy;
    }

    /// `reason` joins the entry's not restored reasons, about the document of
    /// node `node` of their tree (NotRestoredReasons.recordEviction). An
    /// entry whose unload built none (out of memory) gets a root with its
    /// URL.
    fn addNotRestoredReason(self: *Entry, allocator: Allocator, node: ?u32, reason: NotRestoredReason) !void {
        if (self.not_restored_reasons == null) {
            var root: NotRestoredReasons = .{};
            errdefer root.deinit(allocator);
            root.url = try allocator.dupe(u8, self.url);
            root.reasons = &.{};
            root.children = try allocator.alloc(NotRestoredReasons, 0);
            self.not_restored_reasons = root;
        }
        try self.not_restored_reasons.?.recordEviction(allocator, node, reason);
    }

    fn savedState(state: SerializedState, allocator: Allocator) !SerializedState {
        return switch (state) {
            .attached => .null,
            else => state.clone(allocator),
        };
    }
};

/// HTML "nested history": what a document state keeps of one child navigable
/// of its document. The entries themselves are the history's, tagged with
/// `navigable`.
///
/// HTML's has an id and no more: it "will later contain ways to identify a
/// child navigable across reloads" (7.4.1.2). Until it does, a traversal back
/// to a page gives its frames their src again, and the steps they had made
/// are Backs that do nothing (whatwg/html#12872, open). Every browser has a
/// way ([ruling str652-54]; docs/deviations.md):
/// - Blink a unique name, made of the frame's name, or with none of its
///   ancestors' names and how many siblings it found (third_party/blink/
///   common/unique_name/unique_name_helper.cc); a frame made while script
///   runs gets a random one and is never found again. A new frame of a
///   document a history navigation commits is sent to the entry of its name
///   (content/renderer/render_frame_impl.cc BeginNavigation,
///   history_subframe_unique_names_).
/// - Gecko the frame's place among its siblings (CanonicalBrowsingContext::
///   GetChildSHEntry), "dynamically added" frames apart, whose entries go
///   with their document (RemoveDynEntriesFromActiveSessionHistoryEntry).
/// - WebKit the frame's name or its place among all of the page's frames with
///   no name of their own (FrameTree::uniqueName, FrameLoader::
///   loadChildHistoryItemIntoFrame).
///
/// Here: the name, and with none the place among the frames that the parser
/// made in the document (`FramePlace`). A place alone, Gecko's, gives a page
/// that put its named frames in another order the wrong contents; a count of
/// every sibling, Blink's, moves with each frame that script made meanwhile.
/// The entries of a frame that script made go with its document, as Gecko's:
/// nothing can take them up again, and the steps they leave in Blink are Backs
/// that show the same page.
pub const NestedHistory = struct {
    /// HTML's id: the navigable it belongs to, whose tag its entries carry -
    /// once the navigable has gone with its document (`JointHistory.left`)
    /// only a tag, until a frame of the state's next document takes the
    /// history up.
    navigable: u64,
    /// The document state whose nested histories it is one of.
    document_state: u64,
    /// `FrameIdentity`'s, as the navigable was made. The name is owned.
    name: []u8,
    place: FramePlace,

    pub fn deinit(self: *NestedHistory, allocator: Allocator) void {
        allocator.free(self.name);
    }

    fn clone(self: *const NestedHistory, allocator: Allocator) !NestedHistory {
        var copy = self.*;
        copy.name = try allocator.dupe(u8, self.name);
        return copy;
    }
};

/// How a child navigable is known to be the one that an earlier document of
/// its container's document state had (`NestedHistory`), read as it is made.
pub const FrameIdentity = struct {
    /// Its target name, its container's name attribute; "" for none.
    /// BORROWED for the call.
    name: []const u8 = "",
    place: FramePlace = .{ .frame = 0 },
};

/// Where a child navigable's container came from.
pub const FramePlace = union(enum) {
    /// Script was running as it was inserted.
    by_script,
    /// The parser inserted it, an iframe or a frame, after so many others in
    /// its document.
    frame: u32,
    /// An object or an embed, after so many others: counted apart, for its
    /// navigable is made when its resource has come, between two iframes or
    /// after both.
    embedded: u32,
};

/// USER AGENT DATA: a traversable's session history kept past its documents -
/// what Chrome's NavigationController keeps of a tab whose renderer crashed,
/// and a revived tab starts with (GH #420; lane crash420 B3, [rulings
/// crash420-7, -8]): the traversable's own entries, and the nested histories
/// of its frames (GH #449), which its documents take up again as they are
/// loaded. Saved by `save` on the crashed tab's Browser, restored by `restore`
/// into the new tab's. Owned, in the allocator it was saved with.
pub const Saved = struct {
    /// The entries in list order, each a `Entry.cloneSaved` copy.
    entries: []Entry,
    /// The nested histories whose entries are among them.
    nested: []NestedHistory,
    /// The traversable's navigable, the tag of its own entries.
    top: u64,
    /// The current session history step.
    current_step: u32,
    /// The id the next entry takes: `restore` keeps every id, and the new
    /// history's entries continue past them.
    next_id: u64,

    pub fn deinit(self: *Saved, allocator: Allocator) void {
        for (self.entries) |*entry| entry.deinit(allocator);
        allocator.free(self.entries);
        self.entries = &.{};
        for (self.nested) |*record| record.deinit(allocator);
        allocator.free(self.nested);
        self.nested = &.{};
    }

    /// What is described, as `save` would have saved it as its page crashed: the documents
    /// have gone, and those of the traversable's say so (`JointHistory.save`).
    pub fn of(allocator: Allocator, described: *const Description) !Saved {
        var entries: std.ArrayListUnmanaged(Entry) = .empty;
        errdefer {
            for (entries.items) |*entry| entry.deinit(allocator);
            entries.deinit(allocator);
        }
        try entries.ensureTotalCapacity(allocator, described.entries.len);
        for (described.entries) |*given| {
            var entry = try given.copied(allocator);
            errdefer entry.deinit(allocator);
            if (given.navigable == described.top and given.has_document) try entry.addNotRestoredReason(allocator, 0, .renderer_crashed);
            entries.appendAssumeCapacity(entry);
        }
        var nested: std.ArrayListUnmanaged(NestedHistory) = .empty;
        errdefer {
            for (nested.items) |*record| record.deinit(allocator);
            nested.deinit(allocator);
        }
        try nested.ensureTotalCapacity(allocator, described.nested.len);
        for (described.nested) |record| nested.appendAssumeCapacity(.{ .navigable = record.navigable, .document_state = record.document_state, .name = try allocator.dupe(u8, record.name), .place = record.place });
        const saved_nested = try nested.toOwnedSlice(allocator);
        errdefer {
            for (saved_nested) |*record| record.deinit(allocator);
            allocator.free(saved_nested);
        }
        return .{ .entries = try entries.toOwnedSlice(allocator), .nested = saved_nested, .top = described.top, .current_step = described.current_step, .next_id = described.next_id };
    }

    /// It again, for the process of the tab's next page.
    pub fn describe(self: *const Saved, arena: Allocator) Allocator.Error!Description {
        const entries = try arena.alloc(Described, self.entries.len);
        for (self.entries, entries) |*entry, *out| out.* = try .of(entry, arena);
        const nested = try arena.alloc(Description.DescribedNested, self.nested.len);
        for (self.nested, nested) |*record, *out| out.* = .{ .navigable = record.navigable, .document_state = record.document_state, .name = record.name, .place = record.place };
        return .{ .entries = entries, .nested = nested, .top = self.top, .current_step = self.current_step, .listed_step = self.current_step, .next_id = self.next_id };
    }

    /// The traversable's saved current entry: "get the target history entry"
    /// at the current step, as `JointHistory.entryAt` has it.
    fn currentIndex(self: *const Saved) ?usize {
        var best: ?usize = null;
        for (self.entries, 0..) |*entry, i| {
            if (entry.navigable != self.top or !entry.showsAt(self.current_step)) continue;
            if (best == null or entry.step >= self.entries[best.?].step) best = i;
        }
        return best;
    }

    /// Every entry but the current one goes, which stays at the current
    /// step with its record: the browser prunes a crashed tab's history -
    /// CDP's Page.resetNavigationHistory, Chrome's NavigationController::
    /// PruneAllButLastCommitted, which needs no renderer - as
    /// `JointHistory.pruneAllButCurrent` prunes a live one. Its frames'
    /// entries go too: the reload that revives the tab gives its frames their
    /// src in place of them. Out of memory, nothing changes.
    pub fn pruneToCurrent(self: *Saved, allocator: Allocator) void {
        const current = self.currentIndex() orelse return;
        const kept = allocator.alloc(Entry, 1) catch return;
        // The step's record is with the entry that introduced it.
        if (self.entries[current].navigation_entry == null or self.entries[current].step != self.current_step) {
            for (self.entries) |*entry| {
                if (entry.step != self.current_step or entry.navigation_entry == null) continue;
                std.mem.swap(?NavigationEntryRecord, &self.entries[current].navigation_entry, &entry.navigation_entry);
                break;
            }
        }
        kept[0] = self.entries[current];
        kept[0].step = self.current_step;
        kept[0].until = null;
        for (self.entries, 0..) |*entry, i| if (i != current) entry.deinit(allocator);
        allocator.free(self.entries);
        self.entries = kept;
        for (self.nested) |*record| record.deinit(allocator);
        allocator.free(self.nested);
        self.nested = &.{};
    }
};

/// A traversable's session history as another process may be told of it (GitHub #691): plain
/// data, whose texts are the described history's or stand in the arena that it was
/// made with. `Saved.of` is the history again.
///
/// The browser's process holds each tab's at every moment, as Chrome's NavigationController,
/// Firefox's SessionHistoryEntry in the parent and WebKit's WebBackForwardList in the UI process
/// do: a page's process may end without a word, and the tab is made again with its history.
pub const Description = struct {
    /// In list order; each the browser may keep on its own, by its id.
    entries: []const Described,
    nested: []const DescribedNested,
    top: u64,
    current_step: u32,
    /// The step whose entry the browser lists as the current one (`navigationEntries`): that of a
    /// traversal which waits for its page, already.
    listed_step: u32,
    next_id: u64,

    pub const DescribedNested = struct { navigable: u64, document_state: u64, name: []const u8, place: FramePlace };
};

/// One entry of a `Description`.
pub const Described = struct {
    id: u64,
    navigable: u64,
    step: u32,
    until: ?u32,
    url: []const u8,
    document_state: u64,
    /// It has its document: the page that is shown, or one that the back/forward cache keeps.
    has_document: bool,
    state: State,
    api_state: State,
    api_key: [36]u8,
    api_id: [36]u8,
    origin: []const u8,
    resource: ?[]const u8,
    markup_left_out: bool,
    about_base_url: ?[]const u8,
    initiator_origin: ?[]const u8,
    request_referrer: ?[]const u8,
    policy_container: ?PolicyContainer.Description,
    scroll_restoration_manual: bool,
    scroll_position: ?[2]f64,
    protect_url: bool,
    keepable_response: bool,
    persisted_user_state: ?[]const u8,
    record: ?Record,
    not_restored_reasons: ?*const NotRestoredReasons,

    /// `SerializedState`, whose attachments end with their process (`Entry.cloneSaved`).
    pub const State = union(enum) {
        undefined,
        null,
        boolean: bool,
        number: f64,
        string: []const u8,
        bytes: []const u8,

        fn of(state: *const SerializedState) State {
            return switch (state.*) {
                .undefined => .undefined,
                .null, .attached => .null,
                .boolean => |b| .{ .boolean = b },
                .number => |n| .{ .number = n },
                .string => |s| .{ .string = s },
                .bytes => |b| .{ .bytes = b },
            };
        }

        fn copied(self: State, allocator: Allocator) Allocator.Error!SerializedState {
            return switch (self) {
                .undefined => .undefined,
                .null => .null,
                .boolean => |b| .{ .boolean = b },
                .number => |n| .{ .number = n },
                .string => |s| .{ .string = try allocator.dupe(u8, s) },
                .bytes => |b| .{ .bytes = try allocator.dupe(u8, b) },
            };
        }
    };

    /// `NavigationEntryRecord`.
    pub const Record = struct {
        id: u64,
        title: []const u8,
        transition: NavigationEntryRecord.Transition,
        user_typed_url: []const u8,

        fn of(record: *const NavigationEntryRecord) Record {
            return .{ .id = record.id, .title = record.title, .transition = record.transition, .user_typed_url = record.user_typed_url };
        }
    };

    fn of(entry: *const Entry, arena: Allocator) Allocator.Error!Described {
        return .{
            .id = entry.id,
            .navigable = entry.navigable,
            .step = entry.step,
            .until = entry.until,
            .url = entry.url,
            .document_state = entry.document_state,
            .has_document = entry.document != null,
            .state = .of(&entry.state),
            .api_state = .of(&entry.api_state),
            .api_key = entry.api_key,
            .api_id = entry.api_id,
            .origin = entry.origin,
            .resource = entry.resource,
            .markup_left_out = entry.markup_left_out,
            .about_base_url = entry.about_base_url,
            .initiator_origin = entry.initiator_origin,
            .request_referrer = entry.request_referrer,
            .policy_container = if (entry.history_policy_container) |*container| try container.describe(arena) else null,
            .scroll_restoration_manual = entry.scroll_restoration_manual,
            .scroll_position = entry.scroll_position,
            .protect_url = entry.protect_url,
            .keepable_response = entry.keepable_response,
            .persisted_user_state = entry.persisted_user_state,
            .record = if (entry.navigation_entry) |*record| .of(record) else null,
            .not_restored_reasons = if (entry.not_restored_reasons) |*reasons| reasons else null,
        };
    }

    /// The entry that this describes, `allocator`'s, with no document.
    fn copied(self: *const Described, allocator: Allocator) !Entry {
        var made: Entry = .{
            .id = self.id,
            .navigable = self.navigable,
            .step = self.step,
            .until = self.until,
            .url = &.{},
            .document_state = self.document_state,
            .document = null,
            .api_key = self.api_key,
            .api_id = self.api_id,
            .scroll_restoration_manual = self.scroll_restoration_manual,
            .scroll_position = self.scroll_position,
            .protect_url = self.protect_url,
            .keepable_response = self.keepable_response,
            .markup_left_out = self.markup_left_out,
        };
        errdefer made.deinit(allocator);
        made.url = try allocator.dupe(u8, self.url);
        made.origin = try allocator.dupe(u8, self.origin);
        made.state = try self.state.copied(allocator);
        made.api_state = try self.api_state.copied(allocator);
        if (self.resource) |r| made.resource = try allocator.dupe(u8, r);
        if (self.about_base_url) |u| made.about_base_url = try allocator.dupe(u8, u);
        if (self.initiator_origin) |o| made.initiator_origin = try allocator.dupe(u8, o);
        if (self.request_referrer) |r| made.request_referrer = try allocator.dupe(u8, r);
        if (self.policy_container) |*container| made.history_policy_container = try PolicyContainer.fromDescription(allocator, container);
        if (self.persisted_user_state) |bytes| made.persisted_user_state = try allocator.dupe(u8, bytes);
        if (self.record) |record| {
            const title = try allocator.dupe(u8, record.title);
            errdefer allocator.free(title);
            made.navigation_entry = .{ .id = record.id, .title = title, .transition = record.transition, .user_typed_url = try allocator.dupe(u8, record.user_typed_url) };
        }
        if (self.not_restored_reasons) |reasons| made.not_restored_reasons = try reasons.clone(allocator);
        return made;
    }
};

/// What `restore` does with the saved current entry.
pub const RestoreCurrent = enum {
    /// Restored in full, as every other entry is.
    kept,
    /// Its document state starts afresh - no classic history state, the
    /// serialization of undefined as its navigation API state, a new
    /// navigation API key and ID, no scroll position or persisted user
    /// state - for the reload that brings the tab back. Chrome 157
    /// (wpt-results/lanes/crash420/evidence/probe/result2-chrome-keys.txt):
    /// two, with history.replaceState({kept}) before the crash, reads
    /// history.state null under a new key after Page.reload, its
    /// getNavigationHistory id kept; one's and three's keys stay
    /// ([ruling crash420-8]).
    afresh,
};

/// USER AGENT DATA, NOT HTML'S: the browser's own record of one step of the
/// joint session history - what Chrome keeps on a NavigationEntry
/// (content/browser/renderer_host/navigation_entry_impl.h: title_,
/// transition_type_, user_typed_url_), one per step, and what CDP's
/// Page.getNavigationHistory lists (content/browser/devtools/protocol/
/// page_handler.cc GetNavigationHistory; src/devtools/domains/page.zig).
/// No web specification defines it and nothing web-exposed reads it: it is
/// recorded where the history changes and NEVER CONSULTED by any of HTML's
/// algorithms here - no step, entry, view or traversal decision reads it.
///
/// It sits on the entry that introduced its step (`Entry.navigation_entry`):
/// the traversable's first entry (auto_toplevel), a push's new entry. A step
/// a child navigable's navigation or a same-document navigation adds clones
/// the record of the step it was made from, as Chrome's
/// NavigationEntryImpl::CloneAndReplace copies the title, the transition
/// and the user-typed URL (a top-level same-document one as a link, or as
/// the browser's own navigation names it: typed, or Page.navigate's
/// transitionType - NavigationControllerImpl::RendererDidNavigateToNewEntry,
/// UpdateNavigationEntryDetails); a top-level cross-document commit records
/// its own (`recordNavigationEntry`); a same-document replace, and any
/// replace in a child navigable, keeps the record whole - its id and its
/// transition - with the entry that takes the replaced one's place (Chrome
/// reuses the last committed entry: ClassifyNavigation's EXISTING_ENTRY and
/// AUTO_SUBFRAME, RendererDidNavigateToExistingEntry, which leaves the
/// transition as it was); the current step's record takes the traversable's
/// document's title (`recordTitle`) and the browser's own reload
/// (`recordReload`). Recorded as Chrome 157 and 160 showed it
/// (tests/devtools/mcp1_history_test.zig, cdp450_navigation_history_test.zig).
pub const NavigationEntryRecord = struct {
    /// Chrome's NavigationEntry unique id (NavigationEntryImpl unique_id_,
    /// CDP's NavigationEntry id): the id of the session history entry that
    /// made the record - a step's first entry, a push's new entry, a
    /// top-level cross-document commit's entry, push or replace (Chrome's
    /// new NavigationEntry) - kept while the record is: a same-document
    /// replace, a child navigable's replace, a reload or a traversal changes
    /// no id (Chrome 160, wpt-results/lanes/cdp450/evidence/probe/). HTML's
    /// own entry ids do change on a replace (a new session history entry
    /// takes the replaced one's place), which is why the browser's record
    /// keeps its own.
    id: u64 = 0,
    /// The traversable's document's title while the step was current (""
    /// for none). Owned.
    title: []u8 = &.{},
    transition: Transition = .link,
    /// The URL the step's navigation was asked for (Chrome: set by
    /// CreateNavigationEntry to the URL to load, before any redirect). Owned.
    user_typed_url: []u8 = &.{},

    /// Chrome's ui::PageTransition core types a top-level step can have -
    /// the ones a page's navigations make and the ones CDP's Page.navigate
    /// can name (content/browser/devtools/protocol/page_handler.cc,
    /// PageHandler::Navigate; CDP's TransitionType names them). The subframe
    /// types are never a top-level step's (Page.navigate refuses them for a
    /// main frame).
    pub const Transition = enum { link, typed, auto_bookmark, generated, auto_toplevel, form_submit, reload, keyword, keyword_generated };

    fn deinit(self: *NavigationEntryRecord, allocator: Allocator) void {
        allocator.free(self.title);
        allocator.free(self.user_typed_url);
    }

    fn clone(self: NavigationEntryRecord, allocator: Allocator) !NavigationEntryRecord {
        const title = try allocator.dupe(u8, self.title);
        errdefer allocator.free(title);
        return .{ .id = self.id, .title = title, .transition = self.transition, .user_typed_url = try allocator.dupe(u8, self.user_typed_url) };
    }
};

/// One step as `JointHistory.navigationEntries` lists it: the step's
/// record's id (`NavigationEntryRecord.id`), the traversable's URL at the
/// step, and the step's record. Strings BORROWED from the history until it
/// changes.
pub const NavigationEntry = struct {
    id: u64,
    url: []const u8,
    title: []const u8,
    transition: NavigationEntryRecord.Transition,
    user_typed_url: []const u8,
};

/// A NavigationType.
pub const NavigationType = enum { push, replace, reload, traverse };

/// A session history entry as it was at one moment - what a
/// NavigationHistoryEntry records of it - kept after the entry itself has
/// changed or gone (a "replace" changes an entry in place). Owned strings.
pub const EntrySnapshot = struct {
    id: u64,
    navigable: u64,
    url: []u8,
    api_key: [36]u8,
    api_id: [36]u8,
    /// Its document state's origin, serialized.
    origin: []u8,

    pub fn deinit(self: *EntrySnapshot, allocator: Allocator) void {
        allocator.free(self.url);
        allocator.free(self.origin);
    }

    /// The entry it describes, for making a NavigationHistoryEntry from:
    /// borrowing this snapshot's strings, with no document and no state.
    pub fn asEntry(self: *const EntrySnapshot) Entry {
        return .{
            .id = self.id,
            .navigable = self.navigable,
            .step = 0,
            .url = self.url,
            .document_state = 0,
            .document = null,
            .api_key = self.api_key,
            .api_id = self.api_id,
            .origin = self.origin,
        };
    }
};

/// HTML "update document for history step application" step 7's inputs for
/// a new document: what the navigation API makes the document's
/// NavigationActivation from. Recorded when a cross-document navigation
/// commits the document, before any of its script runs.
pub const Activation = struct {
    navigation_type: NavigationType,
    /// previousEntryForActivation: the navigable's active entry before the
    /// navigation, as it was then. Null for none.
    previous: ?EntrySnapshot,
    /// The entry the document was activated with - "navigation's current
    /// entry" at that moment.
    entry: EntrySnapshot,

    pub fn deinit(self: *Activation, allocator: Allocator) void {
        if (self.previous) |*p| p.deinit(allocator);
        self.entry.deinit(allocator);
    }
};

/// What a cross-document commit reserves before the document it makes
/// exists: the new entry's id, navigation API key and navigation API ID -
/// HTML's targetEntry, which the pageswap event names before the old
/// document unloads.
pub const Prepared = struct {
    id: u64,
    api_key: [36]u8,
    api_id: [36]u8,
};

pub const HistoryHandling = enum { push, replace };

/// What `listCrossDocument` did: the step "apply the push/replace history
/// step" applies (targetStep), the new entry's id, and whether a push
/// cleared forward entries.
pub const ListedCrossDocument = struct {
    step: u32,
    entry: u64,
    removed: bool,
    /// What a replace took the place of: once its document has unloaded,
    /// `dropReplacedStep`.
    replaced: ?Replaced = null,

    pub const Replaced = struct { document_state: u64, step: u32 };
};

/// What `navigateSameDocument` made: its new entry's id - HTML's newEntry or
/// historyEntry - and, for a replace, the id of the entry it replaces
/// (entryToReplace).
pub const SameDocumentNavigation = struct {
    entry: u64,
    replaces: ?u64,
};

/// What `settlePending` made of what a document did with the history as it was
/// left.
pub const Settled = struct {
    /// The entry that the document showed last, by its id: in the history no more
    /// if the document added it then.
    shown: u64,
    /// The id that the document's own entry has from now on, when it wrote into
    /// that.
    own: ?u64 = null,
};

/// What `finalizeSameDocument` did: the step the entry was listed at - the
/// targetStep its push/replace history step applied - and whether a push
/// cleared forward entries from the history.
pub const Finalized = struct {
    step: u32,
    removed: bool,
};

/// What an entry records of a document when it is first given one: its URL
/// and origin, serialized, owned by the allocator the caller was given.
pub const DocumentInfo = struct {
    url: []u8,
    origin: []u8,
};

/// "Get the history object length and index": the History length, and the
/// current step's index among the used steps.
pub const LengthAndIndex = struct { length: u32, index: u32 };

/// What a navigable's active document reads of the session history: its
/// History object's length and index, and its navigation API's entry list
/// (entry ids, in order) with the current entry's index there, and its
/// current entry. See the file comment.
pub const View = struct {
    /// While it is held (`JointHistory.holdView`), the History object's length
    /// and index as they were then. Otherwise they are asked for.
    shown: LengthAndIndex = .{ .length = 1, .index = 0 },
    /// The navigation API's entry list, by session history entry id.
    api_ids: std.ArrayListUnmanaged(u64) = .empty,
    /// Its current entry index in `api_ids` (0 when the list is empty).
    api_index: usize = 0,
    /// The navigation API's current entry - `api_ids[api_index]`, except
    /// that a navigable whose kept active entry is not one of its own has an
    /// empty list and that entry as its current one (`activeEntry`).
    api_current: ?u64 = null,
    /// What the list, its index and the current entry were written from; null
    /// when they are to be written again whatever that is now.
    written: ?Source = null,

    /// All that the navigation API's entry list of a navigable is made of.
    const Source = struct {
        /// Its entries (`HistoryEntries.changesOf`).
        changes: u64,
        current: ?u64,
        /// How many of its listed entries, from the first: a pending push has
        /// cleared the others.
        listed: usize,
    };

    fn deinit(self: *View, allocator: Allocator) void {
        self.api_ids.deinit(allocator);
    }
};

/// The entries of `group`, in the order of their steps, that are contiguous
/// with `current` and same origin with it, and its index among them. Null when
/// it is not one of the group.
fn sameOriginRun(group: []const *Entry, current: *Entry) ?struct { entries: []const *Entry, index: usize } {
    const at = std.mem.lastIndexOfScalar(*Entry, group, current) orelse return null;
    var first = at;
    while (first > 0 and std.mem.eql(u8, group[first - 1].origin, current.origin)) first -= 1;
    var end = at + 1;
    while (end < group.len and std.mem.eql(u8, group[end].origin, current.origin)) end += 1;
    return .{ .entries = group[first..end], .index = at - first };
}

/// How many steps a tab's history keeps: with one more, one goes (`forgetSteps`).
///
/// HTML has no number: each step fewer is a Back that leads nowhere, so this is the most that a browser keeps. Chrome 160 and Firefox 162 keep 50
/// (blink::kMaxSessionHistoryEntries; browser.sessionhistory.max_entries), Safari 27.3 keeps 100 (WebBackForwardList's DefaultCapacity), and what a page is
/// written for is there with either. A step is some kilobytes; a tab that a client works in all day adds thousands (GitHub #1890).
pub const max_steps = 100;

pub const JointHistory = struct {
    allocator: Allocator,
    /// The entries, with the nested histories of every document state, and what
    /// finds them.
    entries: HistoryEntries,
    /// `max_steps`, but in a test.
    most_steps: u32 = max_steps,
    /// "Current session history step".
    current_step: u32 = 0,
    next_id: u64 = 1,
    /// The traversable's navigable: the first one given an initial entry
    /// (`addInitialEntry`). Read by the browser's step records only
    /// (`NavigationEntryRecord`), never by HTML's algorithms.
    top_navigable: ?u64 = null,
    next_document_state: u64 = 1,
    /// For the navigation API's keys and IDs.
    prng: std.Random.DefaultPrng,
    /// The navigables whose active session history entry is not their current one
    /// (`keepActiveEntry`): a traversal moved the step, and their target entry's
    /// document could not be populated.
    update_only: std.AutoHashMapUnmanaged(u64, UpdateOnly) = .empty,

    /// Each navigable's `View`, by navigable id: what its active document
    /// reads. Those that left their entries to a document state (`left`) have
    /// none, so these are the navigables that there are.
    /// (An array hash map: it removes without tombstones.)
    views: std.AutoArrayHashMapUnmanaged(u64, View) = .empty,
    /// The navigables whose views are held (`holdView`): a traversal is
    /// changing their entries, and their documents keep reading what they
    /// read before until their target document is made active. (Asked for
    /// each navigable: a list of them cost a page the square of its frames for
    /// each frame's navigation.)
    ///
    /// With the id of an entry, the navigable is late: the history is at the step
    /// that the traversal goes to (`stepAside`), and the navigable still shows the
    /// page of that entry, whose place is ahead of the step (`clearAfter`), or
    /// before it when it goes forward. So are the frames of that page.
    held: std.AutoArrayHashMapUnmanaged(u64, ?u64) = .empty,
    /// The "apply the history step" that is running, from its step 8 to its
    /// step 20 (`beginApply`, `endApply`): null when none is.
    apply: ?Apply = null,
    /// The navigables that have gone with the document they were in, and left
    /// their entries to the document state (`leaveWithDocument`).
    /// (An array hash map: it removes without tombstones.)
    left: std.AutoArrayHashMapUnmanaged(u64, void) = .empty,

    /// HTML "apply the history step" as the session history sees it while
    /// one runs (lane nav2 C2). The traversable's current session history
    /// step stays where it was until step 20; each changing navigable's
    /// current session history entry is its target entry from step 8.2; and
    /// what the documents read is computed given targetStep (steps 14.7,
    /// 14.9 and 17), so a view written meanwhile - a changing navigable's at
    /// its "update document for history step application", a non-changing
    /// one's at step 18, a navigable made meanwhile - reads `target`.
    pub const Apply = struct {
        /// The queue item running it (traversal_queue Item.token).
        token: u64,
        /// Step 2's targetStep.
        target: u32,
        /// Step 8.2: "set navigable's current session history entry to
        /// targetEntry" - entry ids, by navigable id.
        current: std.AutoArrayHashMapUnmanaged(u64, u64) = .empty,

        fn deinit(self: *Apply, allocator: Allocator) void {
            self.current.deinit(allocator);
        }
    };

    /// A navigable's kept active entry, and the current one in whose place it was
    /// kept, by their ids: it is the active one for as long as that is the current
    /// one, whatever else the step changes. (0: it had none.)
    const UpdateOnly = struct { entry: u64, current: u64 };

    pub fn init(allocator: Allocator) JointHistory {
        var seed: u64 = 0;
        if (getentropy(std.mem.asBytes(&seed).ptr, @sizeOf(u64)) != 0) seed = @intFromPtr(&seed);
        return .{ .allocator = allocator, .entries = .init(allocator), .prng = std.Random.DefaultPrng.init(seed) };
    }

    /// "Generate a random UUID": a version 4 UUID, lowercase.
    fn randomUuid(self: *JointHistory) [36]u8 {
        var bytes: [16]u8 = undefined;
        self.prng.random().bytes(&bytes);
        bytes[6] = (bytes[6] & 0x0f) | 0x40;
        bytes[8] = (bytes[8] & 0x3f) | 0x80;
        var out: [36]u8 = undefined;
        const hex = "0123456789abcdef";
        var o: usize = 0;
        for (bytes, 0..) |b, i| {
            if (i == 4 or i == 6 or i == 8 or i == 10) {
                out[o] = '-';
                o += 1;
            }
            out[o] = hex[b >> 4];
            out[o + 1] = hex[b & 0x0f];
            o += 2;
        }
        return out;
    }

    pub fn deinit(self: *JointHistory) void {
        self.entries.deinit();
        self.update_only.deinit(self.allocator);
        for (self.views.values()) |*view| view.deinit(self.allocator);
        self.views.deinit(self.allocator);
        self.held.deinit(self.allocator);
        if (self.apply) |*apply| apply.deinit(self.allocator);
        self.left.deinit(self.allocator);
    }

    /// HTML "apply the history step" step 20: the traversable's current
    /// session history step becomes `step`.
    pub fn setCurrentStep(self: *JointHistory, step: u32) void {
        self.entries.version += 1;
        self.current_step = step;
    }

    /// The step what the documents read is computed at: the running
    /// apply's targetStep, else the current session history step (see
    /// `Apply`).
    pub fn viewStep(self: *const JointHistory) u32 {
        if (self.apply) |apply| return apply.target;
        return self.current_step;
    }

    /// The step of the page that is shown, where the tab is made again whose process or whose Browser
    /// has ended (`save`, `describe`): the running apply's targetStep as soon as a navigable that it
    /// changes shows its new page, though step 20 comes in a task of its own, behind that page's first
    /// scripts. A page that ends its process there is the one that a reload loads, as in all three
    /// browsers, whose histories move with the commit (Chrome's NavigationControllerImpl::
    /// RendererDidNavigate, Firefox's CanonicalBrowsingContext::SessionHistoryCommit, Safari's
    /// WebBackForwardList).
    fn committedStep(self: *const JointHistory) u32 {
        const apply = self.apply orelse return self.current_step;
        for (apply.current.keys()) |navigable| if (!self.held.contains(navigable)) return apply.target;
        return self.current_step;
    }

    /// "Apply the history step" step 8 begins for the queue item `token`,
    /// whose targetStep is `target`. One runs at a time: the queue runs one
    /// item at a time, and a commit made inside one settles it first
    /// (`settleApply`).
    pub fn beginApply(self: *JointHistory, token: u64, target: u32) void {
        self.entries.version += 1;
        if (self.apply) |*running| running.deinit(self.allocator);
        self.apply = .{ .token = token, .target = target };
    }

    /// Whether the apply of the queue item `token` is running (begun, not
    /// ended or settled).
    pub fn isApplying(self: *const JointHistory, token: u64) bool {
        const apply = self.apply orelse return false;
        return apply.token == token;
    }

    /// Step 8.2 for `navigable`: its current session history entry is the
    /// entry `entry_id` until step 20. Out of memory, it is read from the
    /// current step meanwhile.
    pub fn setCurrentEntry(self: *JointHistory, navigable: u64, entry_id: u64) void {
        const apply = if (self.apply) |*a| a else return;
        apply.current.put(self.allocator, navigable, entry_id) catch {};
    }

    /// Step 20 for the apply of the queue item `token`: the current session
    /// history step becomes its targetStep, and every navigable's current
    /// entry is the one at that step again. Nothing when that apply is not
    /// the running one (another item's, or settled).
    pub fn endApply(self: *JointHistory, token: u64) void {
        self.entries.version += 1;
        if (!self.isApplying(token)) return;
        var apply = self.apply.?;
        self.apply = null;
        self.current_step = apply.target;
        apply.deinit(self.allocator);
    }

    /// The apply of the queue item `token` is given up, before any page of its
    /// is shown (apply_history_step.giveWay): the step and every navigable's
    /// current entry are the ones they were, and what the documents read is
    /// written from them again. Nothing when that apply is not the running
    /// one.
    pub fn abandonApply(self: *JointHistory, token: u64) void {
        if (!self.isApplying(token)) return;
        self.entries.version += 1;
        self.apply.?.deinit(self.allocator);
        self.apply = null;
        self.releaseAllViews();
    }

    /// The apply of the queue item `token` lets others by, for all that it still
    /// waits for is the pages of frames (apply_history_step.letsBy states the
    /// deviation): its step 20 comes now, so what comes next is a step after it,
    /// and the frames are late (`held`) until their pages have come. Nothing when
    /// that apply is not the running one: it was settled already.
    pub fn stepAside(self: *JointHistory, token: u64) void {
        if (self.isApplying(token)) self.settleApply();
    }

    /// The entry that `navigable` still shows, when it is late (`held`).
    pub fn lateEntry(self: *const JointHistory, navigable: u64) ?*Entry {
        return self.entryById((self.held.get(navigable) orelse return null) orelse return null);
    }

    /// `navigable`'s page that was still to come does not come. The step becomes the
    /// one that has what the window shows: the late page's own, ahead of the step,
    /// or for a way forward the one before it. When others were shown something
    /// since that way forward began, its entries go ahead of that. False when no
    /// step has it: the traversal changed another frame too, and that one's page has
    /// come or is late as well; or when another apply runs.
    fn stays(self: *JointHistory, navigable: u64) bool {
        self.entries.version += 1;
        const shown = self.lateEntry(navigable) orelse return false;
        const now = self.entryAt(navigable, self.current_step) orelse return false;
        if (now == shown) return true;
        if (self.apply != null) return false;
        if (shown.step > self.current_step) {
            if (!self.onlyOf(navigable, self.current_step, shown.step)) return false;
            self.current_step = shown.step;
            return true;
        }
        const next = self.entryAfter(navigable, shown) orelse return false;
        if (self.onlyOf(navigable, next.step - 1, self.current_step)) {
            self.current_step = next.step - 1;
            return true;
        }
        const steps = &self.entries.steps;
        if (steps.items[steps.items.len - 1].step > self.current_step) return false;
        while (self.entryAfter(navigable, shown)) |entry| {
            if (entry.step > self.current_step) break;
            self.entries.setStep(entry, steps.items[steps.items.len - 1].step + 1);
        }
        return true;
    }

    /// `navigable`'s first listed entry after `entry`, one of its listed ones.
    fn entryAfter(self: *const JointHistory, navigable: u64, entry: *const Entry) ?*Entry {
        const listed = self.entries.listedOf(navigable);
        const at = std.mem.indexOfScalar(*const Entry, listed, entry) orelse return null;
        return if (at + 1 < listed.len) listed[at + 1] else null;
    }

    /// Whether nothing but `navigable` and what is in its pages has an entry at the
    /// steps after `after`, up to `upto`: of the navigables that there are.
    fn onlyOf(self: *JointHistory, navigable: u64, after: u32, upto: u32) bool {
        for (self.entries.steps.items[self.entries.stepsUpTo(after)..self.entries.stepsUpTo(upto)]) |of| {
            var entries = self.entries.ofStep(of.step);
            while (entries.next()) |entry| {
                if (entry.navigable == navigable or !self.views.contains(entry.navigable)) continue;
                if (!self.isUnder(entry.navigable, navigable)) return false;
            }
        }
        return true;
    }

    /// Whether `navigable` is a frame of one of `ancestor`'s documents, or of a
    /// frame there.
    fn isUnder(self: *const JointHistory, navigable: u64, ancestor: u64) bool {
        var at = navigable;
        while (self.entries.nestedOf(at)) |record| {
            const container = self.entries.firstOfState(record.document_state) orelse return false;
            if (container.navigable == ancestor) return true;
            at = container.navigable;
        }
        return false;
    }

    /// Stated deviation (integrator, 2026-10-28; since lane nav2 E and F1
    /// only for the commits that are still made inline - a javascript: URL's
    /// result;
    /// a commit that found no queue to append its finalize to): HTML queues
    /// "finalize a cross-document navigation" on the traversal queue, so it
    /// never runs inside an apply (`listCrossDocument` is the queued one).
    /// A javascript: URL's String result is committed in the task that
    /// evaluated it, as Chrome and Safari do - golden rule 2, no newer spec
    /// involved (HTML made it asynchronous before and after whatwg/html#6315),
    /// the majority: Blink's ScriptController::ExecuteJavaScriptURL commits
    /// it on the same stack (FrameLoader::CommitNavigation, CommitReason
    /// kJavascriptUrl, kReplaceCurrentItem), WebKit's
    /// ScriptController::executeJavaScriptURL calls DocumentWriter::
    /// replaceDocumentWithResultOfExecutingJavascriptURL directly; Firefox
    /// loads it through nsJSChannel, asynchronously, as the spec does (lane
    /// life1, 2026-11-21). A
    /// commit made inline while an apply runs settles it first - the step moves to its target (step 20
    /// early, and the apply's own does nothing) and the views of the
    /// navigables it does not change are released (their step 18 early) -
    /// so the commit lands after the apply, as it would from the queue, and
    /// the changing navigables' documents keep reading what they read until
    /// their targets are active (lane nav2 C1's behaviour for this case;
    /// tests/html/navigation/nav2_apply_history_step_test.zig pins it).
    fn settleApply(self: *JointHistory) void {
        self.entries.version += 1;
        var apply = self.apply orelse return;
        const left = self.current_step;
        self.apply = null;
        self.current_step = apply.target;
        var i: usize = 0;
        while (i < self.held.count()) {
            const navigable = self.held.keys()[i];
            if (self.held.values()[i] == null) {
                if (!self.isLeft(navigable, apply.current.keys())) {
                    self.held.swapRemoveAt(i);
                    continue;
                }
                self.held.values()[i] = if (self.entryAt(navigable, left)) |shown| shown.id else null;
            }
            i += 1;
        }
        apply.deinit(self.allocator);
    }

    /// Whether `navigable` is one of `changing` whose page has not come, or is in
    /// the page that such a one still shows.
    fn isLeft(self: *const JointHistory, navigable: u64, changing: []const u64) bool {
        for (changing) |change| {
            if (change == navigable) return true;
            if (self.held.contains(change) and self.isUnder(navigable, change)) return true;
        }
        return false;
    }

    /// HTML "getting the used step" for `step`: the greatest used step at
    /// or before it, or null when there is none.
    pub fn usedStepAtOrBefore(self: *const JointHistory, step: u32) ?u32 {
        const upto = self.entries.stepsUpTo(step);
        return if (upto == 0) null else self.entries.steps.items[upto - 1].step;
    }

    /// `navigable`'s entry at `step`: "get the target history entry" - the
    /// one with the greatest step less than or equal to `step` - or null when
    /// it has none there yet.
    pub fn entryAt(self: *const JointHistory, navigable: u64, step: u32) ?*Entry {
        return self.entries.entryAt(navigable, step);
    }

    /// `navigable`'s current session history entry, as the traversal
    /// endpoints read it: its target entry while an apply that changes it
    /// runs (step 8.2), else its listed entry at the current step. Pending
    /// entries are not in it.
    pub fn listedCurrentEntry(self: *JointHistory, navigable: u64) ?*Entry {
        if (self.apply) |apply| {
            if (apply.current.get(navigable)) |id| {
                if (self.entryById(id)) |entry| return entry;
            }
        }
        return self.entryAt(navigable, self.current_step);
    }

    /// `navigable`'s entry as its document's own steps read it - History's
    /// state and scroll restoration, the navigation API's current entry, the
    /// entry a reload or a navigation replaces: its latest pending entry,
    /// which a synchronous navigation made active; the one that it shows still, when
    /// it is late (`held`); else its listed current entry (`listedCurrentEntry`).
    pub fn currentEntry(self: *JointHistory, navigable: u64) ?*Entry {
        return self.lastPending(navigable) orelse self.lateEntry(navigable) orelse self.listedCurrentEntry(navigable);
    }

    /// `navigable`'s active session history entry: its latest pending entry
    /// (a synchronous navigation made it active); else its current one,
    /// unless a traversal to this step could not populate its target entry's
    /// document (`keepActiveEntry`) - then the entry it still displays. The
    /// navigation API's current entry is this one.
    pub fn activeEntry(self: *JointHistory, navigable: u64) ?*Entry {
        if (self.lastPending(navigable) orelse self.lateEntry(navigable)) |entry| return entry;
        const current = self.listedCurrentEntry(navigable);
        return self.keptFor(navigable, current) orelse current;
    }

    /// The entry that `navigable` was left on in the place of `current`, its current
    /// one (`keepActiveEntry`).
    fn keptFor(self: *const JointHistory, navigable: u64, current: ?*const Entry) ?*Entry {
        const kept = self.update_only.get(navigable) orelse return null;
        if (kept.current != if (current) |entry| entry.id else 0) return null;
        return self.entryById(kept.entry);
    }

    /// `history.scrollRestoration` of `entry`, one of this history's.
    pub fn setScrollRestoration(self: *JointHistory, entry: *Entry, manual: bool) void {
        self.entries.changed(entry);
        entry.scroll_restoration_manual = manual;
    }

    /// "Save persisted state" (HTML 7.4.6.5 step 1) to the entry `navigable`
    /// shows: its scroll position data becomes (`x`, `y`). Run before its
    /// document is unloaded, and as a same-document navigation leaves the entry - the URL and history update
    /// steps, a fragment navigation - before the new entry is made, as
    /// browsers save it (navigation-api/scroll-behavior/
    /// after-transition-intercept-handler-modifies.html: "state should be
    /// saved before intercept handlers run", Chrome, Firefox and Safari 1/1).
    pub fn saveScrollPosition(self: *JointHistory, navigable: u64, x: f64, y: f64) void {
        const entry = self.displayedEntry(navigable) orelse return;
        self.entries.changed(entry);
        entry.scroll_position = .{ x, y };
    }

    /// Where a page begins that is made again for its entry ("restore
    /// persisted state" step 1), and its fragment does not say.
    pub const Beginning = union(enum) {
        position: [2]f64,
        /// `history.scrollRestoration` is "manual": where its script puts it.
        of_its_own,
    };

    /// That of the document which a traversal to the entry `entry_id`, or else
    /// a reload of it, makes. Null: at its fragment, as if it were new - and so
    /// is a page with "manual" that is loaded again on the spot, as in Chrome
    /// (FrameLoader::ProcessFragment, uses_manual_scroll_restoration).
    pub fn beginningOf(self: *JointHistory, entry_id: u64, is_traversed: bool) ?Beginning {
        const entry = self.entryById(entry_id) orelse return null;
        if (entry.scroll_restoration_manual) return if (is_traversed) .of_its_own else null;
        return if (entry.scroll_position) |at| .{ .position = at } else null;
    }

    /// The entry `navigable`'s document shows - "displayedEntry" of "apply the
    /// history step" 12.1, which a synchronous navigation that jumped a waiting
    /// traversal moved past the entry that traversal's step 8.2 made current:
    /// its view's current entry; with no view, the active entry.
    pub fn displayedEntry(self: *JointHistory, navigable: u64) ?*Entry {
        return self.apiCurrentView(navigable) orelse self.activeEntry(navigable);
    }

    /// HTML "apply the history step" step 12.8, afterDocumentPopulated
    /// step 1: "If targetEntry's document is null, then set
    /// changingNavigableContinuation's update-only to true" - a traversal's
    /// population of `navigable`'s target entry made no document (a 204, a
    /// 205, a download), so "activate history entry" never runs for it
    /// (step 14.12.2), and its active session history entry stays
    /// `displayed`, the entry it was on, though the traversable's current
    /// step moved (step 20). Kept until a traversal gives the navigable another
    /// entry, a document is committed to it or it goes.
    ///
    /// When the navigable is late, others were shown their pages meanwhile, and
    /// the step moves instead where it can (`stays`).
    pub fn keepActiveEntry(self: *JointHistory, navigable: u64, displayed: u64) !void {
        if (self.stays(navigable)) return;
        const shown = if (self.lateEntry(navigable)) |entry| entry.id else displayed;
        const current = if (self.listedCurrentEntry(navigable)) |entry| entry.id else 0;
        try self.update_only.put(self.allocator, navigable, .{ .entry = shown, .current = current });
    }

    /// Give `document` to every entry of `document_state` - a document the
    /// engine committed to the history before its parser ran, whose
    /// pushState and fragment entries made meanwhile share its state.
    pub fn setDocumentOfState(self: *JointHistory, document_state: u64, document: ?*anyopaque) void {
        self.entries.setDocument(document_state, document);
        if (document == null) return;
        // A document made for the state: its navigable displays it.
        var entries = self.entries.ofState(document_state);
        if (entries.next()) |entry| _ = self.update_only.remove(entry.navigable);
    }

    /// The size of `navigable`'s session history entries - its own, not the
    /// steps its descendants add to the joint history - as script sees them:
    /// with its pending entries, as browsers count an entry pushed in the
    /// same task (the window's "script-closable").
    pub fn entryCount(self: *const JointHistory, navigable: u64) usize {
        return self.entries.countOf(navigable).all;
    }

    pub fn hasNavigable(self: *const JointHistory, navigable: u64) bool {
        return self.entries.countOf(navigable).listed > 0;
    }

    /// HTML "initialize the navigable" (and, for a child, "create a new child
    /// navigable" step 12): `navigable`'s first entry, at the current step -
    /// it adds no step. Nothing when it has one already.
    pub fn addInitialEntry(self: *JointHistory, navigable: u64, url: []const u8, document: ?*anyopaque, origin: []const u8) !void {
        self.entries.version += 1;
        if (self.hasNavigable(navigable)) return;
        const doc_state = self.next_document_state;
        self.next_document_state += 1;
        const step = self.viewStep();
        const entry = try self.append(navigable, step, url, doc_state, document, origin, null);
        // The browser's record of the traversable's first step: Chrome's
        // first entry of a tab, auto_toplevel, typed as its URL (UA data).
        if (self.top_navigable == null) self.top_navigable = navigable;
        if (self.stepRecord(step) == null) {
            const owned = self.allocator.dupe(u8, url) catch return;
            entry.navigation_entry = .{ .id = entry.id, .transition = .auto_toplevel, .user_typed_url = owned };
        }
    }

    /// HTML "create a new child navigable" step 12 for `navigable`, a child
    /// of `parent`: its first entry, at the step of the first of the
    /// parent's entries that share the parent's current document state -
    /// the step the parent's document began at, not the current one, so a
    /// later truncation of the parent's forward entries leaves it. At the
    /// current step when the parent has no entry. Nothing when it has one.
    ///
    /// When the parent's document state has the nested history of an earlier
    /// document's frame that `identity` says it is, it takes that up instead
    /// (`takeUp`).
    pub fn addChildInitialEntry(self: *JointHistory, navigable: u64, parent: u64, url: []const u8, document: ?*anyopaque, origin: []const u8, identity: FrameIdentity) !void {
        if (self.hasNavigable(navigable)) return;
        const parent_entry = self.listedCurrentEntry(parent) orelse {
            const doc_state = self.next_document_state;
            self.next_document_state += 1;
            _ = try self.append(navigable, self.viewStep(), url, doc_state, document, origin, null);
            return;
        };
        const container = parent_entry.document_state;
        if (self.leftFrame(container, identity)) |record| return self.takeUp(record, navigable, url, document, origin);
        const first = self.entries.firstOfState(container) orelse parent_entry;
        const doc_state = self.next_document_state;
        self.next_document_state += 1;
        const entry = try self.append(navigable, first.step, url, doc_state, document, origin, null);
        errdefer {
            self.entries.remove(entry);
            self.forgetNavigable(navigable);
        }
        // Steps 12.5-12.6: the nested history, for the parent's document state.
        const name = try self.allocator.dupe(u8, identity.name);
        errdefer self.allocator.free(name);
        try self.entries.nest(.{ .navigable = navigable, .document_state = container, .name = name, .place = identity.place });
    }

    // ---------------------------------------------------------------------
    // Nested histories across documents (`NestedHistory`)
    // ---------------------------------------------------------------------

    /// The nested history of `document_state` that a frame of an earlier
    /// document left and that a new one, `identity`, is the frame of: the
    /// first of its name, or with no name the one of its place.
    fn leftFrame(self: *const JointHistory, document_state: u64, identity: FrameIdentity) ?*const NestedHistory {
        if (identity.place == .by_script or self.left.count() == 0) return null;
        for (self.entries.nestedIn(document_state)) |record| {
            if (!self.left.contains(record.navigable)) continue;
            if (!std.mem.eql(u8, record.name, identity.name)) continue;
            if (identity.name.len > 0 or std.meta.eql(record.place, identity.place)) return record;
        }
        return null;
    }

    /// `navigable`, a frame of the document that a document state has now,
    /// takes up the nested history `record`, which the same frame of an
    /// earlier document left there: the entries are its own from now on, so
    /// a traversal finds it at every step it has been to, whether its first
    /// navigation has committed or not.
    ///
    /// Its initial about:blank document is not the document of the entry at
    /// the current step. An entry of that document's own stands in for it,
    /// pending (`Entry.stands_in`): the active entry - what the document's
    /// History reads, never the state of the page it is about to be - while
    /// the traversal endpoints read the listed ones. A navigation's commit
    /// drops it, having replaced the listed entry or given it its document
    /// again; one that is finalized (`finalizeSameDocument`: script called
    /// pushState() on the about:blank document) takes the listed entry's
    /// place, as the document's initial entry would have.
    fn takeUp(self: *JointHistory, record: *const NestedHistory, navigable: u64, url: []const u8, document: ?*anyopaque, origin: []const u8) !void {
        const from = record.navigable;
        const listed = self.entryAt(from, self.viewStep()) orelse return error.NoSuchEntry;
        const doc_state = self.next_document_state;
        self.next_document_state += 1;
        const added = entry: {
            var stand_in = try self.newEntry(navigable, listed.step, url, doc_state, document, origin, null);
            errdefer stand_in.deinit(self.allocator);
            stand_in.pending = true;
            stand_in.stands_in = true;
            stand_in.pending_replaces = listed.id;
            break :entry try self.add(stand_in);
        };
        errdefer {
            self.entries.remove(added);
            self.forgetNavigable(navigable);
        }
        try self.entries.handOver(from, navigable);
        _ = self.left.swapRemove(from);
    }

    /// The entry that `navigable`'s first navigation goes to in place of its
    /// container's URL: it took up the nested history of its document state's
    /// earlier document (`takeUp`), and a traversal loaded this one. Null for
    /// a reloaded document's frame, which loads its src over the entry, as
    /// all three browsers have it (Firefox since its bug 2037346; history-
    /// traversal/iframe-history-restore-on-container-traversal.tentative
    /// .html), and for one that has navigated or is any other's.
    pub fn restoredEntry(self: *JointHistory, navigable: u64) ?*Entry {
        const shown = self.lastPending(navigable) orelse return null;
        if (!shown.stands_in) return null;
        const record = self.entries.nestedOf(navigable) orelse return null;
        const activation = self.activationOf(record.document_state) orelse return null;
        if (activation.navigation_type != .traverse) return null;
        return self.entryAt(navigable, self.viewStep());
    }

    /// `navigable` stays on its initial about:blank document - its container
    /// has no other URL to load, and a traversal's entry, if one is to be
    /// shown (`restoredEntry`), is about:blank's too - so the entry it took up
    /// is that document's: as it is after a traversal, or after a reload
    /// replaced by the document's own.
    pub fn settleInitialDocument(self: *JointHistory, navigable: u64) void {
        const shown = self.lastPending(navigable) orelse return;
        if (!shown.stands_in) return;
        const document = shown.document;
        if (self.restoredEntry(navigable)) |entry| {
            const state = entry.document_state;
            self.dropPending(navigable);
            self.setDocumentOfState(state, document);
        } else _ = self.finalizeSameDocument(navigable, shown.id, null);
    }

    /// The navigables `navigables` - a document's frames, and theirs - have
    /// gone with their documents: unloaded and not kept, or let go by the
    /// back/forward cache. Their entries stay as the nested histories of the
    /// document states ("destroy a document and its descendants" leaves
    /// those as they are), but for the frames that script made: nothing
    /// takes up those again, so they go now. Whether any went: the
    /// traversable's used steps may be fewer, and its current step may be
    /// unused ("update for navigable creation/destruction").
    pub fn leaveWithDocument(self: *JointHistory, navigables: []const u64) bool {
        const before = self.entries.len();
        for (navigables) |navigable| {
            const record = self.entries.nestedOf(navigable) orelse continue;
            // Out of memory it goes too: nobody could tell that it left.
            const kept = record.place != .by_script and if (self.left.put(self.allocator, navigable, {})) |_| true else |_| false;
            if (!kept) {
                self.removeNavigable(navigable);
                continue;
            }
            _ = self.settlePending(navigable, 0);
            // An entry that stood in for the frame's first page (`takeUp`).
            self.dropPending(navigable);
            self.forgetNavigable(navigable);
        }
        self.pruneNested();
        return self.entries.len() != before;
    }

    /// The nested histories that frames left and that no document state in
    /// the history lists any more go, with their entries.
    fn pruneNested(self: *JointHistory) void {
        // Only those whose document state has no entry any more, or that have
        // none themselves, can go; their own frames' document states go with
        // them, until no more do.
        var gone = self.left.count() > 0;
        while (gone) {
            gone = false;
            var i = self.entries.bare.count();
            while (i > 0) {
                i -= 1;
                const navigable = self.entries.bare.keys()[i];
                if (self.left.swapRemove(navigable)) self.entries.unnest(navigable);
            }
            const states = self.entries.unlisted.count();
            for (0..states) |s| {
                // The last ones first: those that this adds come after them.
                const state = self.entries.unlisted.keys()[states - 1 - s];
                var n = self.entries.nestedIn(state).len;
                while (n > 0) {
                    n -= 1;
                    const navigable = self.entries.nestedIn(state)[n].navigable;
                    if (!self.left.swapRemove(navigable)) continue;
                    _ = self.removeEntriesOf(navigable);
                    self.entries.unnest(navigable);
                    gone = true;
                }
                if (gone) break;
            }
        }
    }

    /// `navigable`'s entry at `step` when the step shows the document that it
    /// is a frame of; null when it shows another.
    fn shownAt(self: *JointHistory, navigable: u64, step: u32) ?*Entry {
        const entry = self.entryAt(navigable, step) orelse return null;
        const record = self.entries.nestedOf(navigable) orelse return entry;
        const container = self.entries.firstOfState(record.document_state) orelse return null;
        const shown = self.shownAt(container.navigable, step) orelse return null;
        return if (shown.document_state == record.document_state) entry else null;
    }

    /// The first step after `after` that shows `entry`, one of `navigable`'s.
    fn nextStepOf(self: *JointHistory, navigable: u64, entry: *const Entry, after: u32) ?u32 {
        for (self.entries.steps.items[self.entries.stepsUpTo(after)..]) |of| {
            if (self.shownAt(navigable, of.step) == entry) return of.step;
            // Its navigable has another entry from here on.
            const now = self.entryAt(navigable, of.step) orelse continue;
            if (now.step > entry.step and now.until == null) return null;
        }
        return null;
    }

    /// Whether the frames of `entry`'s document, or theirs, made a step after
    /// it that shows it: `entry` is `navigable`'s. False out of memory.
    fn framesMadeStepIn(self: *JointHistory, navigable: u64, entry: *const Entry) bool {
        if (self.entries.nestedIn(entry.document_state).len == 0) return false;
        var frames: std.ArrayListUnmanaged(u64) = .empty;
        defer frames.deinit(self.allocator);
        self.entries.nestedUnder(entry.document_state, self.allocator, &frames) catch return false;
        for (frames.items) |frame| {
            for (self.entries.listedOf(frame)) |made| {
                if (made.step > entry.step and self.shownAt(navigable, made.step) == entry) return true;
            }
        }
        return false;
    }

    /// Whether a cross-document replace of `navigable`'s current entry takes
    /// the place of the current step alone, and the entry lives on at the
    /// steps that its document's frames have made since it.
    ///
    /// Deviation, stated ([ruling str652-54]; docs/deviations.md): HTML's
    /// "finalize a cross-document navigation" step 9 puts the new entry in
    /// the old one's place at the old one's step, and the frames' steps go
    /// with the old document state (7.4.1.2), so history.length falls to
    /// where the page was first loaded and Back passes over the page. In
    /// Blink and Gecko a step is an entry of its own for the whole page, and
    /// a replace takes the current one's place (NavigationControllerImpl::
    /// InsertOrReplaceEntry; nsSHistory::ReplaceEntry): Back is the old page
    /// as it was a step before (the probe of GitHub #470, Chrome 160 and
    /// Firefox 162).
    fn replacesStepAlone(self: *JointHistory, navigable: u64) bool {
        const entry = self.listedCurrentEntry(navigable) orelse return false;
        return self.framesMadeStepIn(navigable, entry);
    }

    /// The document state and the step that a cross-document replace of
    /// `navigable`'s current entry takes from it: the current step alone, or
    /// the entry's own and with it all of the entry's.
    fn replacedBy(self: *JointHistory, navigable: u64) ?ListedCrossDocument.Replaced {
        const entry = self.listedCurrentEntry(navigable) orelse return null;
        return .{ .document_state = entry.document_state, .step = if (self.replacesStepAlone(navigable)) self.current_step else entry.step };
    }

    /// The document that a replace took a step from has unloaded: the step
    /// shows none of its frames any more. An entry of theirs that was made at
    /// it begins at the next step that shows it, or goes when none does; with
    /// no entry of the old document state left, the frames' go with it.
    pub fn dropReplacedStep(self: *JointHistory, replaced: ListedCrossDocument.Replaced) void {
        if (self.entries.nestedIn(replaced.document_state).len > 0) {
            var frames: std.ArrayListUnmanaged(u64) = .empty;
            defer frames.deinit(self.allocator);
            self.entries.nestedUnder(replaced.document_state, self.allocator, &frames) catch return;
            for (frames.items) |navigable| {
                const entry = self.entryAt(navigable, replaced.step) orelse continue;
                if (entry.step != replaced.step) continue;
                if (self.nextStepOf(navigable, entry, replaced.step)) |step| {
                    self.moveToStep(entry, step);
                    continue;
                }
                self.removeEntry(entry);
            }
        }
        self.pruneNested();
    }

    /// A step has just been made, the last one: with more than the history keeps (`max_steps`), others go. Whether any entry went.
    ///
    /// Not while a traversal runs, nor while a page is still to come whose step the history is at already (`held`): any step may be the one that they go to
    /// or come from. The next that is made has them all before it.
    pub fn forgetSteps(self: *JointHistory) bool {
        if (self.apply != null) return false;
        for (self.held.values()) |shown| if (shown != null) return false;
        const before = self.entries.len();
        while (self.entries.steps.items.len > self.most_steps) if (!self.forgetStep(self.leastWanted() orelse break)) break;
        return self.entries.len() != before;
    }

    /// Which step goes, by its index: the oldest, as in Firefox and Safari. But a page that has more than half of the steps, its frames' too, loses the one
    /// behind its first: one that adds a step with everything it shows would take away the way back to every page before it. HTML 7.2.5 has a limit for a page
    /// alone, and this for it: "user agents must remove the entry immediately after the first entry for that Document object in the session history after
    /// having added the new entry". Chrome takes the oldest step first that a page has added without the user
    /// (NavigationControllerImpl::PruneOldestSkippableEntryIfFull), which is for the same pages; one that the user clicks through a hundred times takes away
    /// what was before it there too.
    ///
    /// None that is shown (`isShown`): the next one goes in its place. Null: there is none.
    fn leastWanted(self: *const JointHistory) ?usize {
        const steps = self.entries.steps.items;
        const half = steps.len / 2;
        var index: usize = 0;
        if (self.pageAt(half)) |page| {
            // Such a page's are all in a row, so the one in the middle is its.
            var first = half;
            while (first > 0 and self.pageAt(first - 1) == page) first -= 1;
            var end = half + 1;
            while (end < steps.len and self.pageAt(end) == page) end += 1;
            if (end - first > half) index = first + 1;
        }
        while (index + 1 < steps.len) : (index += 1) if (!self.isShown(steps[index].step)) return index;
        return null;
    }

    /// Whether the history is at `step`, or a navigable shows an entry of it though the history has gone on (`keepActiveEntry`).
    fn isShown(self: *const JointHistory, step: u32) bool {
        if (step == self.current_step) return true;
        var kept = self.update_only.valueIterator();
        while (kept.next()) |its| if (self.entryById(its.entry)) |entry| if (entry.step == step) return true;
        return false;
    }

    /// The document state that the tab shows at the step of index `index`.
    fn pageAt(self: *const JointHistory, index: usize) ?u64 {
        const entry = self.entryAt(self.top_navigable orelse return null, self.entries.steps.items[index].step) orelse return null;
        return entry.document_state;
    }

    /// The step of index `index`, which is not the last one, goes. An entry of it that a later step shows as well begins there from now on; the others leave
    /// the history. False out of memory: nothing has changed.
    fn forgetStep(self: *JointHistory, index: usize) bool {
        const step = self.entries.steps.items[index].step;
        var here: std.ArrayListUnmanaged(*Entry) = .empty;
        defer here.deinit(self.allocator);
        var entries = self.entries.ofStep(step);
        while (entries.next()) |entry| here.append(self.allocator, entry) catch return false;
        for (here.items) |entry| {
            if (self.nextStepOf(entry.navigable, entry, step)) |later| self.moveToStep(entry, later) else self.removeEntry(entry);
        }
        self.pruneNested();
        return true;
    }

    /// `entry` begins at `step`, later than its own. A record is its step's,
    /// not the entry's: another entry of the old step has it from now on.
    fn moveToStep(self: *JointHistory, entry: *Entry, step: u32) void {
        self.handOnRecord(entry);
        self.entries.setStep(entry, step);
    }

    /// `entry` leaves its step: the browser's record of the step, if it has
    /// it, goes to another entry of the step - with none, the step goes too.
    fn handOnRecord(self: *JointHistory, entry: *Entry) void {
        if (entry.navigation_entry == null or entry.pending) return;
        var others = self.entries.ofStep(entry.step);
        while (others.next()) |other| {
            if (other == entry or other.navigation_entry != null) continue;
            self.entries.changed(other);
            self.entries.changed(entry);
            other.navigation_entry = entry.navigation_entry;
            entry.navigation_entry = null;
            return;
        }
        self.entries.changed(entry);
        entry.navigation_entry.?.deinit(self.allocator);
        entry.navigation_entry = null;
    }

    /// `entry` leaves the history. The activation that its document state has stays with the state (`Entry.activation`).
    fn removeEntry(self: *JointHistory, entry: *Entry) void {
        self.handOnRecord(entry);
        if (entry.activation != null) {
            var others = self.entries.ofState(entry.document_state);
            while (others.next()) |other| if (other != entry) {
                other.activation = entry.activation;
                entry.activation = null;
                break;
            };
        }
        self.entries.remove(entry);
    }

    /// Every entry of `navigable` leaves the history: whether there was one.
    fn removeEntriesOf(self: *JointHistory, navigable: u64) bool {
        const any = self.entries.countOf(navigable).all > 0;
        while (self.entries.lastOf(navigable)) |entry| self.removeEntry(entry);
        return any;
    }

    /// A new entry of `navigable` at `step`, with no classic history state and
    /// the serialization of undefined as its navigation API state, and the id
    /// and keys that `prepared` reserved, or its own.
    fn append(self: *JointHistory, navigable: u64, step: u32, url: []const u8, doc_state: u64, document: ?*anyopaque, origin: []const u8, prepared: ?Prepared) !*Entry {
        var entry = try self.newEntry(navigable, step, url, doc_state, document, origin, prepared);
        errdefer entry.deinit(self.allocator);
        return self.add(entry);
    }

    /// `append`'s entry, not in the history yet (`add`).
    fn newEntry(self: *JointHistory, navigable: u64, step: u32, url: []const u8, doc_state: u64, document: ?*anyopaque, origin: []const u8, prepared: ?Prepared) !Entry {
        const owned_url = try self.allocator.dupe(u8, url);
        errdefer self.allocator.free(owned_url);
        const owned_origin = try self.allocator.dupe(u8, origin);
        const id = if (prepared) |p| p.id else self.next_id;
        if (prepared == null) self.next_id += 1;
        return .{
            .id = id,
            .navigable = navigable,
            .step = step,
            .url = owned_url,
            .document_state = doc_state,
            .document = document,
            .api_key = if (prepared) |p| p.api_key else self.randomUuid(),
            .api_id = if (prepared) |p| p.api_id else self.randomUuid(),
            .origin = owned_origin,
        };
    }

    /// `entry` is the history's from now on, and its navigable has a view of
    /// it. The caller's still, out of memory.
    fn add(self: *JointHistory, entry: Entry) !*Entry {
        const slot = try self.views.getOrPut(self.allocator, entry.navigable);
        if (!slot.found_existing) slot.value_ptr.* = .{};
        errdefer if (!slot.found_existing) self.views.swapRemoveAt(slot.index);
        return self.entries.add(entry);
    }

    /// "Clear the forward session history": every entry past the current
    /// step goes. A running apply is settled first (`settleApply`).
    pub fn clearForward(self: *JointHistory) void {
        self.settleApply();
        _ = self.clearAfter(self.current_step, null);
    }

    /// "Clear the forward session history" of the listed entries past `step` -
    /// pending ones have none - as it runs on the traversal queue, with no apply
    /// settled, for the entry that is listed at the next one: whether any entry
    /// went.
    ///
    /// The entries up to the page that a late navigable shows (`held`) stay, each a
    /// step further on, so that the page has its place in the history while it is
    /// on the screen, whether or not the one that it gives way to comes: the
    /// second half of apply_history_step.letsBy's deviation. But for those that go
    /// with a new document of `leaving`, which the late navigable is in.
    fn clearAfter(self: *JointHistory, step: u32, leaving: ?u64) bool {
        var removed = false;
        var s = self.entries.steps.items.len;
        while (s > 0) {
            s -= 1;
            const at = self.entries.steps.items[s].step;
            if (at <= step) break;
            var entries = self.entries.ofStep(at);
            while (entries.next()) |entry| {
                if (self.isAhead(entry) and !(if (leaving) |gone| self.isUnder(entry.navigable, gone) else false)) {
                    self.entries.setStep(entry, at + 1);
                } else {
                    self.entries.remove(entry);
                    removed = true;
                }
            }
        }
        // The entry that was the step's alone, for the sake of a later step, is
        // its navigable's from here on.
        var i = self.entries.bounded.items.len;
        while (i > 0) {
            i -= 1;
            const entry = self.entries.bounded.items[i];
            if (entry.until.? >= step) self.entries.bound(entry, null);
        }
        if (removed) self.pruneNested();
        return removed;
    }

    /// Whether `entry` is the one that a late navigable shows, or one that it has
    /// before that.
    fn isAhead(self: *const JointHistory, entry: *const Entry) bool {
        const shown = self.lateEntry(entry.navigable) orelse return false;
        return entry.step <= shown.step;
    }

    /// "Finalize a cross-document navigation" steps 5-10 for a new document
    /// of `origin`: "push" clears the forward history and adds an entry one
    /// step on, and makes that the current step; "replace" puts the entry in
    /// place of the navigable's current one, at its step - keeping its
    /// navigation API key when the two are same origin (step 9.3).
    pub fn commitDocument(self: *JointHistory, navigable: u64, url: []const u8, document: ?*anyopaque, origin: []const u8, handling: HistoryHandling) !void {
        try self.commitPreparedDocument(navigable, url, document, origin, handling, self.prepareDocument(navigable, origin, handling));
    }

    /// Reserve the entry a cross-document commit of a document of `origin`
    /// to `navigable` will make: a new id and navigation API ID, and a new
    /// navigation API key - or, for a "replace" by a same-origin document,
    /// the key of the entry it replaces (step 9.3), unless that entry lives
    /// on at other steps under it (`replacesStepAlone`): a key names one
    /// entry of a navigable (Chrome and Firefox give both the same). An id
    /// reserved is never handed out again, committed or not.
    pub fn prepareDocument(self: *JointHistory, navigable: u64, origin: []const u8, handling: HistoryHandling) Prepared {
        const id = self.next_id;
        self.next_id += 1;
        const kept: ?[36]u8 = if (handling == .replace and !self.replacesStepAlone(navigable)) blk: {
            const current = self.currentEntry(navigable) orelse break :blk null;
            break :blk if (std.mem.eql(u8, current.origin, origin)) current.api_key else null;
        } else null;
        return .{ .id = id, .api_key = kept orelse self.randomUuid(), .api_id = self.randomUuid() };
    }

    /// `commitDocument` with the entry `prepareDocument` reserved. A running
    /// apply is settled first (`settleApply`).
    pub fn commitPreparedDocument(self: *JointHistory, navigable: u64, url: []const u8, document: ?*anyopaque, origin: []const u8, handling: HistoryHandling, prepared: Prepared) !void {
        self.settleApply();
        // Stated, with settleApply, for the inline commits (see there): the
        // synchronous navigations' finalize steps queued before this commit
        // would run before it on the queue - their pending entries are listed first, in order (their
        // queued finalize steps then find nothing to do).
        self.flushPending();
        const doc_state = self.next_document_state;
        self.next_document_state += 1;
        const replaced = if (handling == .replace) self.replacedBy(navigable) else null;
        try self.commit(navigable, url, doc_state, document, origin, handling, prepared);
        // The commit is the navigable's first, in place of the entry it took
        // up (`takeUp`): nothing stands in for that one any more.
        self.dropPending(navigable);
        // Its document has unloaded: these commits are made after it.
        if (replaced) |old| self.dropReplacedStep(old);
    }

    /// HTML "finalize a cross-document navigation" steps 5-9 as they run on
    /// the traversal queue (lane nav2 F1, apply_history_step's .push_replace
    /// apply): `navigable`'s new entry for a document of `origin` at `url`.
    /// "push" clears the forward session history - its listed entries past
    /// the current step; nothing is settled, the caller is the queue's
    /// running item - and lists the entry at the current step + 1;
    /// "replace" puts it in place of the navigable's current entry, at its
    /// step, keeping its navigation API key when the two are same origin,
    /// and applies the current step (step 9's targetStep).
    /// The current step does not move: "apply the push/replace history step"
    /// sets it to the returned step at its step 20 (`endApply`). Unlike
    /// `commitPreparedDocument`, no pending entry is listed: the synchronous
    /// navigations' finalize steps queued before this one have run, and
    /// those queued after it run after it.
    pub fn listCrossDocument(self: *JointHistory, navigable: u64, url: []const u8, document: ?*anyopaque, origin: []const u8, handling: HistoryHandling, prepared: ?Prepared) !ListedCrossDocument {
        // The entry's id and keys: those pageswap named, or - with none
        // reserved - made now (a replace keeps a same-origin key).
        const reserved = prepared orelse self.prepareDocument(navigable, origin, handling);
        _ = self.update_only.remove(navigable);
        const doc_state = self.next_document_state;
        self.next_document_state += 1;
        switch (handling) {
            .push => {
                const removed = self.clearAfter(self.current_step, navigable);
                const step = self.current_step + 1;
                const entry = try self.append(navigable, step, url, doc_state, document, origin, reserved);
                self.introduceStep(entry, null);
                const forgotten = self.forgetSteps();
                return .{ .step = step, .entry = reserved.id, .removed = removed or forgotten };
            },
            .replace => {
                // Step 9 (replace) 4: "Set targetStep to traversable's
                // current session history step" - not the replaced entry's
                // step (a frame's first entry sits at the step its parent's
                // document began at).
                const replaced = self.replacedBy(navigable);
                try self.commit(navigable, url, doc_state, document, origin, .replace, reserved);
                return .{ .step = self.current_step, .entry = reserved.id, .removed = false, .replaced = replaced };
            },
        }
    }

    /// A copy of `entry` as it is now, owned by this history's allocator.
    pub fn snapshot(self: *JointHistory, entry: *const Entry) !EntrySnapshot {
        const url = try self.allocator.dupe(u8, entry.url);
        errdefer self.allocator.free(url);
        const origin = try self.allocator.dupe(u8, entry.origin);
        return .{ .id = entry.id, .navigable = entry.navigable, .url = url, .api_key = entry.api_key, .api_id = entry.api_id, .origin = origin };
    }

    /// The entry a commit with `prepared` will make for `navigable` - its
    /// URL `url` and origin `origin` - as a snapshot owned by this history's
    /// allocator: the pageswap event's targetEntry, named before it exists.
    pub fn preparedSnapshot(self: *JointHistory, navigable: u64, url: []const u8, origin: []const u8, prepared: Prepared) !EntrySnapshot {
        const owned_url = try self.allocator.dupe(u8, url);
        errdefer self.allocator.free(owned_url);
        const owned_origin = try self.allocator.dupe(u8, origin);
        return .{ .id = prepared.id, .navigable = navigable, .url = owned_url, .api_key = prepared.api_key, .api_id = prepared.api_id, .origin = owned_origin };
    }

    /// Record the activation of the document a cross-document navigation
    /// of type `navigation_type` committed to the entry `entry_id`: its
    /// previousEntryForActivation (taken, owned by this history's
    /// allocator) and the entry as it is now.
    pub fn recordActivation(self: *JointHistory, entry_id: u64, navigation_type: NavigationType, previous: ?EntrySnapshot) !void {
        var owned_previous = previous;
        errdefer if (owned_previous) |*p| p.deinit(self.allocator);
        const entry = self.entryById(entry_id) orelse return error.NoSuchEntry;
        const now = try self.snapshot(entry);
        const activation: Activation = .{
            .navigation_type = navigation_type,
            .previous = owned_previous,
            .entry = now,
        };
        owned_previous = null;
        try self.setActivation(entry_id, activation);
    }

    /// Record `activation` (taken, its snapshots owned by this history's
    /// allocator) for the document of the entry `entry_id`'s document state:
    /// it replaces any other entry of that state's - one document state has
    /// one document at a time.
    pub fn setActivation(self: *JointHistory, entry_id: u64, activation: Activation) !void {
        var owned = activation;
        errdefer owned.deinit(self.allocator);
        const target = self.entryById(entry_id) orelse return error.NoSuchEntry;
        const kept = try self.allocator.create(Activation);
        var entries = self.entries.ofState(target.document_state);
        while (entries.next()) |entry| entry.dropActivation(self.allocator);
        kept.* = owned;
        target.activation = kept;
    }

    /// The activation recorded for `document_state`'s document, if any.
    pub fn activationOf(self: *const JointHistory, document_state: u64) ?*const Activation {
        var entries = self.entries.ofState(document_state);
        while (entries.next()) |entry| if (entry.activation) |a| return a;
        return null;
    }

    /// `navigateSameDocument` with its finalize at once
    /// (`finalizeSameDocument`): the entry is listed now - pushed one step on
    /// and made current, or in place of the current one. For a traversable
    /// with no traversal queue, and for native tests.
    pub fn commitSameDocument(self: *JointHistory, navigable: u64, url: []const u8, state: SerializedState, handling: HistoryHandling, api_state: ?SerializedState) !void {
        const nav = try self.navigateSameDocument(navigable, url, state, handling, api_state);
        _ = self.finalizeSameDocument(navigable, nav.entry, nav.replaces);
    }

    /// HTML "URL and history update steps" 2-7 and 10-11, and "navigate to a
    /// fragment" 6-14: a new entry on the navigable's active entry's document
    /// - sharing its document state, origin, resource, history policy
    /// container, not restored reasons and scroll restoration mode - with
    /// classic history API `state`, made the navigable's active entry now,
    /// and PENDING until `finalizeSameDocument` lists it. A replace keeps the
    /// replaced entry's navigation API key (step 6 / step 8). Its navigation
    /// API state is `api_state`, or, when null, the active entry's (a
    /// fragment navigation's). `state` and `api_state` are taken, on every
    /// path.
    ///
    /// The views read the new entry at once (`shownEntry`): for a push,
    /// History index + 1 and length = index + 1 ("these are temporary
    /// best-guess values for immediate synchronous access") and the
    /// navigation API's entry list cut after its current entry with the new
    /// one appended ("update the navigation API entries for a same-document
    /// navigation" step 4); for a replace, the current entry replaced in
    /// place (step 5). A view a waiting traversal holds is written so for the
    /// navigable's own document only.
    pub fn navigateSameDocument(self: *JointHistory, navigable: u64, url: []const u8, state: SerializedState, handling: HistoryHandling, api_state: ?SerializedState) !SameDocumentNavigation {
        self.entries.version += 1;
        const allocator = self.allocator;
        // Nothing changes unless all of it can: the entry comes last.
        var entry: Entry = .{ .id = 0, .navigable = navigable, .step = 0, .url = &.{}, .document_state = 0, .document = null, .state = state, .api_state = api_state orelse .undefined };
        errdefer entry.deinit(allocator);
        // Room for it in a view that a waiting traversal holds.
        const held = self.heldView(navigable);
        if (held) |view| try view.api_ids.ensureUnusedCapacity(allocator, 1);
        // The active entry as the document shows it: while a traversal that
        // changes the navigable waits, its step 8.2 has made the target
        // current, but the document still shows the entry it showed
        // (`displayedEntry`) until the traversal activates the target.
        const active = self.displayedEntry(navigable) orelse return error.NoCurrentEntry;
        entry.step = active.step;
        entry.url = try allocator.dupe(u8, url);
        entry.origin = try allocator.dupe(u8, active.origin);
        entry.document_state = active.document_state;
        entry.document = active.document;
        // And it goes on with the directive state, until another is given to it (`setDirective`).
        if (active.directive.value) |value| entry.directive = .{ .id = active.directive.id, .value = try allocator.dupe(u8, value) };
        // The document state is shared, so its resource and about base URL are too.
        if (active.resource) |r| entry.resource = try allocator.dupe(u8, r);
        entry.markup_left_out = active.markup_left_out;
        if (active.about_base_url) |u| entry.about_base_url = try allocator.dupe(u8, u);
        // And so are its initiator origin and request referrer.
        if (active.initiator_origin) |o| entry.initiator_origin = try allocator.dupe(u8, o);
        if (active.request_referrer) |r| entry.request_referrer = try allocator.dupe(u8, r);
        // And so is its history policy container.
        if (active.history_policy_container) |*c| entry.history_policy_container = try c.clone(allocator);
        // And its not restored reasons.
        if (active.not_restored_reasons) |*r| entry.not_restored_reasons = try r.clone(allocator);
        entry.keepable_response = active.keepable_response;
        entry.scroll_restoration_manual = active.scroll_restoration_manual;
        entry.protect_url = active.protect_url;
        if (api_state == null) entry.api_state = try active.api_state.clone(allocator);
        const replaces: ?u64 = if (handling == .replace) active.id else null;
        entry.api_key = if (replaces != null) active.api_key else self.randomUuid();
        entry.api_id = self.randomUuid();
        entry.pending = true;
        entry.pending_push = handling == .push;
        entry.pending_replaces = replaces orelse 0;
        entry.id = self.next_id;
        self.next_id += 1;
        const id = (try self.add(entry)).id;
        // The navigable displays it: a traversal's kept entry no longer is.
        _ = self.update_only.remove(navigable);
        // The views read it (`shownEntry`); one that a waiting traversal holds
        // is written as the synchronous steps write their own document's.
        if (held != null) self.writeSameDocumentView(navigable, id, handling);
        return .{ .entry = id, .replaces = replaces };
    }

    /// The view the synchronous steps write for `navigable`'s document while
    /// a waiting traversal holds it (see `navigateSameDocument`); room for it
    /// was made first.
    fn writeSameDocumentView(self: *JointHistory, navigable: u64, id: u64, handling: HistoryHandling) void {
        const view = self.heldView(navigable) orelse return;
        view.written = null;
        switch (handling) {
            .push => {
                view.shown.length = @min(view.shown.index + 2, self.most_steps);
                view.shown.index = view.shown.length - 1;
                if (view.api_ids.items.len > 0) {
                    view.api_ids.shrinkRetainingCapacity(view.api_index + 1);
                    view.api_ids.appendAssumeCapacity(id);
                    view.api_index = view.api_ids.items.len - 1;
                }
            },
            .replace => {
                if (view.api_ids.items.len > 0) view.api_ids.items[view.api_index] = id;
            },
        }
        view.api_current = id;
    }

    /// HTML "finalize a same-document navigation" steps 2-6 for the pending
    /// entry `entry_id` of `navigable`, run on the traversal queue; null when
    /// it is no longer pending.
    ///
    /// Step 2 reads "If targetNavigable's active session history entry is not
    /// targetEntry, then return." Deviation, stated (golden rule 2): taken
    /// literally, two synchronous navigations in one task lose an entry - the
    /// first finalize returns, since the second entry is active by then, and
    /// a replace of the first then finds nothing to replace
    /// (whatwg/html#10232, open). Every browser keeps every entry (wpt.fyi,
    /// WPT 07ce6e987a, Chrome 156 / Firefox 159 / Safari 27 all PASS:
    /// html/browsers/history/the-history-interface/combination_history_003
    /// and _004, history_back, history_go_minus; navigation-api/
    /// navigation-history-entry/current-basic and
    /// sameDocument-after-fragment-navigate; history-traversal/event-order/
    /// after-load-hash-twice). So a navigable's pending entries are a FIFO
    /// chain: this lists every earlier pending entry of the navigable, then
    /// this one. The case step 2 exists for - a traversal that activated
    /// another entry for the navigable since - drops the chain
    /// (`dropPending`; `settlePending` says what a document that is left keeps
    /// of it), and an inline cross-document commit lists it
    /// (`flushPending`; a queued one, `listCrossDocument`, runs after the
    /// finalize steps queued before it, and drops the navigable's chain
    /// made after it when its document is made active).
    ///
    /// Step 5: a push clears the forward session history and is listed at
    /// the current step + 1; a replace takes its replaced entry's place, at
    /// its step, with the current step as targetStep.
    ///
    /// Step 6, "apply the push/replace history step", runs here, inline, not
    /// as an apply with per-navigable tasks. Deviation, stated (lane nav2 E,
    /// integrator, 2026-10-29):
    /// - the spec's own nested apply resets the current step: a finalize that
    ///   jumps a waiting traversal (14.1) sets the step to its push's at its
    ///   step 20, and the traversal's step 20 sets it to the traversal's
    ///   target after; two nested finalize applies leave it at the earlier
    ///   push's (whatwg/html#10232, #12961: no engine resolves targets so);
    /// - the push/replace apply fires no event: its tasks are observable only
    ///   as WHEN the other documents see the new history.length - here, at
    ///   once - and the navigable's own view is the one its synchronous steps
    ///   wrote until its chain is listed;
    /// - the one residual difference: while a traversal waits, the views it
    ///   holds are written at its own update and step 18, so a non-changing
    ///   navigable's history.length between the jumped listing and that step
    ///   18 is the one it had.
    pub fn finalizeSameDocument(self: *JointHistory, navigable: u64, entry_id: u64, replaces: ?u64) ?Finalized {
        _ = replaces; // recorded on the pending entry (pending_replaces)
        if (!self.isPendingOf(navigable, entry_id)) return null;
        var removed = false;
        while (self.firstPending(navigable)) |entry| {
            const id = entry.id;
            const listed = self.listPending(entry);
            if (listed) |l| removed = removed or l.removed;
            if (id == entry_id) {
                const l = listed orelse return null;
                return .{ .step = l.step, .removed = removed };
            }
        }
        return null;
    }

    /// List the pending `entry` (see `finalizeSameDocument`): its step, or
    /// null when the entry it replaces is gone (it is dropped).
    ///
    /// One that a late navigable's page made (`held`) comes after that page's own,
    /// and the current step stays, as when it jumps the traversal that has not
    /// stepped aside, whose step 20 comes after it.
    fn listPending(self: *JointHistory, entry: *Entry) ?Finalized {
        self.entries.version += 1;
        const late = if (self.lateEntry(entry.navigable) != null) self.held.getPtr(entry.navigable) else null;
        if (entry.pending_push) {
            const after = if (late == null) self.current_step else self.lastShown();
            const removed = self.clearAfter(after, null);
            const step = after + 1;
            // A same-document step of the traversable is a link, or the
            // transition the browser's own navigation gave it (Chrome's
            // RendererDidNavigateToNewEntry: params.transition); a child's
            // is its step's clone.
            const transition: ?NavigationEntryRecord.Transition = if (entry.navigable == self.top_navigable) entry.pending_transition orelse .link else null;
            entry.pending_transition = null;
            self.entries.listAt(entry, step);
            self.introduceStep(entry, transition);
            // "Apply the push/replace history step" step 20, inline.
            if (late) |shown| shown.* = entry.id else self.current_step = step;
            const forgotten = self.forgetSteps();
            return .{ .step = step, .removed = removed or forgotten };
        }
        const replaced = self.entryById(entry.pending_replaces);
        if (replaced == null or replaced.?.pending or replaced.?.navigable != entry.navigable) {
            // "Replace entryToReplace with targetEntry in targetEntries": it
            // is no longer there - nothing to put the entry in place of.
            self.entries.remove(entry);
            return null;
        }
        const old = replaced.?;
        entry.stands_in = false;
        entry.pending_replaces = 0;
        // One activation per document state: it stays with the state.
        entry.dropActivation(self.allocator);
        entry.activation = old.activation;
        old.activation = null;
        // The browser's record of the step stays, whole, with the entry in
        // the replaced one's place: its id and its transition (Chrome 160:
        // history.replaceState and location.replace('#x') keep both, at the
        // top level and in a frame; RendererDidNavigateToExistingEntry
        // reuses the last committed entry, its transition untouched - the
        // TODO there, crbug.com/40532777).
        if (entry.navigation_entry) |*record| record.deinit(self.allocator);
        entry.navigation_entry = old.navigation_entry;
        old.navigation_entry = null;
        entry.pending_transition = null;
        if (late) |shown| if (shown.*.? == old.id) {
            shown.* = entry.id;
        };
        self.entries.listInPlaceOf(entry, old);
        return .{ .step = self.current_step, .removed = false };
    }

    /// The step of the last entry that a late navigable shows, or the current one
    /// when that is later.
    fn lastShown(self: *const JointHistory) u32 {
        var step = self.current_step;
        for (self.held.keys()) |navigable| if (self.lateEntry(navigable)) |shown| {
            step = @max(step, shown.step);
        };
        return step;
    }

    /// A traversal activated another entry for `navigable` ("activate
    /// history entry", or a cross-document traversal's new document): its
    /// pending entries are dropped, unlisted - "finalize a same-document
    /// navigation" step 2's case - and its view reads the listed ones again
    /// (unless held).
    pub fn dropPending(self: *JointHistory, navigable: u64) void {
        while (self.lastPending(navigable)) |entry| self.entries.remove(entry);
    }

    /// `navigable`'s document is left for another one: what it did with the history
    /// as it went, in its pageswap, pagehide or visibilitychange, comes to this.
    ///
    /// STATED DEVIATION ([ruling str652-67]; docs/deviations.md; GitHub #1006): what
    /// it wrote into its own entry (history.replaceState()) is that entry's, and it
    /// has it when the user comes back. By the letter of "finalize a same-document
    /// navigation" step 2 that is lost: its steps run on the traversal queue, where
    /// the next document's entry is the active one by then. Chrome 160 and Firefox
    /// 162 keep it: a page that puts its scroll place, or what the user had opened,
    /// into its entry as it is left counts on it.
    ///
    /// An entry that it added then is not listed (`dropPending`), nor what it wrote
    /// into that one, as step 2 has it: it would be the entry of the document that
    /// is there now, and take the forward ones away. Nor is what it wrote when it
    /// had no entry any more, `next`, the entry of the document that comes, having
    /// taken its place (location.replace()): it is lost, as in the browsers.
    ///
    /// Null when nothing of its waited to be listed.
    pub fn settlePending(self: *JointHistory, navigable: u64, next: u64) ?Settled {
        const last = self.lastPending(navigable) orelse return null;
        var settled: Settled = .{ .shown = last.id };
        while (self.firstPending(navigable)) |entry| {
            // Made by no script: it waits for its frame's first page (`takeUp`).
            if (entry.stands_in) return null;
            if (entry.pending_push or entry.pending_replaces == next) {
                self.dropPending(navigable);
                break;
            }
            const id = entry.id;
            if (self.listPending(entry) != null) settled.own = id;
        }
        return settled;
    }

    /// Every pending entry is listed, in order, now - an inline
    /// cross-document commit (see commitPreparedDocument).
    fn flushPending(self: *JointHistory) void {
        var i: usize = 0;
        while (i < self.entries.pending.items.len) {
            const pending = self.entries.pending.items[i];
            // One that stands in for its navigable's entry was made by no
            // synchronous navigation, and waits for no finalize (`takeUp`).
            if (pending.stands_in and self.lastPending(pending.navigable) == pending) {
                i += 1;
                continue;
            }
            // Its navigable's chain in order: the first is this one or
            // before it.
            _ = self.listPending(self.firstPending(pending.navigable) orelse pending);
            i = 0;
        }
    }

    /// Whether the entry `entry_id` is pending (see the file comment).
    pub fn isPending(self: *const JointHistory, entry_id: u64) bool {
        const entry = self.entries.byId(entry_id) orelse return false;
        return entry.pending;
    }

    fn isPendingOf(self: *const JointHistory, navigable: u64, entry_id: u64) bool {
        const entry = self.entries.byId(entry_id) orelse return false;
        return entry.pending and entry.navigable == navigable;
    }

    /// Whether `navigable` has pending entries.
    pub fn hasPending(self: *const JointHistory, navigable: u64) bool {
        return self.firstPending(navigable) != null;
    }

    /// Whether a pending push - which clears the forward history when it is
    /// listed - waits to be finalized.
    pub fn hasPendingPush(self: *const JointHistory) bool {
        return self.entries.pending_pushes > 0;
    }

    fn lastPending(self: *const JointHistory, navigable: u64) ?*Entry {
        const pending = self.entries.pendingOf(navigable);
        return if (pending.len == 0) null else pending[pending.len - 1];
    }

    fn firstPending(self: *const JointHistory, navigable: u64) ?*Entry {
        const pending = self.entries.pendingOf(navigable);
        return if (pending.len == 0) null else pending[0];
    }

    /// Whether the navigation API entry list `navigable`'s document reads
    /// has an entry whose key is `key` - with no view, the history does.
    pub fn viewHasKey(self: *JointHistory, navigable: u64, key: *const [36]u8) bool {
        if (self.viewOf(navigable)) |view| {
            for (view.api_ids.items) |id| {
                const entry = self.entryById(id) orelse continue;
                if (std.mem.eql(u8, &entry.api_key, key)) return true;
            }
            return false;
        }
        return self.entryByKey(navigable, key) != null;
    }

    /// Whether `document_state`'s document came from a response the
    /// back/forward cache may keep (`Entry.keepable_response`).
    pub fn keepableResponse(self: *const JointHistory, document_state: u64) bool {
        var entries = self.entries.ofState(document_state);
        const entry = entries.next() orelse return false;
        return entry.keepable_response;
    }

    /// Record whether `document_state`'s document came from a response the
    /// back/forward cache may keep - on every entry of the state.
    pub fn setKeepableResponse(self: *JointHistory, document_state: u64, keepable: bool) void {
        var entries = self.entries.ofState(document_state);
        while (entries.next()) |entry| {
            self.entries.changed(entry);
            entry.keepable_response = keepable;
        }
    }

    /// Whether an entry of `document_state` is still in the history.
    pub fn hasDocumentState(self: *const JointHistory, document_state: u64) bool {
        var entries = self.entries.ofState(document_state);
        return entries.next() != null;
    }

    /// The entry that `document_state`'s document began at: its listed entry
    /// with the least step.
    pub fn firstEntryOf(self: *const JointHistory, document_state: u64) ?*Entry {
        return self.entries.firstOfState(document_state);
    }

    /// HTML "populate a session history entry" step 7.2.3: `document_state`'s
    /// history policy container becomes a clone of `container` - on every
    /// entry of the state.
    pub fn setHistoryPolicyContainer(self: *JointHistory, document_state: u64, container: *const PolicyContainer) !void {
        var entries = self.entries.ofState(document_state);
        while (entries.next()) |entry| {
            const copy = try container.clone(self.allocator);
            self.entries.changed(entry);
            entry.dropHistoryPolicyContainer();
            entry.history_policy_container = copy;
        }
    }

    /// HTML "build not restored reasons for document state" step 7:
    /// `document_state`'s not restored reasons become `reasons` (taken) - a
    /// copy on every entry of the state. Out of memory, an entry keeps none.
    pub fn setNotRestoredReasons(self: *JointHistory, document_state: u64, reasons: NotRestoredReasons) void {
        var owned = reasons;
        defer owned.deinit(self.allocator);
        var entries = self.entries.ofState(document_state);
        while (entries.next()) |entry| {
            self.entries.changed(entry);
            entry.dropNotRestoredReasons(self.allocator);
            entry.not_restored_reasons = owned.clone(self.allocator) catch null;
        }
    }

    /// The back/forward cache evicted the document `document_state` kept, for
    /// `reason`, about the document of its page whose node in the state's
    /// tree is `node` (NotRestoredReasons.recordEviction: null for a
    /// document not exposed, which puts "masked" on the root) - on every
    /// entry of the state, so the document a traversal loads for it says why
    /// it was not restored (GitHub #592).
    ///
    /// HTML "destroy a document and its descendants" step 1, which the user
    /// agent runs for a document that is not fully active (an eviction):
    /// "make document unsalvageable" given the document and the reason
    /// (the cache does that part), then, for a top-level traversable's
    /// document, "build not restored reasons for a top-level traversable and
    /// its descendants" given its node navigable. Stated deviation
    /// ([ruling nrr1-1]; docs/deviations.md): read literally, that build
    /// reads the navigable's ACTIVE document - the page shown now, not the
    /// evicted one - and step 7 writes the navigable's active entry's
    /// document state, so the evicted entry would keep the empty reasons its
    /// unload built and its next document would report nothing
    /// (whatwg/html#13471): Crane writes the evicted document's own document
    /// state. And rather than walk the kept page's frame tree again (its
    /// iframes' navigables are parked off its navigable while it is kept),
    /// it adds the reason to the tree that page's unload built (step 19): a
    /// kept page runs no script and no task, so a new build would give that
    /// tree plus the reason. Chrome, the one
    /// engine that ships NotRestoredReasons, likewise replaces the entry's
    /// tree at the eviction with one carrying the reason on the evicted
    /// frame (render_frame_host_impl.cc
    /// EvictFromBackForwardCacheWithFlattenedAndTreeReasons, chromium
    /// 5e51fcf5dd82); Firefox 161 and Safari 27.3 ship none.
    ///
    /// Out of memory, an entry keeps what it had.
    pub fn addNotRestoredReason(self: *JointHistory, document_state: u64, node: ?u32, reason: NotRestoredReason) void {
        var entries = self.entries.ofState(document_state);
        while (entries.next()) |entry| {
            self.entries.changed(entry);
            entry.addNotRestoredReason(self.allocator, node, reason) catch {};
        }
    }

    /// The not restored reasons of the document state of the entry whose id
    /// is `entry_id`, if it has them. BORROWED: the entry keeps them.
    pub fn notRestoredReasons(self: *JointHistory, entry_id: u64) ?*const NotRestoredReasons {
        const entry = self.entryById(entry_id) orelse return null;
        if (entry.not_restored_reasons) |*reasons| return reasons;
        return null;
    }

    /// The document state whose document is `document`, if an entry still
    /// has it.
    pub fn documentStateOf(self: *const JointHistory, document: *anyopaque) ?u64 {
        return self.entries.stateOf(document);
    }

    /// The history policy container of the document state of the entry whose
    /// id is `entry_id`, if it has one. BORROWED: the entry keeps it.
    pub fn historyPolicyContainer(self: *JointHistory, entry_id: u64) ?*const PolicyContainer {
        const entry = self.entryById(entry_id) orelse return null;
        if (entry.history_policy_container) |*container| return container;
        return null;
    }

    /// navigation.updateCurrentEntry() and navigate()'s state: `navigable`'s
    /// current entry's navigation API state becomes `api_state` (taken).
    pub fn setCurrentApiState(self: *JointHistory, navigable: u64, api_state: SerializedState) !void {
        var owned = api_state;
        const entry = self.currentEntry(navigable) orelse {
            owned.deinit(self.allocator);
            return error.NoCurrentEntry;
        };
        self.entries.changed(entry);
        entry.api_state.deinit(self.allocator);
        entry.api_state = owned;
    }

    /// updateCurrentEntry() step 4 writes the entry captured before
    /// serialization, which can run script that changes the current entry.
    /// Takes `api_state` on every path, including a removed entry.
    pub fn setEntryApiState(self: *JointHistory, entry_id: u64, api_state: SerializedState) void {
        var owned = api_state;
        const entry = self.entryById(entry_id) orelse {
            // Disposed NavigationHistoryEntries currently expose undefined
            // state; retaining their serialized state is separate work.
            owned.deinit(self.allocator);
            return;
        };
        self.entries.changed(entry);
        entry.api_state.deinit(self.allocator);
        entry.api_state = owned;
    }

    /// HTML "get session history entries for the navigation API" for
    /// `navigable` at the current step: its entries, by step, that are
    /// contiguous with its current one and same origin with it, into `out`.
    /// Returns the current entry's index there. (The spec's backward walk
    /// reads "while i > 0", which would leave the first entry out; every
    /// engine, and WPT, includes it.)
    pub fn apiEntries(self: *JointHistory, navigable: u64, allocator: Allocator, out: *std.ArrayListUnmanaged(*Entry)) !usize {
        out.clearRetainingCapacity();
        const current = self.activeEntry(navigable) orelse return 0;
        const run = sameOriginRun(self.entries.listedOf(navigable), current) orelse return 0;
        try out.appendSlice(allocator, run.entries);
        return run.index;
    }

    /// HTML "document state" initiator origin and request referrer of
    /// `document_state` (`Entry.initiator_origin`): copies on every entry of
    /// the state. Out of memory, an entry keeps none.
    pub fn setInitiator(self: *JointHistory, document_state: u64, initiator_origin: ?[]const u8, request_referrer: ?[]const u8) void {
        var entries = self.entries.ofState(document_state);
        while (entries.next()) |entry| {
            self.entries.changed(entry);
            entry.dropInitiator(self.allocator);
            entry.initiator_origin = if (initiator_origin) |o| self.allocator.dupe(u8, o) catch null else null;
            entry.request_referrer = if (request_referrer) |r| self.allocator.dupe(u8, r) catch null else null;
        }
    }

    /// The entry `entry_id` has a directive state of its own, with `value`; the entries that had its state keep it. What it has now: borrowed.
    pub fn setDirective(self: *JointHistory, entry_id: u64, value: ?[]const u8) !DirectiveState {
        const entry = self.entryById(entry_id) orelse return error.NoCurrentEntry;
        const copy = if (value) |its| try self.allocator.dupe(u8, its) else null;
        self.entries.changed(entry);
        if (entry.directive.value) |old| self.allocator.free(old);
        entry.directive = .{ .id = if (copy == null) 0 else self.next_id, .value = copy };
        if (copy != null) self.next_id += 1;
        return entry.directive;
    }

    /// Record `resource` - a srcdoc document's markup - as the document
    /// state's resource of the entry `entry_id` (a cross-document finalize's
    /// new entry, before its navigable's current entry is it).
    pub fn setEntryResource(self: *JointHistory, entry_id: u64, resource: ?[]const u8) !void {
        const entry = self.entryById(entry_id) orelse return error.NoCurrentEntry;
        const copy: ?[]u8 = if (resource) |r| try self.allocator.dupe(u8, r) else null;
        self.entries.changed(entry);
        if (entry.resource) |old| self.allocator.free(old);
        entry.resource = copy;
        entry.markup_left_out = false;
    }

    /// HTML 7.4.6.5 "save persisted state" step 2: `bytes` (taken, owned by
    /// this history's allocator; null for none) become the persisted user
    /// state of the entry `entry_id`, replacing what it held. False, and
    /// `bytes` freed, when the entry is gone.
    pub fn setPersistedUserState(self: *JointHistory, entry_id: u64, bytes: ?[]u8) bool {
        const entry = self.entryById(entry_id) orelse {
            if (bytes) |b| self.allocator.free(b);
            return false;
        };
        self.entries.changed(entry);
        if (entry.persisted_user_state) |old| self.allocator.free(old);
        entry.persisted_user_state = bytes;
        return true;
    }

    /// The persisted user state of the entry `entry_id`, borrowed until the
    /// history next changes; null when it has none or is gone.
    pub fn persistedUserState(self: *JointHistory, entry_id: u64) ?[]const u8 {
        const entry = self.entryById(entry_id) orelse return null;
        return entry.persisted_user_state;
    }

    /// Record `resource` - a srcdoc document's markup - as the document
    /// state's resource of `navigable`'s current entry.
    pub fn setCurrentResource(self: *JointHistory, navigable: u64, resource: ?[]const u8) !void {
        const entry = self.currentEntry(navigable) orelse return error.NoCurrentEntry;
        const copy: ?[]u8 = if (resource) |r| try self.allocator.dupe(u8, r) else null;
        self.entries.changed(entry);
        if (entry.resource) |old| self.allocator.free(old);
        entry.resource = copy;
        entry.markup_left_out = false;
    }

    /// Record `url` as the document state's about base URL of `entry_id`
    /// (HTML "navigate" step 22.3 / "document state"'s about base URL).
    pub fn setEntryAboutBaseUrl(self: *JointHistory, entry_id: u64, url: ?[]const u8) !void {
        const entry = self.entryById(entry_id) orelse return error.NoCurrentEntry;
        const copy: ?[]u8 = if (url) |u| try self.allocator.dupe(u8, u) else null;
        self.entries.changed(entry);
        if (entry.about_base_url) |old| self.allocator.free(old);
        entry.about_base_url = copy;
    }

    /// Record `url` as the document state's about base URL of `navigable`'s
    /// current entry.
    pub fn setCurrentAboutBaseUrl(self: *JointHistory, navigable: u64, url: ?[]const u8) !void {
        const entry = self.currentEntry(navigable) orelse return error.NoCurrentEntry;
        const copy: ?[]u8 = if (url) |u| try self.allocator.dupe(u8, u) else null;
        self.entries.changed(entry);
        if (entry.about_base_url) |old| self.allocator.free(old);
        entry.about_base_url = copy;
    }

    /// The document state's about base URL of `entry_id`, borrowed until the
    /// history next changes; null when it has none or is gone.
    pub fn entryAboutBaseUrl(self: *JointHistory, entry_id: u64) ?[]const u8 {
        const entry = self.entryById(entry_id) orelse return null;
        return entry.about_base_url;
    }

    fn commit(self: *JointHistory, navigable: u64, url: []const u8, doc_state: u64, document: ?*anyopaque, origin: []const u8, handling: HistoryHandling, prepared: Prepared) !void {
        self.entries.version += 1;
        // A document committed to the navigable is the one it displays.
        _ = self.update_only.remove(navigable);
        switch (handling) {
            .push => {
                self.settleApply();
                _ = self.clearAfter(self.current_step, navigable);
                const step = self.current_step + 1;
                const entry = try self.append(navigable, step, url, doc_state, document, origin, prepared);
                self.introduceStep(entry, null);
                self.current_step = step;
                _ = self.forgetSteps();
            },
            .replace => {
                const current = self.listedCurrentEntry(navigable) orelse {
                    _ = try self.append(navigable, self.current_step, url, doc_state, document, origin, prepared);
                    return;
                };
                if (self.replacesStepAlone(navigable)) {
                    const step = self.current_step;
                    const later = self.nextStepOf(navigable, current, step);
                    try self.entries.roomToBound();
                    const entry = try self.append(navigable, step, url, doc_state, document, origin, prepared);
                    self.takeStepRecord(entry);
                    // The old entry is the navigable's again after this step:
                    // the new one is this step's alone - or the old one, which
                    // began here, begins there now.
                    if (later) |again| {
                        if (current.step < step) self.entries.bound(entry, step) else self.moveToStep(current, again);
                    }
                    return;
                }
                const owned_url = try self.allocator.dupe(u8, url);
                errdefer self.allocator.free(owned_url);
                const owned_origin = try self.allocator.dupe(u8, origin);
                errdefer self.allocator.free(owned_origin);
                try self.entries.roomToRenew();
                // Nothing fails from here.
                self.allocator.free(current.url);
                current.url = owned_url;
                self.allocator.free(current.origin);
                current.origin = owned_origin;
                current.state.deinit(self.allocator);
                current.state = .null;
                current.api_state.deinit(self.allocator);
                current.api_state = .undefined;
                current.api_key = prepared.api_key;
                current.api_id = prepared.api_id;
                // A new document state has a resource, a history policy
                // container and an activation of its own, if any.
                if (current.resource) |r| self.allocator.free(r);
                current.resource = null;
                current.markup_left_out = false;
                if (current.about_base_url) |u| self.allocator.free(u);
                current.about_base_url = null;
                current.dropInitiator(self.allocator);
                current.dropHistoryPolicyContainer();
                current.dropActivation(self.allocator);
                self.entries.renew(current, doc_state, document);
                self.entries.setId(current, prepared.id);
                // The step's record may be with an entry of one of the old
                // document's frames, which goes with it.
                if (navigable == self.top_navigable and current.navigation_entry == null) self.takeStepRecord(current);
            },
        }
    }

    // ---------------------------------------------------------------------
    // The browser's step records (NavigationEntryRecord: user agent data,
    // recorded here and read only by `navigationEntries`)
    // ---------------------------------------------------------------------

    /// The record of `step`: the one its introducing entry carries.
    fn stepRecord(self: *JointHistory, step: u32) ?*NavigationEntryRecord {
        return &(self.recorded(step) orelse return null).navigation_entry.?;
    }

    /// The entry that carries the record of `step`.
    fn recorded(self: *JointHistory, step: u32) ?*Entry {
        var entries = self.entries.ofStep(step);
        while (entries.next()) |entry| if (entry.navigation_entry != null) return entry;
        return null;
    }

    /// `entry` introduces its step: its record is a clone of
    /// the current step's (Chrome's NavigationEntryImpl::CloneAndReplace),
    /// under the entry's own id (CloneAndReplace never copies the unique
    /// id), with `transition` when given. A top-level cross-document commit
    /// then records its own (`recordNavigationEntry`). Out of memory: no
    /// record.
    fn introduceStep(self: *JointHistory, entry: *Entry, transition: ?NavigationEntryRecord.Transition) void {
        self.entries.changed(entry);
        var record: NavigationEntryRecord = if (self.stepRecord(self.current_step)) |from|
            from.clone(self.allocator) catch return
        else
            .{};
        if (transition) |t| record.transition = t;
        record.id = entry.id;
        // The title that the document has had since it made the entry.
        if (entry.navigation_entry) |*old| {
            std.mem.swap([]u8, &old.title, &record.title);
            old.deinit(self.allocator);
        }
        entry.navigation_entry = record;
    }

    /// `entry` took the place of its step alone
    /// (`replacesStepAlone`): the step's record is its own from now on, with
    /// the entry that is the step's - whole, as a replace in a frame keeps
    /// it, until a top-level commit records its own (`recordNavigationEntry`).
    fn takeStepRecord(self: *JointHistory, entry: *Entry) void {
        var others = self.entries.ofStep(entry.step);
        while (others.next()) |other| {
            if (other == entry or other.navigation_entry == null) continue;
            self.entries.changed(entry);
            self.entries.changed(other);
            entry.navigation_entry = other.navigation_entry;
            other.navigation_entry = null;
            return;
        }
    }

    /// A top-level cross-document commit of entry `entry_id` - how its
    /// navigation came (`transition`) and the URL it was asked for: Chrome's
    /// new NavigationEntry for the document, under a new id (the entry's;
    /// a replace too - RendererDidNavigateToNewEntry's replacement entry),
    /// which has no title yet. Nothing when the entry introduced no step,
    /// or out of memory.
    pub fn recordNavigationEntry(self: *JointHistory, entry_id: u64, transition: NavigationEntryRecord.Transition, user_typed_url: []const u8) void {
        const entry = self.entryById(entry_id) orelse return;
        const record = if (entry.navigation_entry) |*r| r else return;
        const owned = self.allocator.dupe(u8, user_typed_url) catch return;
        self.entries.changed(entry);
        self.allocator.free(record.user_typed_url);
        record.user_typed_url = owned;
        self.allocator.free(record.title);
        record.title = &.{};
        record.transition = transition;
        record.id = entry_id;
    }

    /// The pending entry `entry_id` - a same-document push of the
    /// traversable that the browser itself made - is listed with
    /// `transition` (`Entry.pending_transition`). Nothing for an entry that
    /// is not a pending push of the traversable.
    pub fn setPendingTransition(self: *JointHistory, entry_id: u64, transition: NavigationEntryRecord.Transition) void {
        const entry = self.entryById(entry_id) orelse return;
        if (!entry.pending or !entry.pending_push or entry.navigable != self.top_navigable) return;
        entry.pending_transition = transition;
    }

    /// The traversable's active document's title is `title` now: the
    /// record of the step that document stands for takes it (Chrome:
    /// WebContentsImpl::UpdateTitle sets the title of the entry the document
    /// committed; the others keep theirs). While an apply runs that is its
    /// target step (`viewStep`): a new document's parsed title arrives
    /// inside its commit, before step 20 moves the current step there.
    ///
    /// The document's entry may be one that waits for its finalize: a
    /// pushState() and the title it set after are one task. The title is that
    /// entry's then, which has its record with it when it is listed
    /// (`introduceStep`), and the entry before keeps its own (Chrome 160,
    /// wpt-results/lanes/str652/old4-evidence/chrome160-titles.txt).
    pub fn recordTitle(self: *JointHistory, title: []const u8) void {
        const top = self.top_navigable orelse return;
        const entry = if (self.lastPending(top)) |entry| blk: {
            if (entry.pending_replaces != 0) break :blk self.recorded(self.viewStep()) orelse return;
            if (entry.navigation_entry == null) {
                self.entries.changed(entry);
                entry.navigation_entry = .{};
            }
            break :blk entry;
        } else self.recorded(self.viewStep()) orelse return;
        const record = &entry.navigation_entry.?;
        if (std.mem.eql(u8, record.title, title)) return;
        const owned = self.allocator.dupe(u8, title) catch return;
        self.entries.changed(entry);
        self.allocator.free(record.title);
        record.title = owned;
    }

    /// The browser's own reload of the traversable (its reload button, CDP
    /// Page.reload) begins: the current step's record says so - Chrome's
    /// NavigationControllerImpl::Reload sets the entry's transition to
    /// RELOAD as it starts, the entry keeping its id. A reload the page
    /// makes (location.reload(), history.go(0)) changes no record: Chrome
    /// commits it as an existing entry, its transition untouched (Chrome
    /// 160, the probe's "reload" and "script" cases).
    pub fn recordReload(self: *JointHistory) void {
        const entry = self.recorded(self.current_step) orelse return;
        self.entries.changed(entry);
        entry.navigation_entry.?.transition = .reload;
    }

    /// The traversable's history, saved past its documents (`Saved`; GH
    /// #420): what the browser keeps of a tab whose renderer crashed, on that
    /// renderer's Browser before it ends. The crash took the documents, so
    /// their frames have left with them (`leaveWithDocument`): the frames'
    /// entries are saved as the nested histories they are now, but for those
    /// of the frames that script made. Pending entries are not saved (a
    /// synchronous navigation not listed yet).
    pub fn save(self: *JointHistory, allocator: Allocator) !Saved {
        const top = self.top_navigable orelse return error.NoTraversable;
        {
            const frames = try allocator.dupe(u64, self.entries.nested.keys());
            defer allocator.free(frames);
            _ = self.leaveWithDocument(frames);
        }
        var entries: std.ArrayListUnmanaged(Entry) = .empty;
        errdefer {
            for (entries.items) |*entry| entry.deinit(allocator);
            entries.deinit(allocator);
        }
        var all = self.entries.all();
        while (all.next()) |entry| {
            if (entry.pending) continue;
            try entries.ensureUnusedCapacity(allocator, 1);
            var copy = try entry.cloneSaved(allocator);
            errdefer copy.deinit(allocator);
            // The back/forward cache kept its page, or it was the one shown.
            if (entry.navigable == top and entry.document != null) try copy.addNotRestoredReason(allocator, 0, .renderer_crashed);
            entries.appendAssumeCapacity(copy);
        }
        var nested: std.ArrayListUnmanaged(NestedHistory) = .empty;
        errdefer {
            for (nested.items) |*record| record.deinit(allocator);
            nested.deinit(allocator);
        }
        for (self.entries.states.keys()) |state| for (self.entries.nestedIn(state)) |record| {
            try nested.ensureUnusedCapacity(allocator, 1);
            nested.appendAssumeCapacity(try record.clone(allocator));
        };
        const saved_nested = try nested.toOwnedSlice(allocator);
        errdefer {
            for (saved_nested) |*record| record.deinit(allocator);
            allocator.free(saved_nested);
        }
        const shown = self.committedStep();
        return .{ .entries = try entries.toOwnedSlice(allocator), .nested = saved_nested, .top = top, .current_step = self.usedStepAtOrBefore(shown) orelse shown, .next_id = self.next_id };
    }

    /// The history as `save` would save it now, described; it stays as it is. In list order.
    pub fn describe(self: *JointHistory, arena: Allocator) !Description {
        const lines = try self.describeLines(arena);
        const entries = try arena.alloc(Described, lines.items.len);
        for (lines.items, entries) |*line, *entry| entry.* = try line.described(arena);
        var description = lines.description;
        description.entries = entries;
        return description;
    }

    /// An entry as `describe` has it, or most of the time as it is: that is told by its id to whoever knows it.
    pub const Line = struct {
        entry: *const Entry,
        step: u32,
        until: ?u32,
        /// Where it is not the entry's own (`altered`).
        record: ?Described.Record = null,
        /// It is told otherwise than it is: `Entry.version` says nothing of that.
        altered: bool = false,

        pub fn described(self: *const Line, arena: Allocator) Allocator.Error!Described {
            var entry: Described = try .of(self.entry, arena);
            entry.step = self.step;
            entry.until = self.until;
            if (self.altered) entry.record = self.record;
            return entry;
        }

        fn alter(self: *Line) void {
            if (self.altered) return;
            self.altered = true;
            self.record = if (self.entry.navigation_entry) |*record| .of(record) else null;
        }
    };

    pub const Lines = struct {
        items: []const Line,
        /// A step is of a frame that no line is of: a client may have its record's id, and has nothing else of it.
        names_others: bool,
        /// All but its entries.
        description: Description,
    };

    /// `describe`, with a line for each entry in the place of its description: what a page's process tells the browser of each change
    /// is made of these (devtools/held_tab.zig).
    pub fn describeLines(self: *JointHistory, arena: Allocator) !Lines {
        const top = self.top_navigable orelse return error.NoTraversable;
        const shown = self.committedStep();
        const goes_to = self.viewStep();
        var lines: std.ArrayListUnmanaged(Line) = try .initCapacity(arena, self.entries.len());
        var current_step: ?u32 = null;
        var listed_step: ?u32 = null;
        var names_others = false;
        // Most entries are of the same navigable as the one before.
        var asked: struct { navigable: u64, outlives: bool } = .{ .navigable = top, .outlives = true };
        var all = self.entries.all();
        while (all.next()) |entry| {
            if (entry.pending) continue;
            if (entry.navigable != asked.navigable) asked = .{ .navigable = entry.navigable, .outlives = self.outlivesDocument(entry.navigable) };
            if (!asked.outlives) {
                if (entry.navigation_entry != null) names_others = true;
                continue;
            }
            lines.appendAssumeCapacity(.{ .entry = entry, .step = entry.step, .until = entry.until });
            if (entry.step <= shown) current_step = @max(current_step orelse 0, entry.step);
            if (entry.step <= goes_to) listed_step = @max(listed_step orelse 0, entry.step);
        }
        // The browser's record of a step goes on with another entry of it where the entry that has it
        // goes with its frame (`handOnRecord`).
        if (self.entries.nested.count() > 0) {
            all = self.entries.all();
            while (all.next()) |entry| {
                if (entry.pending or entry.navigation_entry == null or self.outlivesDocument(entry.navigable)) continue;
                var others = self.entries.ofStep(entry.step);
                const heir = while (others.next()) |other| {
                    if (other.navigation_entry == null and self.outlivesDocument(other.navigable)) break other;
                } else continue;
                for (lines.items) |*line| if (line.entry == heir) {
                    line.alter();
                    line.record = .of(&entry.navigation_entry.?);
                };
            }
        }
        // One that a script has made and that nothing has listed yet stands where it will be listed
        // (`listPending`), as the documents' views have it: the script may never come to its end. In all
        // three browsers the browser's process hears of it as the script makes it.
        var at = shown;
        var record: Described.Record = if (self.stepRecord(at)) |it| .of(it) else .of(&.{});
        for (self.entries.pending.items) |entry| {
            const goes_on = self.outlivesDocument(entry.navigable);
            const own: ?Described.Record = if (entry.navigation_entry) |*it| .of(it) else null;
            if (entry.pending_push) {
                var kept: usize = 0;
                for (lines.items) |line| {
                    if (line.step > at) continue;
                    lines.items[kept] = line;
                    if (line.until) |last| if (last >= at) {
                        lines.items[kept].alter();
                        lines.items[kept].until = null;
                    };
                    kept += 1;
                }
                lines.shrinkRetainingCapacity(kept);
                at += 1;
                record.id = entry.id;
                if (entry.navigable == top) record.transition = entry.pending_transition orelse .link;
                if (own) |its| record.title = its.title;
                if (!goes_on) {
                    names_others = true;
                    continue;
                }
                lines.appendAssumeCapacity(.{ .entry = entry, .step = at, .until = null, .record = record, .altered = true });
                current_step = at;
            } else if (goes_on) for (lines.items) |*line| if (line.entry.id == entry.pending_replaces) {
                line.alter();
                line.entry = entry;
                break;
            };
        }
        var nested: std.ArrayListUnmanaged(Description.DescribedNested) = .empty;
        if (self.entries.nested.count() > 0) for (self.entries.states.keys()) |state| for (self.entries.nestedIn(state)) |of| {
            if (!self.outlivesDocument(of.navigable)) continue;
            for (lines.items) |*line| {
                if (line.entry.document_state == state) break;
            } else continue;
            try nested.append(arena, .{ .navigable = of.navigable, .document_state = of.document_state, .name = of.name, .place = of.place });
        };
        return .{ .items = lines.items, .names_others = names_others, .description = .{ .entries = &.{}, .nested = nested.items, .top = top, .current_step = current_step orelse shown, .listed_step = if (at == shown) listed_step orelse goes_to else current_step orelse at, .next_id = self.next_id } };
    }

    /// Whether the entries of `navigable` stay once its document has gone, and those of the
    /// documents around it: not those of a frame that script made, nor of one in such a
    /// frame (`leaveWithDocument`).
    fn outlivesDocument(self: *JointHistory, navigable: u64) bool {
        var at = navigable;
        while (self.entries.nestedOf(at)) |record| {
            if (record.place == .by_script) return false;
            const container = self.entries.firstOfState(record.document_state) orelse return false;
            at = container.navigable;
        }
        return true;
    }

    /// `navigable`, a new traversable on its initial entry, takes the saved
    /// history `saved` in place of that entry (GH #420): copies of its
    /// entries, under their ids, steps, records and navigation API keys,
    /// with no document - each is populated again when a traversal or the
    /// reload reaches it, as Chrome loads a revived tab's entries afresh
    /// (result2-chrome-history.txt: back after the reload loads one again)
    /// - and its current step; entries sharing a document state still share
    /// one. The nested histories come with them, left by navigables this
    /// history never had, for the frames of the documents to take up
    /// (`takeUp`). `current` says what the current entry keeps
    /// (`RestoreCurrent`).
    /// The navigable's active document stays the one it has until the host
    /// navigates, reloads or traverses. error.HistoryBusy, nothing changed,
    /// when the navigable has more than its initial entry or an apply runs.
    pub fn restore(self: *JointHistory, navigable: u64, saved: *const Saved, current: RestoreCurrent) !void {
        self.entries.version += 1;
        const own = self.entries.countOf(navigable).all;
        if (self.apply != null or self.entries.pending.items.len != 0 or own > 1 or self.entries.len() != own) return error.HistoryBusy;
        const allocator = self.allocator;
        // The whole history as it will be: nothing changes unless all of it
        // can be made.
        var restored: HistoryEntries = .init(allocator);
        restored.changes = self.entries.changes;
        restored.version = self.entries.version;
        errdefer restored.deinit();
        const view = try self.views.getOrPut(allocator, navigable);
        if (!view.found_existing) view.value_ptr.* = .{};
        try self.left.ensureUnusedCapacity(allocator, saved.nested.len);

        // A tag for each nested history that no navigable of this Browser
        // has as its id: those count up from 1.
        var tags: std.AutoArrayHashMapUnmanaged(u64, u64) = .empty;
        defer tags.deinit(allocator);
        for (saved.nested, 0..) |*record, i| try tags.put(allocator, record.navigable, std.math.maxInt(u64) - @as(u64, i));
        // New document state ids, one per saved state: they are this
        // history's (the saved ones were another's).
        var states: std.AutoArrayHashMapUnmanaged(u64, u64) = .empty;
        defer states.deinit(allocator);
        for (saved.entries) |*entry| {
            const slot = try states.getOrPut(allocator, entry.document_state);
            if (!slot.found_existing) slot.value_ptr.* = self.next_document_state + slot.index;
        }
        var next_state = self.next_document_state + states.count();
        var next_id = @max(self.next_id, saved.next_id);
        const current_index = saved.currentIndex();
        for (saved.entries, 0..) |*from, i| {
            var entry = try from.cloneSaved(allocator);
            errdefer entry.deinit(allocator);
            entry.navigable = if (from.navigable == saved.top) navigable else tags.get(from.navigable) orelse from.navigable;
            entry.document_state = states.get(from.document_state).?;
            next_id = @max(next_id, entry.id + 1);
            if (current == .afresh and current_index != null and i == current_index.?) {
                entry.state.deinit(allocator);
                entry.api_state.deinit(allocator);
                entry.api_state = .undefined;
                entry.api_key = self.randomUuid();
                entry.api_id = self.randomUuid();
                entry.scroll_position = null;
                if (entry.persisted_user_state) |bytes| allocator.free(bytes);
                entry.persisted_user_state = null;
                // A document state of its own: the reload makes a new one -
                // whose frames are the old one's again, as a reload's are,
                // unless another entry has the old state still.
                const shared = for (saved.entries, 0..) |*other, j| {
                    if (j != i and other.document_state == from.document_state) break true;
                } else false;
                if (shared) {
                    entry.document_state = next_state;
                    next_state += 1;
                }
            }
            _ = try restored.add(entry);
        }
        for (saved.nested) |*record| {
            var copy = try record.clone(allocator);
            errdefer copy.deinit(allocator);
            copy.navigable = tags.get(record.navigable).?;
            // A document state every entry of which has gone: its frames' are
            // no history's (`pruneNested` has none of them).
            copy.document_state = states.get(record.document_state) orelse 0;
            try restored.nest(copy);
        }

        // Nothing fails from here: the initial entry goes, the copies come.
        self.entries.deinit();
        self.entries = restored;
        for (tags.values()) |tag| self.left.putAssumeCapacity(tag, {});
        _ = self.update_only.remove(navigable);
        self.next_document_state = next_state;
        self.current_step = saved.current_step;
        self.next_id = next_id;
        self.top_navigable = navigable;
    }

    /// The browser prunes the history to its current step - Chrome's
    /// NavigationController::PruneAllButLastCommitted, which CDP's
    /// Page.resetNavigationHistory runs (page_handler.cc
    /// ResetNavigationHistory), a browser operation as back and forward are.
    /// Entries are removed as "clear the forward session history" removes
    /// them - by step, in one pass (`removeWhere`) - here every step but the
    /// current: each navigable keeps the entry current at that step, which
    /// now sits at it (so it is the one used step left: history.length 1),
    /// and only the current step's record stays, with its introducing entry
    /// and id. False, with nothing changed, when an apply is running or a
    /// synchronous navigation's entry is still pending (Chrome:
    /// CanPruneAllButLastCommitted is false while a navigation is pending).
    pub fn pruneAllButCurrent(self: *JointHistory) bool {
        self.entries.version += 1;
        if (self.apply != null or self.entries.pending.items.len != 0) return false;
        for (self.held.keys()) |navigable| if (self.lateEntry(navigable) != null) return false;
        const step = self.current_step;
        const record_holder: ?*Entry = holder: {
            var entries = self.entries.ofStep(step);
            while (entries.next()) |entry| if (entry.navigation_entry != null) break :holder entry;
            break :holder null;
        };
        var entries = self.entries.all();
        while (entries.next()) |entry| {
            if (self.entryAt(entry.navigable, step) != entry) {
                self.entries.remove(entry);
                continue;
            }
            self.entries.bound(entry, null);
            self.entries.setStep(entry, step);
            if (entry == record_holder) continue;
            if (entry.navigation_entry) |*record| record.deinit(self.allocator);
            entry.navigation_entry = null;
        }
        // A navigable's kept active entry: gone with its step.
        var gone: std.ArrayListUnmanaged(u64) = .empty;
        defer gone.deinit(self.allocator);
        var it = self.update_only.iterator();
        while (it.next()) |e| {
            if (self.entryById(e.value_ptr.entry) == null) gone.append(self.allocator, e.key_ptr.*) catch {};
        }
        for (gone.items) |navigable| _ = self.update_only.remove(navigable);
        self.pruneNested();
        return true;
    }

    /// Each step of the history, in order, as the browser lists it - Chrome's
    /// NavigationController entries: the step's record's id (Chrome's
    /// NavigationEntry unique id), the traversable's URL at the step, the
    /// step's record - into
    /// `out` (cleared first; strings borrowed until the history changes).
    /// Returns the current step's index.
    pub fn navigationEntries(self: *JointHistory, allocator: Allocator, out: *std.ArrayList(NavigationEntry)) !usize {
        out.clearRetainingCapacity();
        const top = self.top_navigable orelse return 0;
        const view_step = self.viewStep();
        var current: usize = 0;
        for (self.entries.steps.items) |of| {
            const step = of.step;
            const at_step = self.entryAt(top, step) orelse continue;
            // The current index is the greatest used step at or before the
            // view step (HTML "getting the used step", `usedStepAtOrBefore`):
            // right after `removeNavigable` dropped the step the history was
            // at, before the queued "update for navigable
            // creation/destruction" moves `current_step` to that used step;
            // and while a traversal applies, its target - Chrome's
            // GetCurrentEntryIndex, which CDP's Page.getNavigationHistory
            // reports, is the pending entry's index during a history
            // navigation, else the last committed one
            // (content/browser/renderer_host/navigation_controller_impl.cc,
            // at cba22be200dd).
            if (step <= view_step) current = out.items.len;
            const record: NavigationEntryRecord = if (self.stepRecord(step)) |r| r.* else .{ .id = at_step.id };
            try out.append(allocator, .{
                .id = record.id,
                .url = at_step.url,
                .title = record.title,
                .transition = record.transition,
                .user_typed_url = record.user_typed_url,
            });
        }
        return current;
    }

    /// The step that `navigationEntries` lists with the id `id`, or null when it
    /// lists none.
    pub fn stepOfRecord(self: *JointHistory, id: u64) ?u32 {
        const top = self.top_navigable orelse return null;
        for (self.entries.steps.items) |of| {
            const at_step = self.entryAt(top, of.step) orelse continue;
            if (id == if (self.stepRecord(of.step)) |record| record.id else at_step.id) return of.step;
        }
        return null;
    }

    /// "Get all used history steps", sorted and unique, into `out`.
    pub fn usedSteps(self: *const JointHistory, allocator: Allocator, out: *std.ArrayListUnmanaged(u32)) !void {
        out.clearRetainingCapacity();
        try out.ensureTotalCapacity(allocator, self.entries.steps.items.len);
        for (self.entries.steps.items) |of| out.appendAssumeCapacity(of.step);
    }

    /// The used step nearest the current one at which `entry` is its
    /// navigable's entry - the step a navigation API traversal to it applies.
    /// HTML's "perform a navigation API traversal" applies the entry's own
    /// step (the first at which it was current); Blink and Gecko go to the
    /// nearest joint entry that shows it, so a frame's back() after its
    /// parent pushed leaves the parent where it is (WPT
    /// navigation-api/navigation-methods/disambigaute-*.html). Ties go back.
    pub fn nearestStepOf(self: *JointHistory, entry: *const Entry) u32 {
        var best: ?u32 = null;
        var best_distance: u32 = std.math.maxInt(u32);
        for (self.entries.steps.items) |of| {
            const step = of.step;
            const at = self.entryAt(entry.navigable, step) orelse continue;
            if (at != entry) continue;
            const from = self.viewStep();
            const distance = if (step > from) step - from else from - step;
            if (distance < best_distance) {
                best = step;
                best_distance = distance;
            }
        }
        return best orelse entry.step;
    }

    /// "Get the history object length and index" for the step the
    /// documents read (`viewStep`): (the number of used steps, that step's
    /// index among them) - the step taken as its used step ("getting the used
    /// step"): a destroyed navigable can leave the current step unused until
    /// the queued update for its destruction runs.
    pub fn lengthAndIndex(self: *const JointHistory) LengthAndIndex {
        const steps = self.entries.steps.items.len;
        if (steps == 0) return .{ .length = 1, .index = 0 };
        return .{ .length = @intCast(steps), .index = @intCast(self.usedIndex(self.viewStep())) };
    }

    /// The index among the used steps, of which there is one at least, of the
    /// used step for `step`: the greatest at or before it, else the first.
    fn usedIndex(self: *const JointHistory, step: u32) usize {
        const upto = self.entries.stepsUpTo(step);
        return if (upto == 0) 0 else upto - 1;
    }

    // =========================================================================
    // The views (see the file comment)
    // =========================================================================

    /// The History length `navigable`'s active document reads, where its view of the session history is kept.
    pub fn viewLength(self: *const JointHistory, navigable: u64) ?u32 {
        const view = self.views.getPtr(navigable) orelse return null;
        if (self.held.contains(navigable)) return view.shown.length;
        return self.shownLengthAndIndex().length;
    }

    /// The History length and index `navigable`'s active document reads.
    pub fn historyView(self: *const JointHistory, navigable: u64) LengthAndIndex {
        if (self.views.getPtr(navigable)) |view| if (self.held.contains(navigable)) return view.shown;
        return self.shownLengthAndIndex();
    }

    /// The History length and index of the history that the documents read:
    /// the one that the synchronous navigations which are pending now will
    /// make of it once they are listed (lane nav2 E). Their finalize steps run
    /// in order on the traversal queue, each push one step on with the forward
    /// history cleared, each replace in place of the entry it replaces. So a
    /// document reads its own and the other navigables' synchronous
    /// navigations at once, as every browser shows them (html/browsers/history/
    /// the-history-interface/001.html: a frame's location.hash and pushState()
    /// change its parent's history.length synchronously, Chrome/Firefox/
    /// Safari), while the traversal endpoints read the listed history
    /// ("same-document traversals ... calculate their endpoint based on the
    /// original placement").
    fn shownLengthAndIndex(self: *const JointHistory) LengthAndIndex {
        const pushes = self.entries.pending_pushes;
        if (pushes == 0) return self.lengthAndIndex();
        // (With one more than it keeps, one goes: `forgetSteps`.)
        const length: u32 = @min(self.entries.stepsUpTo(self.viewStep()) + pushes, self.most_steps);
        return .{ .length = length, .index = length - 1 };
    }

    /// The entry that `navigable`'s document shows in the history that the
    /// documents read (`shownLengthAndIndex`): its latest pending entry - a
    /// synchronous navigation made it active, even while a traversal that
    /// changes the navigable holds its target as the current entry (step 8.2);
    /// else the target of the apply that runs, or its entry at the step, or what
    /// was kept in the place of that one.
    fn shownEntry(self: *const JointHistory, navigable: u64) ?*Entry {
        if (self.lastPending(navigable)) |entry| return entry;
        const target = if (self.apply) |apply| if (apply.current.get(navigable)) |id| self.entries.byId(id) else null else null;
        const current = target orelse self.entries.entryAt(navigable, self.viewStep());
        return self.keptFor(navigable, current) orelse current;
    }

    /// `navigable`'s view, if a traversal holds it.
    fn heldView(self: *const JointHistory, navigable: u64) ?*View {
        if (!self.held.contains(navigable)) return null;
        return self.views.getPtr(navigable);
    }

    /// `navigable`'s view with the navigation API entry list that its document
    /// reads: what it was as it was held, or what it is now. Null when it has
    /// none - it went with its document - or out of memory: its readers go to
    /// the entries.
    fn viewOf(self: *JointHistory, navigable: u64) ?*View {
        const view = self.views.getPtr(navigable) orelse return null;
        if (!self.held.contains(navigable)) self.writeApiView(navigable, view) catch return null;
        return view;
    }

    /// Write the navigation API entry list of `navigable`'s `view`, if it is
    /// not what it was written from last.
    fn writeApiView(self: *JointHistory, navigable: u64, view: *View) !void {
        const current = self.shownEntry(navigable);
        const cut = self.entries.pending_pushes > 0;
        const from: View.Source = .{
            .changes = self.entries.changesOf(navigable),
            .current = if (current) |entry| entry.id else null,
            .listed = if (cut) self.entries.listedUpTo(navigable, self.viewStep()) else std.math.maxInt(usize),
        };
        if (view.written) |written| if (std.meta.eql(written, from)) return;
        view.written = null;
        view.api_ids.clearRetainingCapacity();
        view.api_index = 0;
        view.api_current = from.current;
        const entry = current orelse {
            view.written = from;
            return;
        };

        // Its entries as they will be: a pending push clears the listed ones
        // past the step, and comes after them; a pending replace has its
        // replaced one's place - a listed one's, or an earlier pending one's.
        const all = self.entries.listedOf(navigable);
        const listed = all[0..@min(all.len, from.listed)];
        const pending = self.entries.pendingOf(navigable);
        var made: std.ArrayListUnmanaged(*Entry) = .empty;
        defer made.deinit(self.allocator);
        if (pending.len > 0) {
            try made.ensureTotalCapacity(self.allocator, listed.len + pending.len);
            made.appendSliceAssumeCapacity(listed);
            for (pending) |next| {
                if (next.pending_push) {
                    made.appendAssumeCapacity(next);
                } else for (made.items) |*place| if (place.*.id == next.pending_replaces) {
                    place.* = next;
                    break;
                };
            }
        }
        const run = sameOriginRun(if (pending.len > 0) made.items else listed, entry) orelse {
            view.written = from;
            return;
        };
        try view.api_ids.ensureTotalCapacity(self.allocator, run.entries.len);
        for (run.entries) |one| view.api_ids.appendAssumeCapacity(one.id);
        view.api_index = run.index;
        view.written = from;
    }

    /// The navigation API entry list `navigable`'s active document reads,
    /// into `out`, and its current entry index there: the session history
    /// entries of the view, in order.
    pub fn apiView(self: *JointHistory, navigable: u64, allocator: Allocator, out: *std.ArrayListUnmanaged(*Entry)) !usize {
        if (self.viewOf(navigable)) |view| resolved: {
            out.clearRetainingCapacity();
            try out.ensureTotalCapacity(allocator, view.api_ids.items.len);
            for (view.api_ids.items) |id| out.appendAssumeCapacity(self.entryById(id) orelse break :resolved);
            return view.api_index;
        }
        // No view, or a held one that names an entry the history no longer
        // has: read the entries.
        return self.apiEntries(navigable, allocator, out);
    }

    /// The navigation API's current entry for `navigable`'s active document.
    pub fn apiCurrentView(self: *JointHistory, navigable: u64) ?*Entry {
        if (self.heldView(navigable)) |view| {
            const id = view.api_current orelse return null;
            return self.entryById(id) orelse self.activeEntry(navigable);
        }
        return if (self.views.contains(navigable)) self.shownEntry(navigable) else self.activeEntry(navigable);
    }

    /// The index of the entry `entry_id` in the navigation API entry list
    /// `navigable`'s active document reads, or null when it is not there.
    /// `allocator` is for a read of the entries, when there is no view.
    pub fn apiIndexOf(self: *JointHistory, navigable: u64, entry_id: u64, allocator: Allocator) ?usize {
        if (self.viewOf(navigable)) |view| return std.mem.indexOfScalar(u64, view.api_ids.items, entry_id);
        var entries: std.ArrayListUnmanaged(*Entry) = .empty;
        defer entries.deinit(allocator);
        _ = self.apiEntries(navigable, allocator, &entries) catch return null;
        for (entries.items, 0..) |entry, i| {
            if (entry.id == entry_id) return i;
        }
        return null;
    }

    /// "Apply the history step" changes `navigable`'s current entry: its
    /// view stays what it is now until `releaseView` - HTML updates a document's
    /// History and navigation API when the target entry's document becomes
    /// active ("update document for history step application", after
    /// "unload a document and its descendants" for another document), so
    /// the document it leaves keeps reading the history it last saw in its
    /// navigate, pageswap, pagehide and unload handlers. Out of memory, it is
    /// not held.
    pub fn holdView(self: *JointHistory, navigable: u64) void {
        const view = self.views.getPtr(navigable) orelse return;
        const slot = self.held.getOrPut(self.allocator, navigable) catch return;
        // Held already: it keeps what it has.
        if (slot.found_existing) return;
        slot.value_ptr.* = null;
        self.writeApiView(navigable, view) catch {
            self.held.swapRemoveAt(slot.index);
            return;
        };
        view.shown = self.shownLengthAndIndex();
    }

    /// "Apply the history step" is about to begin: every navigable's view
    /// stays what it is before it (`beginApply` comes after), and
    /// is given back only where the spec writes it - a changing navigable's
    /// at its "update document for history step application", the others'
    /// at step 18 - or when the apply ends. Out of memory, a view is not
    /// held.
    pub fn holdAllViews(self: *JointHistory) void {
        for (self.views.keys()) |navigable| self.holdView(navigable);
    }

    /// `navigable`'s target entry's document is active: its view is the
    /// history as it is now again. It is late no more, nor is what its page had in
    /// it.
    pub fn releaseView(self: *JointHistory, navigable: u64) void {
        const held = self.held.fetchSwapRemove(navigable) orelse return;
        self.entries.version += 1;
        if (held.value == null) return;
        var i = self.held.count();
        while (i > 0) {
            i -= 1;
            if (self.isUnder(self.held.keys()[i], navigable)) self.held.swapRemoveAt(i);
        }
    }

    /// The queue item `token` does not wait for `navigable`'s page any more: its
    /// view is not held, unless another apply changes the navigable by now.
    pub fn waitOver(self: *JointHistory, token: u64, navigable: u64) void {
        if (self.apply) |apply| if (apply.token != token and apply.current.contains(navigable)) return;
        self.releaseView(navigable);
    }

    /// No view is held any more, but those of the late navigables: the apply that
    /// held them ended.
    pub fn releaseAllViews(self: *JointHistory) void {
        var i = self.held.count();
        while (i > 0) {
            i -= 1;
            if (self.lateEntry(self.held.keys()[i]) == null) self.held.swapRemoveAt(i);
        }
    }

    /// Whether `navigable`'s view is held.
    pub fn isViewHeld(self: *const JointHistory, navigable: u64) bool {
        return self.held.contains(navigable);
    }

    /// "Traverse the history by a delta" step 4.1-4.4: the used step `delta`
    /// away from the current one, or null when there is none.
    /// Counted from the step the documents read (`viewStep`), taken as its
    /// used step.
    pub fn stepByDelta(self: *const JointHistory, delta: i64) ?u32 {
        return self.stepFrom(self.viewStep(), delta);
    }

    /// The used step `delta` away from the one for `step`, or null when there is
    /// none.
    pub fn stepFrom(self: *const JointHistory, step: u32, delta: i64) ?u32 {
        const steps = self.entries.steps.items;
        if (steps.len == 0) return null;
        const target = @as(i64, @intCast(self.usedIndex(step))) + delta;
        if (target < 0 or target >= @as(i64, @intCast(steps.len))) return null;
        return steps[@intCast(target)].step;
    }

    /// Where `stepByDelta`'s traversal goes once the synchronous navigations
    /// pending now are listed (`PredictedStep`).
    pub const PredictedStep = union(enum) {
        /// A listed step.
        listed: u32,
        /// The step of one of the pending pushes: on its navigable's
        /// document.
        pushed,
    };

    /// "Traverse the history by a delta" step 4's target for `delta` as its
    /// queued steps will compute it, asked when they are appended: after the
    /// finalize steps of the synchronous navigations pending now - queued
    /// ahead of them - have listed their entries, each push one step on with
    /// the forward history cleared. Null when out of range.
    pub fn predictedStepByDelta(self: *const JointHistory, delta: i64) ?PredictedStep {
        const pushes: usize = self.entries.pending_pushes;
        if (pushes == 0) return .{ .listed = self.stepByDelta(delta) orelse return null };
        const kept = self.entries.stepsUpTo(self.viewStep());
        const length: i64 = @intCast(kept + pushes);
        const target = length - 1 + delta;
        if (target < 0 or target >= length) return null;
        if (target >= kept) return .pushed;
        return .{ .listed = self.entries.steps.items[@intCast(target)].step };
    }

    /// The history as it is once the queue has come to all that scripts have added to it (`pending`): one of its own, which the caller ends, or null where
    /// nothing of theirs waits, and this one is it. For whoever asks from outside the page and goes by the answer: the list that a client has
    /// (`navigationEntries`), the step of an entry of it (`stepOfRecord`), and one from there (`stepFrom`).
    ///
    /// HTML lists such an entry in parallel (7.4.2.3.3, "finalize a same-document navigation"), behind nothing of the page's. Here a task of the queue does
    /// (TraversalQueue), and a client's command may come before it, even between two steps of the script that added the entry. So nothing is listed for the
    /// question: the page has its steps when it has them without it. (GitHub #2449)
    pub fn ahead(self: *const JointHistory, allocator: Allocator) !?JointHistory {
        const waits = for (self.entries.pending.items) |entry| {
            // Made by no script (`takeUp`).
            if (!entry.stands_in) break true;
        } else false;
        if (!waits) return null;
        var its: JointHistory = .init(allocator);
        errdefer its.deinit();
        its.most_steps = self.most_steps;
        its.top_navigable = self.top_navigable;
        its.next_id = self.next_id;
        var all = self.entries.all();
        while (all.next()) |entry| {
            var copy = try entry.cloneSaved(allocator);
            errdefer copy.deinit(allocator);
            // Whose it is, to be told from others: nothing here ends one.
            copy.document = entry.document;
            copy.pending = entry.pending;
            copy.pending_push = entry.pending_push;
            copy.pending_replaces = entry.pending_replaces;
            copy.pending_transition = entry.pending_transition;
            copy.stands_in = entry.stands_in;
            _ = try its.add(copy);
        }
        for (self.entries.nested.values()) |record| {
            var copy = try record.clone(allocator);
            errdefer copy.deinit(allocator);
            try its.entries.nest(copy);
        }
        its.held = try self.held.clone(allocator);
        // An apply that runs has come to its step for a push where a page of that step is shown.
        its.current_step = if (self.hasPendingPush()) self.committedStep() else self.viewStep();
        its.flushPending();
        return its;
    }

    /// Whether `step` is that of an entry which a script has added and which is not listed yet (`ahead`).
    pub fn isAdded(self: *const JointHistory, step: u32) bool {
        return self.hasPendingPush() and step > self.committedStep();
    }

    /// A navigable was destroyed: its entries go - "destroy a child
    /// navigable" step 7 removes its nested history - and so does its view.
    /// The current step is left to the "update for navigable
    /// creation/destruction" its destruction queues (step 9), which takes the
    /// used step at or before it (`usedStepAtOrBefore`, "getting the used
    /// step"); until then the step may be unused, and its readers take its
    /// used step.
    ///
    /// User ruling 2026-11-28, two parts, both asked of the user directly
    /// (relayed by main):
    ///
    /// (1) The removed navigable's entries leave the joint session history:
    /// history.length drops, and history.back() skips their steps. This is
    /// the spec ("destroy a child navigable" step 7 removes the nested
    /// history; HTML5 already made the joint session history "the union of
    /// all the session histories of ... the fully active Document objects",
    /// W3C REC 2014-10-28) and Firefox. It is NOT a "newer spec + one
    /// shipper" case: the text is old. It is a reading of golden rule 2 for
    /// long-standing spec text whose non-shipping engines carry open bugs
    /// calling it their defect: Chromium https://issues.chromium.org/issues/
    /// 575945210 and WebKit https://bugs.webkit.org/show_bug.cgi?id=328256
    /// (both filed 2026-10-20, open) and 289295 (2025-03-06, open); no
    /// WontFix, no standards position against it. WPT has asserted it since
    /// 2013 (wpt dfe897f0ba: discard_iframe_history_3/4). Probe, lane
    /// netnav2 2026-11-28 (tmp/netnav2/probe/probe4a.html and 4b: an iframe
    /// navigated, or pushState()d, then removed): history.length 3 -> 2 and
    /// the first back() reaches the top's previous entry in Firefox 161.0;
    /// 3 stays 3 and the first back() does nothing in Chrome 157.0.8103.51
    /// and Safari 27.0; navigation.entries() unchanged in all three. wpt.fyi
    /// 67903cd58b (2026-11-28): discard_iframe_history_3 and _4 Chrome 0/1,
    /// Firefox 1/1, Safari 0/1.
    ///
    /// (2) The other documents' views - their History length - are written
    /// NOW, as Firefox does (it read 2 synchronously after removeChild in the
    /// probe) and as discard_iframe_history_3/4 assert. Deviation, stated:
    /// the spec writes them at the queued "update for navigable
    /// creation/destruction" (its step 18); wpt PR 63955 (open) tests the
    /// queued timing - revisit if it merges. A held view (an apply running)
    /// stays held.
    pub fn removeNavigable(self: *JointHistory, navigable: u64) void {
        self.forgetNavigable(navigable);
        self.entries.unnest(navigable);
        // What its earlier documents' frames had left went with their states.
        if (self.removeEntriesOf(navigable)) self.pruneNested();
    }

    /// What the history keeps of `navigable` beside its entries goes: it is
    /// gone, or its document's.
    fn forgetNavigable(self: *JointHistory, navigable: u64) void {
        _ = self.update_only.remove(navigable);
        _ = self.held.swapRemove(navigable);
        if (self.apply) |*apply| _ = apply.current.swapRemove(navigable);
        if (self.views.fetchSwapRemove(navigable)) |kv| {
            var view = kv.value;
            view.deinit(self.allocator);
        }
    }

    /// A document was destroyed: entries that held it keep their URL, to be
    /// repopulated by a traversal. `document` is still alive here (the
    /// callers forget it once it has unloaded, before it is destroyed), so
    /// its referrer policy is recorded on those entries as it is now.
    pub fn forgetDocument(self: *JointHistory, document: *anyopaque) void {
        const container = @import("dom").policy_containers.of(@ptrCast(@alignCast(document)));
        self.forgetDocumentWithPolicy(document, if (container) |c| c.referrer_policy else null);
    }

    /// `forgetDocument`, given the leaving document's referrer policy (null
    /// when it has no policy container).
    ///
    /// HTML's NavigationHistoryEntry url getter step 4 censors an entry of
    /// another document whose document state's REQUEST referrer policy is
    /// "no-referrer" or "origin". The browsers key it on the document's own
    /// referrer policy instead, as it stands when the document leaves - the
    /// one its response's Referrer-Policy header or a meta referrer element
    /// gave it, changed after load or not (golden rule 2). Chromium keeps
    /// protect_url_in_navigation_api per FrameNavigationEntry, set from the
    /// document's policy container at commit and updated by
    /// NavigationControllerImpl::DidChangeReferrerPolicy until the document
    /// leaves (content/browser/renderer_host/navigation_controller_impl.cc,
    /// ShouldProtectUrlInNavigationApi: kNever or kOrigin); WebKit records
    /// the leaving document's referrerPolicy when the next document clones
    /// its entries (NavigationHistoryEntry::DocumentState::fromContext). So
    /// recording the policy at leave time gives Chromium's flag. wpt.fyi
    /// (cc74d2669f): navigation-history-entry/no-referrer-url-censored and
    /// no-referrer-from-meta-url-censored pass in Chrome 154, Firefox 157
    /// and Safari 27; no-referrer-dynamic-url-censored, the meta added after
    /// load that separates the two readings, passes in Chrome and Safari
    /// only (a 2-of-3 majority).
    pub fn forgetDocumentWithPolicy(self: *JointHistory, document: *anyopaque, referrer_policy: ?ReferrerPolicy) void {
        const state = self.entries.stateOf(document) orelse return;
        const protect = if (referrer_policy) |policy| protectsUrl(policy) else false;
        var entries = self.entries.ofState(state);
        while (entries.next()) |entry| {
            self.entries.changed(entry);
            entry.protect_url = protect;
        }
        self.entries.setDocument(state, null);
    }

    /// The entry whose id is `id`, if it is still in the history.
    pub fn entryById(self: *const JointHistory, id: u64) ?*Entry {
        return self.entries.byId(id);
    }

    /// An entry of `navigable` whose navigation API key is `key`, if the
    /// history still has one.
    pub fn entryByKey(self: *const JointHistory, navigable: u64, key: *const [36]u8) ?*Entry {
        for ([_][]const *Entry{ self.entries.listedOf(navigable), self.entries.pendingOf(navigable) }) |entries| {
            for (entries) |entry| if (std.mem.eql(u8, &entry.api_key, key)) return entry;
        }
        return null;
    }
};
