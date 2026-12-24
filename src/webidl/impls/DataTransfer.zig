//! Implementation for DataTransfer interface
//!
//! Spec: HTML 6.11.3 The DataTransfer interface
//! https://html.spec.whatwg.org/multipage/dnd.html#the-datatransfer-interface
//!
//! ```idl
//! [Exposed=Window]
//! interface DataTransfer {
//!   constructor();
//!   attribute DOMString dropEffect;
//!   attribute DOMString effectAllowed;
//!   [SameObject] readonly attribute DataTransferItemList items;
//!   undefined setDragImage(Element image, long x, long y);
//!   /* old interface */
//!   readonly attribute FrozenArray<DOMString> types;
//!   DOMString getData(DOMString format);
//!   undefined setData(DOMString format, DOMString data);
//!   undefined clearData(optional DOMString format);
//!   [SameObject] readonly attribute FileList files;
//! };
//! ```
//!
//! What script needs to build file lists - `new DataTransfer()`,
//! `items.add(file)`, `files` - the attributes the constructor sets, and the
//! old interface's types/getData/setData/clearData. Crane has no
//! drag-and-drop operation (rendering and input are the host's); a
//! DataTransfer is made by its constructor, or by the clipboard event steps
//! (Clipboard API "fire a clipboard event", src/html/execcommand/
//! clipboard.zig), which change its store's mode through
//! dom.drag_data_store.storeOf: always associated with its drag data store.
//!
//! The drag data store (dom.drag_data_store) is this object's own, freed in
//! deinit. It, the item list and the files list are each made when something
//! first asks for them (`storeFor`, `get_items`, `get_files`), as Blink's
//! DataTransfer makes its item list and its files: an object nobody asked for
//! them is one whose store is empty and in read/write mode, which is what the
//! constructor steps say of it. The lists are kept by edges from this object
//! (slots "items" and "files"); each file item's File by an edge too (the
//! store's "item.<id>"). The generated getters cache `items` and `files` as
//! [SameObject], and the binding draws the edge back from each to this object,
//! so a list script keeps its DataTransfer - and the store - alive.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const engine = @import("engine");
const dom = @import("dom");
const drag_data_store = dom.drag_data_store;
const DataTransfer = interfaces.DataTransfer;

pub const State = DataTransfer.State;

pub const ImplError = error{
    NotImplemented,
};

/// dropEffect's values (6.11.3: "none", "copy", "link", "move").
const drop_effects = [_][]const u8{ "none", "copy", "link", "move" };
/// effectAllowed's values.
const allowed_effects = [_][]const u8{ "none", "copy", "copyLink", "copyMove", "link", "linkMove", "move", "all", "uninitialized" };

pub const InternalState = struct {
    /// Kept by value in this interface's own State (runtime.OwnState).
    pub const embedded_in_state = true;

    /// The drag data store this object is associated with. Null for an object
    /// of its own store that nothing asked for yet (`storeFor`), and for one
    /// of a drag-and-drop operation's once the association is broken (HTML
    /// 6.11.4 "fire a DND event" step 15).
    store: ?*drag_data_store.Store = null,
    /// Whether the store is this object's own (it was made by its constructor)
    /// or a drag-and-drop operation's, which made this object for one event
    /// (`makeForStore`).
    owns_store: bool = true,
    /// The DataTransferItemList and the FileList, once asked for, and of each
    /// whether this object has an edge to it (`keepList`). One with an edge
    /// has a wrapper, which ends it; one that was made where no engine was to
    /// wrap it is this object's to free. It is noted as the list is made: at
    /// this object's end its realm cannot tell - a realm that the collector
    /// took has no engine either, and has the lists' records still to end,
    /// or has ended them.
    items: ?*runtime.Instance = null,
    files: ?*runtime.Instance = null,
    traces_items: bool = false,
    traces_files: bool = false,
    /// Static strings: an entry of drop_effects / allowed_effects.
    drop_effect: []const u8 = "none",
    effect_allowed: []const u8 = "none",
    /// The types array, once script asked for it (`get_types`): a traced
    /// hold, no root - this object keeps it, and nothing else does. `undefined`
    /// before that, and once the array of an operation's store is over.
    types: engine.TracedValueHold = .undefined,
    /// What the store's `changes` were when the array was made; 0 without one.
    types_of: u64 = 0,

    /// runtime.VTable.trace_held_nodes: the collector keeps the types array
    /// while this object is reached.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        if (Own.get(instance)) |internal| internal.types.trace(tracer);
    }

    /// runtime.VTable.ends_plainly: it has made no store, and no list that is
    /// its own to free. The others were edges of its wrapper, and went with
    /// it; an operation's store is that operation's.
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{ "cached_items", "cached_items_generation", "cached_files", "cached_files_generation" });
            runtime.endKnowsFields(InternalState, &.{ "store", "owns_store", "items", "files", "traces_items", "traces_files", "drop_effect", "effect_allowed", "types", "types_of" });
        }
        const self: *const InternalState = &state._embedded;
        if (self.store != null and self.owns_store) return false;
        return (self.items == null or self.traces_items) and (self.files == null or self.traces_files);
    }

    /// The hold of its types array, a cell of its agent's that nothing else
    /// names. (Script asked for the array, so the object was wrapped, and is
    /// on no list of owners without a wrapper.)
    pub fn letGo(state: anytype) void {
        state._embedded.types.release();
        state._embedded.types = .undefined;
    }

    /// The types array when it is that of the item list as it is. BORROWED.
    fn typesNow(self: *const InternalState) ?runtime.JSValue {
        if (self.types != .traced or self.types_of != self.changes() or self.types.isEmpty()) return null;
        return self.types.value();
    }

    /// How often the item list has changed. One with no store yet has an empty list that never did.
    fn changes(self: *const InternalState) u64 {
        return if (self.store) |store| store.changes else 0;
    }
};

