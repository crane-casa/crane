//! adoptedStyleSheets (CSSOM 6.2.3): a Document's or ShadowRoot's
//! ObservableArray<CSSStyleSheet>, whose backing list - in array order -
//! ends the "final CSS style sheets". The array is the engine's; its owner
//! (Document, ShadowRoot) keeps a view of its backing list as the style
//! sheets' records (`AdoptedSheets`), which the array's `changed` hook keeps
//! current and the style engine reads with no engine call at style time.
//!
//! Spec: https://drafts.csswg.org/cssom-1/#dom-documentorshadowroot-adoptedstylesheets

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const sheet_mod = @import("sheet.zig");
const hooks = @import("hooks.zig");
const NodeBase = @import("../node_base.zig").NodeBase;
const instance_bridge = @import("../instance_bridge.zig");
const inspector_probes = @import("../inspector_probes.zig");

const SheetRecord = sheet_mod.SheetRecord;

/// The records of a DocumentOrShadowRoot's adoptedStyleSheets, in order,
/// each held, and the array's name. Its owner's state embeds it.
pub const AdoptedSheets = struct {
    allocator: std.mem.Allocator,
    records: std.ArrayList(*SheetRecord) = .empty,
    /// The array, once its getter or setter ran. BORROWED: the owner's wrapper
    /// has the edge that keeps it alive (`slot`), and this is forgotten with the
    /// array (`collected`). It was looked up by that edge at each read and each
    /// set, 1,300 instructions (GitHub #678). A TreeScope of Blink's and of
    /// WebKit's has its array in a member (adopted_style_sheets_,
    /// m_adoptedStyleSheets), whose list both of them keep natively.
    array: ?*engine.ObservableArray = null,

    pub fn init(allocator: std.mem.Allocator) AdoptedSheets {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *AdoptedSheets) void {
        for (self.records.items) |r| r.unref();
        self.records.deinit(self.allocator);
        self.records = .empty;
    }

    /// The backing list's sheets are those of `values` (CSSStyleSheet objects)
    /// from here on, of which it had the first `first` there. False when it had
    /// all of them, in order: nothing a style reads changed. `left` is told of the
    /// sheets that were in the other places, and of all that there are, while both
    /// are held. The list's buffer is kept (GitHub #659: a set allocated a new one
    /// every time): the new records are held first, after the old ones, so a sheet
    /// in both never drops to no reference; then the old ones are let go and the
    /// new moved down. With no memory for them it has none, so that the next change
    /// finds each of the list's again.
    fn replace(self: *AdoptedSheets, owner: *runtime.Instance, values: []const *runtime.Instance, first: usize, left: *const fn (owner: *runtime.Instance, old: []const *SheetRecord, now: [2][]const *SheetRecord) void) bool {
        const old_len = self.records.items.len;
        const stay = @min(first, old_len, values.len);
        self.records.ensureUnusedCapacity(self.allocator, values.len - stay) catch return self.replace(owner, &.{}, 0, left);
        // Each sheet's record is found once (GitHub #678).
        for (values[stay..]) |value| if (hooks.sheetRecordOf(value)) |record| self.records.appendAssumeCapacity(record);
        const old = self.records.items[stay..old_len];
        const new = self.records.items[old_len..];
        if (std.mem.eql(*SheetRecord, old, new)) {
            self.records.items.len = old_len;
            return false;
        }
        for (new) |record| record.ref();
        left(owner, old, .{ self.records.items[0..stay], new });
        for (old) |record| record.unref();
        std.mem.copyForwards(*SheetRecord, self.records.items[stay..][0..new.len], new);
        self.records.items.len = stay + new.len;
        return true;
    }
};

/// `owner`'s adopted sheets - the CSSStyleSheet objects of its
/// adoptedStyleSheets array, in order - appended to `out` (nothing when the
/// array was never made). Read from the array itself, so a document's state
/// keeps no second list for CDP's DOM agents. BORROWED until script next
/// runs (engine.observableArrayItems).
pub fn sheetsOf(owner: *runtime.Instance, allocator: std.mem.Allocator, out: *std.ArrayList(*runtime.Instance)) !void {
    try engine.observableArrayItems(existing(owner) orelse return, allocator, out);
}