const Own = runtime.OwnState(State, InternalState);

fn getInternal(instance: *runtime.Instance) ?*InternalState {
    return Own.get(instance);
}

/// Construction (the generated chain made the object): "a newly created DataTransfer object initialized as follows":
/// 1. Set the drag data store's item list to be an empty list.
/// 2. Set the drag data store's mode to read/write mode.
/// 3. Set the dropEffect and effectAllowed to "none".
/// Each is what an object with no store yet reads as.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    _ = args;
    Own.createFor(StateType, instance).* = .{};
}

/// Its end: the store, and the lists that no wrapper ends. The edges to the
/// others went with this object's wrapper, or, for one freed unwrapped, are
/// let go here.
pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = getInternal(instance) orelse return;
    if (internal.owns_store) if (internal.store) |store| store.destroy();
    internal.store = null;
    if (internal.types == .traced) {
        engine.forgetUnwrappedTracedOwner(instance);
        internal.types.release();
        internal.types = .undefined;
    }
    for ([_]?*runtime.Instance{ internal.items, internal.files }, [_]bool{ internal.traces_items, internal.traces_files }, [_][]const u8{ "items", "files" }) |made, traced, name| {
        const list = made orelse continue;
        if (traced) engine.forgetTracedChild(instance, .{ .name = name }) else runtime.Instance.deinit(list);
    }
    Own.remove(instance);
}

/// The DataTransfer() constructor: `initOwn` made the object as its steps say.
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
}

/// The drag data store this object is associated with, null once that is broken. Its own is made here when it has none yet.
fn storeFor(instance: *runtime.Instance, internal: *InternalState) error{OutOfMemory}!?*drag_data_store.Store {
    if (internal.store != null or !internal.owns_store) return internal.store;
    const store = try drag_data_store.Store.create(instance.ctx.allocator, instance, .read_write);
    internal.store = store;
    if (internal.files) |files| store.setFiles(files);
    return store;
}

/// `list`, just made, is this object's from here: with an engine by an edge, whose failure frees it (lane traceerr1). Whether there is one.
fn keepList(instance: *runtime.Instance, list: *runtime.Instance, name: []const u8) engine.Error!bool {
    if (!instance.ctx.hasEngine()) return false;
    errdefer runtime.gc.releaseOwned(list);
    try engine.traceChildChecked(instance, list, .{ .name = name });
    return true;
}

/// Getter for dropEffect: "On getting, it must return its current value."
pub fn get_dropEffect(instance: *runtime.Instance) anyerror!runtime.DOMString {
    const internal = getInternal(instance) orelse return runtime.DOMString.initInterned("none");
    return runtime.DOMString.initInterned(internal.drop_effect);
}