/// Whether `owner`'s adoptedStyleSheets array was made (its getter or
/// setter ran): Blink's TreeScope::AdoptedStyleSheets() is non-null, and
/// CDP's DOM.Node lists the sheets, none included.
pub fn arrayExists(owner: *runtime.Instance) bool {
    return existing(owner) != null;
}

fn existing(owner: *runtime.Instance) ?*engine.ObservableArray {
    return (hooks.adoptedSheetsOf(owner) orelse return null).array;
}

/// The array's element type: a CSSStyleSheet, which every StyleSheet object is.
pub fn isStyleSheet(instance: *runtime.Instance) bool {
    return instance.vtable == &interfaces.CSSStyleSheet.vtable;
}

/// The node document of `owner`, a Document or a ShadowRoot.
fn nodeDocumentOf(owner: *runtime.Instance) ?*runtime.Instance {
    const node = instance_bridge.getNodeBase(owner) orelse return null;
    if (node.node_type == NodeBase.DOCUMENT_NODE) return owner;
    return interfaces.Node.get_ownerDocument(owner) catch null;
}

/// CSSOM 6.2.3, "the set an indexed value algorithm for adoptedStyleSheets,
/// given value and index": "If value's constructed flag is not set, or its
/// constructor document is not equal to this DocumentOrShadowRoot's node
/// document, throw a "NotAllowedError" DOMException."
fn setIndexedValue(owner: *runtime.Instance, index: usize, value: *runtime.Instance) anyerror!void {
    _ = index;
    const record = hooks.sheetRecordOf(value) orelse return error.TypeError;
    if (!record.constructed) return error.NotAllowedError;
    const document = record.constructorDocument() orelse return error.NotAllowedError;
    // A Document is its own node document.
    if (document != owner and document != nodeDocumentOf(owner)) return error.NotAllowedError;
}

/// The backing list changed, from the value at `first` on: the owner's view
/// follows, and its document's sheets change.
fn changed(owner: *runtime.Instance, values: []const *runtime.Instance, first: usize) void {
    const adopted = hooks.adoptedSheetsOf(owner) orelse return;
    // GitHub #659: the list it held, set again (the delete and set steps
    // ran, and their checks): no sheet was removed, none added, none moved -
    // the document's sheets are the ones they were, and no face of a sheet
    // is disconnected (adoptedSheetsChanged disconnects only a sheet that
    // left). Blink's CompareActiveStyleSheets answers kNoActiveSheetsChanged
    // for it at the next update; this skips the update's rebuild as well.
    const others = adopted.replace(owner, values, first, &@import("font_loading.zig").adoptedSheetsChanged);
    // CDP's DOM agents (dom.inspector_probes; one load while none is
    // enabled): Blink's TreeScope::StyleSheetWasAdded / Removed ->
    // probe::DidModifyAdoptedStyleSheets - which fire for a set of the list
    // it held as well.
    if (inspector_probes.active()) inspector_probes.didModifyAdoptedStyleSheets(owner);
    if (!others) return;
    const root = instance_bridge.getNodeBase(owner) orelse return;
    if (root.node_type == NodeBase.DOCUMENT_NODE) {
        const styles = hooks.engineOf(owner) orelse return;
        styles.sheetsAdopted(owner, adopted.records.items);
        return styles.sheetsChangedIn(owner, root);
    }
    const document = nodeDocumentOf(owner) orelse return;
    const some = adopted.records.items.len != 0;
    if (some) if (instance_bridge.getNodeBase(document)) |base| base.noteInDocument("adopting_roots_seen");
    const styles = hooks.engineOf(document) orelse return;
    if (root.is_connected) styles.sheetsAdopted(document, adopted.records.items);
    styles.adoptedSheetsChanged(document, root, some);
}

/// DOM insertion steps for a shadow root, in a document where one adopted a
/// sheet (NodeBase.DocumentBits.adopting_roots_seen): one that has some brings
/// them. Blink's ShadowRoot::InsertedInto tells its StyleEngine the same
/// (core/dom/shadow_root.cc).
pub fn insertionSteps(node: *NodeBase) bool {
    return node.is_connected and rootCameOrWent(node);
}

/// The removing steps: it takes them with it.
pub fn removingSteps(node: *NodeBase, old_parent: ?*NodeBase) bool {
    const parent = old_parent orelse return false;
    return (parent.is_connected or parent.node_type == NodeBase.DOCUMENT_NODE) and rootCameOrWent(node);
}

fn rootCameOrWent(node: *NodeBase) bool {
    if (node.node_type != NodeBase.DOCUMENT_FRAGMENT_NODE) return false;
    const root = node.registeredInstance() orelse return false;
    const adopted = hooks.adoptedSheetsOf(root) orelse return false;
    if (adopted.records.items.len == 0) return false;
    const document = nodeDocumentOf(root) orelse return false;
    const e = hooks.engineOf(document) orelse return false;
    if (node.is_connected) e.sheetsAdopted(document, adopted.records.items);
    e.adoptedSheetsChanged(document, node, true);
    return true;
}

/// The array is gone, and its name with it. Inside a collection: `owner` alone
/// is read.
fn collected(owner: *runtime.Instance) void {
    if (hooks.adoptedSheetsOf(owner)) |adopted| adopted.array = null;
}

pub const array_hooks: engine.ObservableArrayHooks = .{
    .set_indexed_value = &setIndexedValue,
    .changed = &changed,
    .collected = &collected,
};

/// The options a DocumentOrShadowRoot `owner` makes its adoptedStyleSheets
/// array with.
pub fn arrayOptions(owner: *runtime.Instance) engine.ObservableArrayOptions {
    return .{ .element = .{ .platform_object = &isStyleSheet }, .hooks = &array_hooks, .owner = owner };
}

/// The traced slot of the owner's wrapper that keeps its array alive
/// ([SameObject]).
pub const slot: engine.TracedSlot = .{ .name = "adoptedStyleSheets" };

/// `owner`'s array, made when it is first asked for and kept as long as the
/// owner's wrapper (engine.traceValue).
fn array(owner: *runtime.Instance) !*engine.ObservableArray {
    if (existing(owner)) |there| return there;
    const new, const value = try make(owner);
    value.release();
    return new;
}

/// The array of `owner`, which has none, and a hold of it as script has it: until
/// the owner's wrapper keeps it nothing else does.
fn make(owner: *runtime.Instance) !struct { *engine.ObservableArray, engine.Owned } {
    const adopted = hooks.adoptedSheetsOf(owner) orelse return error.InvalidStateError;
    const new = try engine.createObservableArray(owner.ctx, arrayOptions(owner));
    const value = try engine.observableArrayValue(new);
    errdefer value.release();
    try engine.traceValueChecked(owner, value.value, slot);
    adopted.array = new;
    return .{ new, value };
}

/// adoptedStyleSheets' getter for `owner`, for the binding. OWNED: a hold of
/// the caller's own.
pub fn get(owner: *runtime.Instance) !runtime.JSValue {
    const value = if (existing(owner)) |there| try engine.observableArrayValue(there) else (try make(owner))[1];
    return value.take();
}

/// The array of an owner that has one made; null for any other.
pub fn made(owner: *runtime.Instance) ?*engine.ObservableArray {
    return existing(owner);
}

/// adoptedStyleSheets' setter for `owner`: WebIDL's, for an observable array
/// attribute.
pub fn set(owner: *runtime.Instance, value: runtime.JSValue) !void {
    try engine.assignObservableArray(try array(owner), value);
}

/// Clear an already-created adoptedStyleSheets array at cross-document
/// adoption. Its identity and changed hook remain the existing ones; this
/// never runs the getter and cannot manufacture an array.
pub fn clearExisting(owner: *runtime.Instance) void {
    engine.replaceObservableArrayItems(existing(owner) orelse return, &.{}) catch {};
}