/// Setter for dropEffect: "if the new value is one of "none", "copy",
/// "link", or "move", then the attribute's current value must be set to the
/// new value. Other values must be ignored."
pub fn set_dropEffect(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    const internal = getInternal(instance) orelse return;
    for (drop_effects) |effect| {
        if (std.mem.eql(u8, effect, value.asSlice())) internal.drop_effect = effect;
    }
}

/// Getter for effectAllowed: "On getting, it must return its current value."
pub fn get_effectAllowed(instance: *runtime.Instance) anyerror!runtime.DOMString {
    const internal = getInternal(instance) orelse return runtime.DOMString.initInterned("none");
    return runtime.DOMString.initInterned(internal.effect_allowed);
}

/// Setter for effectAllowed: "if the drag data store's mode is the
/// read/write mode and the new value is one of [...], then the attribute's
/// current value must be set to the new value. Otherwise, it must be left
/// unchanged."
pub fn set_effectAllowed(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    const internal = getInternal(instance) orelse return;
    // One of its own that nobody asked for yet is in read/write mode.
    if (internal.store) |store| {
        if (store.mode != .read_write) return;
    } else if (!internal.owns_store) return;
    for (allowed_effects) |effect| {
        if (std.mem.eql(u8, effect, value.asSlice())) internal.effect_allowed = effect;
    }
}

/// Getter for items: "must return a DataTransferItemList object associated
/// with the DataTransfer object" - one, made on the first read ([SameObject]).
/// One made after the association was broken is in the disabled mode.
pub fn get_items(instance: *runtime.Instance) anyerror!*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    if (internal.items) |items| return items;
    const items = try drag_data_store.makeItemList(instance, try storeFor(instance, internal));
    internal.traces_items = try keepList(instance, items, "items");
    internal.items = items;
    return items;
}

/// Getter for files: "a live FileList sequence consisting of File objects
/// representing the files found by the following steps" - one object, made
/// on the first read, which the store rebuilds in place on every change to
/// the item list ([SameObject]; Blink's DataTransfer::files_, WebKit's
/// m_fileList, Gecko's DataTransferItemList::mFiles: the same live object
/// in all three).
pub fn get_files(instance: *runtime.Instance) anyerror!*runtime.Instance {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    if (internal.files) |files| return files;
    const files = try interfaces.FileList.init(instance.ctx.allocator, instance.ctx);
    internal.traces_files = try keepList(instance, files, "files");
    internal.files = files;
    if (internal.store) |store| store.setFiles(files);
    return files;
}

/// The drag data store hook (dom.drag_data_store.storeOf): the clipboard
/// event steps (src/html/execcommand/clipboard.zig) set the mode of, fill
/// and read the store of a DataTransfer they made, without this impl.
pub fn installHooks() void {
    drag_data_store.installDataTransfer(.{
        .store_of = &storeOfDataTransfer,
        .make_for_store = &makeForStore,
        .disassociate = &disassociate,
        .effects_of = &effectsOf,
        .set_effects = &setEffects,
    });
}

/// Without memory for a store of its own the object reads as one associated with none.
fn storeOfDataTransfer(instance: *runtime.Instance) ?*drag_data_store.Store {
    const internal = getInternal(instance) orelse return null;
    return storeFor(instance, internal) catch null;
}

/// HTML 6.11.4 "fire a DND event" step 5: "a newly created DataTransfer
/// object associated with the given drag data store", in `realm`. The store
/// stays its drag-and-drop operation's; this object's `files` is the list
/// the store rebuilds until the association ends (`disassociate`).
fn makeForStore(realm: runtime.Context, store: *drag_data_store.Store) anyerror!*runtime.Instance {
    const instance = try DataTransfer.init(realm.allocator, realm);
    const internal = getInternal(instance).?;
    internal.store = store;
    internal.owns_store = false;
    // What the store rebuilt for the event before is that event's: this one's list is made when it is asked for.
    store.files = null;
    return instance;
}

/// Step 15: "Break the association between dataTransfer and the drag data
/// store." Its item list and items read as disabled from now on, and its
/// files list is empty (6.11.3: "If the DataTransfer object is no longer
/// associated with a drag data store, the FileList is empty").
fn disassociate(instance: *runtime.Instance) void {
    const internal = getInternal(instance) orelse return;
    if (internal.owns_store) return;
    internal.store = null;
    if (internal.files) |files| dom.file_lists.clear(files) catch {};
    // And its types array is another, an empty one.
    internal.types.release();
    internal.types = .undefined;
}

fn effectsOf(instance: *runtime.Instance) drag_data_store.Effects {
    const internal = getInternal(instance) orelse return .{};
    return .{ .effect_allowed = internal.effect_allowed, .drop_effect = internal.drop_effect };
}

/// Steps 6-7: the attributes a DND event's DataTransfer starts with (any
/// value of their own lists; anything else is ignored).
fn setEffects(instance: *runtime.Instance, effects: drag_data_store.Effects) void {
    const internal = getInternal(instance) orelse return;
    for (allowed_effects) |effect| {
        if (std.mem.eql(u8, effect, effects.effect_allowed)) internal.effect_allowed = effect;
    }
    for (drop_effects) |effect| {
        if (std.mem.eql(u8, effect, effects.drop_effect)) internal.drop_effect = effect;
    }
}

/// getData, setData and clearData steps 3-4/4-5: the format converted to
/// ASCII lowercase, "text" changed to "text/plain" and "url" to
/// "text/uri-list" (whether it was "url": getData's convert-to-URL).
/// OWNED by `allocator`.
fn normalizedFormat(allocator: std.mem.Allocator, format: []const u8) !struct { format: []u8, url: bool } {
    const lowered = try std.ascii.allocLowerString(allocator, format);
    if (std.mem.eql(u8, lowered, "text")) {
        allocator.free(lowered);
        return .{ .format = try allocator.dupe(u8, "text/plain"), .url = false };
    }
    if (std.mem.eql(u8, lowered, "url")) {
        allocator.free(lowered);
        return .{ .format = try allocator.dupe(u8, "text/uri-list"), .url = true };
    }
    return .{ .format = lowered, .url = false };
}

/// Remove the item at `index` of `store`, which is in read/write mode, through the item list where there is one: its
/// remove(index) also lets go of the item's DataTransferItem, which then reads as disabled.
fn removeItem(internal: *InternalState, store: *drag_data_store.Store, index: usize) !void {
    const items = internal.items orelse return store.removeAt(index);
    try interfaces.DataTransferItemList.call_remove(items, @intCast(index));
}

/// Getter for types: "must return this DataTransfer object's types array"
/// (HTML 6.11.3), the same one until the item list changes or the object
/// loses its store. Chrome 160 and Firefox 162 give the same one just so;
/// Safari 27.3 makes one at each read. It is made here when script asks for
/// it first after a change, which nobody can tell.
pub fn get_types(instance: *runtime.Instance) anyerror!runtime.JSValue {
    const internal = getInternal(instance) orelse return (try engine.createFrozenArray(instance.ctx, &.{})).take();
    if (internal.typesNow() == null) try makeTypes(instance, internal);
    // The object keeps its array; the binding gets a hold of its own.
    return (try engine.retainValue(instance.ctx, internal.types.value())).take();
}

/// `types`, answered from the object (codegen direct_members.zig) while its array is that of the item list as it is.
pub fn direct_types(state: *const State) error{AskGeneric}!runtime.JSValue {
    return (Own.ofState(state) orelse return error.AskGeneric).typesNow() orelse error.AskGeneric;
}

/// The steps that HTML runs when the item list changed: "set the DataTransfer object's types array to the result of creating a frozen
/// array from L", in the object's own realm.
fn makeTypes(instance: *runtime.Instance, internal: *InternalState) !void {
    // 1. Let L be an empty sequence.
    const allocator = instance.ctx.allocator;
    var values: std.ArrayList(runtime.JSValue) = .empty;
    defer values.deinit(allocator);
    // 2. If the object is still associated with a drag data store:
    if (internal.store) |store| {
        // 2.1. Each text item's type string, in order.
        for (store.items.items) |item| {
            if (item.kind == .text) try values.append(allocator, runtime.JSValue.fromStringRef(item.type_string));
        }
        // 2.2. "Files" when any item is a file.
        if (store.hasFiles()) try values.append(allocator, runtime.JSValue.fromStringRef("Files"));
    }
    // 3. A frozen array of L.
    const array = try engine.createFrozenArray(instance.ctx, values.items);
    defer array.release();
    const kept = try engine.keepValueTracedFor(instance, instance.ctx, array.value);
    internal.types.release();
    internal.types = kept;
    internal.types_of = internal.changes();
}

/// Operation: getData(format), HTML 6.11.3.
pub fn call_getData(instance: *runtime.Instance, format: runtime.DOMString) anyerror!runtime.DOMString {
    // 1. Not associated with a drag data store: the empty string.
    const internal = getInternal(instance) orelse return runtime.DOMString.initEmpty();
    const store = internal.store orelse return runtime.DOMString.initEmpty();
    // 2. Protected mode: the empty string.
    if (store.mode == .protected) return runtime.DOMString.initEmpty();
    // 3-6. The format, lowercased; "text" and "url" (convert-to-URL).
    const allocator = instance.ctx.allocator;
    const normalized = try normalizedFormat(allocator, format.asSlice());
    defer allocator.free(normalized.format);
    // 7-8. The data of the text item of that type, or the empty string.
    const data = store.textData(normalized.format) orelse return runtime.DOMString.initEmpty();
    // 9. convert-to-URL: the first URL of the text/uri-list (RFC 2483: one
    //    URI per CRLF-separated line, "#" lines are comments).
    if (normalized.url) {
        var lines = std.mem.tokenizeAny(u8, data, "\r\n");
        while (lines.next()) |line| {
            const trimmed = std.mem.trim(u8, line, " \t");
            if (trimmed.len == 0 or trimmed[0] == '#') continue;
            return runtime.DOMString.initDupe(allocator, trimmed);
        }
        return runtime.DOMString.initEmpty();
    }
    // 10.
    return runtime.DOMString.initDupe(allocator, data);
}

/// Operation: clearData(format), HTML 6.11.3.
pub fn call_clearData(instance: *runtime.Instance, format: webidl.Opt(runtime.DOMString)) anyerror!void {
    // 1. Not associated with a drag data store: nothing happens.
    const internal = getInternal(instance) orelse return;
    const store = internal.store orelse return;
    // 2. Not in read/write mode: nothing happens.
    if (store.mode != .read_write) return;
    // 3. No argument: remove every text item.
    if (!format.was_passed) {
        // Clipboard API "fire a clipboard event" step 11.1.
        try store.noteClear(null);
        var index = store.length();
        while (index > 0) {
            index -= 1;
            if (store.items.items[index].kind != .text) continue;
            try removeItem(internal, store, index);
        }
        return;
    }
    // 4-5. The format, lowercased; "text" and "url".
    const allocator = instance.ctx.allocator;
    const normalized = try normalizedFormat(allocator, format.value.asSlice());
    defer allocator.free(normalized.format);
    try store.noteClear(normalized.format);
    // 6. Remove the text item of that type, if there is one.
    if (store.textIndex(normalized.format)) |index| try removeItem(internal, store, index);
}

/// Operation: setDragImage(image, x, y), HTML 6.11.3.
pub fn call_setDragImage(instance: *runtime.Instance, image: *runtime.Instance, x: i32, y: i32) anyerror!void {
    // 1. Not associated with a drag data store: nothing happens.
    const internal = getInternal(instance) orelse return;
    const store = try storeFor(instance, internal) orelse return;
    // 2. Not in read/write mode: nothing happens.
    if (store.mode != .read_write) return;
    // 3-4. The drag data store bitmap: the image (an img element's), or the
    // element's rendering - which the host draws (Crane renders nothing; it
    // keeps the element for the host's drag feedback) - and its hot spot.
    store.setBitmap(image, x, y);
}

/// Operation: setData(format, data), HTML 6.11.3.
pub fn call_setData(instance: *runtime.Instance, format: runtime.DOMString, data: runtime.DOMString) anyerror!void {
    // 1. Not associated with a drag data store: nothing happens.
    const internal = getInternal(instance) orelse return;
    const store = try storeFor(instance, internal) orelse return;
    // 2. Not in read/write mode: nothing happens.
    if (store.mode != .read_write) return;
    // 3-4. The format, lowercased; "text" and "url".
    const allocator = instance.ctx.allocator;
    const normalized = try normalizedFormat(allocator, format.asSlice());
    defer allocator.free(normalized.format);
    // 5. Remove the text item of that type, if there is one.
    if (store.textIndex(normalized.format)) |index| try removeItem(internal, store, index);
    // 6. Add a text item of that type with the data.
    _ = try store.addText(data.asSlice(), normalized.format);
    // Clipboard API "fire a clipboard event" step 11.2.
    store.noteSet(normalized.format);
}
