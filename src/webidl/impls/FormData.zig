//! Implementation for FormData interface
//!
//! XHR Standard: https://xhr.spec.whatwg.org/#interface-formdata
//!
//! FormData represents an ordered list of entries (name-value pairs).

const std = @import("std");
const invariant = @import("invariant");
const runtime = @import("runtime");
const dom = @import("dom");
const engine = @import("engine");
const webidl = @import("webidl");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const FormData = interfaces.FormData;

// Import internal FormData implementation
const xhr = @import("xhr");
const InternalFormData = xhr.form_data.FormData;

pub const State = FormData.State;

pub const ImplError = error{
    NotImplemented,
    OutOfMemory,
    InvalidState,
};

/// Entry type for iterable protocol
/// FormData iterates as (USVString, FormDataEntryValue) pairs
pub const IterableEntry = struct {
    name: []const u8,
    value: typedefs.FormDataEntryValue,
};

const Own = runtime.OwnState(State, InternalState);

/// Internal state for FormData implementation
pub const InternalState = struct {
    /// In the object's own State (runtime.OwnState): a page that posts makes one for each request. It was a block, and the entry list
    /// another, before anything was in it.
    pub const embedded_in_state = true;

    /// The entry list (ordered list of entries), and the allocator of all that is here.
    form_data: InternalFormData,
    /// Cached iterable entries for iteration protocol
    iterable_cache: ?[]IterableEntry = null,
    files_traced: bool = false,

    pub fn deinit(self: *InternalState) void {
        // Free iterable cache
        if (self.iterable_cache) |cache| self.form_data.allocator.free(cache);
        self.iterable_cache = null;
        self.form_data.empty();
    }

    /// runtime.VTable.ends_plainly: the engine traces no array of its files. Its entries are `letGo`'s.
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(InternalState, &.{ "form_data", "iterable_cache", "files_traced" });
            runtime.endKnowsFields(InternalFormData, &.{ "entries", "allocator" });
        }
        return !(Own.ofState(state) orelse return false).files_traced;
    }

    pub fn letGo(state: anytype) void {
        state._embedded.deinit();
    }
};

/// A FormData's entry list, given at construction when one exists already:
/// a body's parsed entries (Fetch's "package data" for FormData). Taken over on
/// success; on error the caller still owns it.
pub const construction_args = .{"entry_list"};

/// FormData's own construction steps: its state, over the given entry list, or a
/// new empty one. No wrapper is made before the final, infallible ownership
/// transfer.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    const internal = Own.createFor(StateType, instance);
    errdefer Own.remove(instance);
    internal.* = .{ .form_data = .{ .entries = .empty, .allocator = allocator } };
    if (comptime !@hasField(@TypeOf(args), "entry_list")) return;

    const given: *InternalFormData = args.entry_list;
    const trace = try materializeParsedFiles(instance, given);
    defer if (trace) |value| value.release();
    // The edge before the ownership transfer (lane traceerr1): a failure is
    // the errdefer's alone, and the caller still owns the entry list.
    try setFileTrace(instance, internal, trace);
    internal.form_data = given.*;
    given.allocator.destroy(given);
}

/// FormData's own teardown.
pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = Own.get(instance) orelse return;
    if (internal.files_traced) engine.forgetTracedChild(instance, .{ .name = "entryFiles" });
    internal.deinit();
    Own.remove(instance);
    // NOTE: Do NOT call runtime.Instance.deinit() - GC layer handles slab freeing
}

/// Constructor implementation
/// This is called when the interface is constructed from JavaScript
///
/// XHR: "The new FormData(form, submitter) constructor steps are: 1. If form
/// is given, then: 1. If submitter is non-null, then: 1. If submitter is not
/// a submit button, then throw a TypeError. 2. If submitter's form owner is
/// not form, then throw a "NotFoundError" DOMException. 2. Let list be the
/// result of constructing the entry list for form and submitter. 3. If list
/// is null, then throw an "InvalidStateError" DOMException. 4. Set this's
/// entry list to list." Steps 1.1-1.4 are the form's (dom.form_submission).
pub fn call_constructor(ctx: runtime.Context, form: webidl.Opt(*runtime.Instance), submitter: webidl.Opt(?*runtime.Instance)) !*runtime.Instance {
    // Its entry list is empty until the steps fill it.
    const instance = try FormData.init(ctx.allocator, ctx);
    if (form.was_passed) {
        const given_submitter: ?*runtime.Instance = if (submitter.was_passed) submitter.value else null;
        @import("dom").form_submission.constructEntryList(form.value, given_submitter, instance) catch |err| {
            runtime.gc.releaseFailedConstruction(instance);
            return err;
        };
    }
    return instance;
}

/// Fetch formData(), multipart steps 1–3: construct actual Files before the
/// parsed entry list becomes observable. Native byte records are not Instances.
fn materializeParsedFiles(instance: *runtime.Instance, list: *InternalFormData) !?engine.Owned {
    list.pruneGone();
    var count: usize = 0;
    for (list.entries.items) |entry| if (entry.value != .string) {
        count += 1;
    };
    if (count == 0) return null;

    const PreparedFile = struct {
        entry: *xhr.form_data.FormDataEntry,
        file: *runtime.Instance,
        keep: engine.Owned,
    };
    const prepared = try list.allocator.alloc(PreparedFile, count);
    defer list.allocator.free(prepared);
    var prepared_len: usize = 0;
    defer for (prepared[0..prepared_len]) |item| item.keep.release();
    const values = try list.allocator.alloc(runtime.JSValue, count);
    defer list.allocator.free(values);

    for (list.entries.items) |*entry| {
        const file = switch (entry.value) {
            .string => continue,
            .blob_instance => |blob| fileOf(blob),
            .file => |record| blk: {
                // File's constructor takes its parts converted (GitHub
                // #505): one buffer source over the record's bytes, which
                // "process blob parts" copies (it only reads them).
                var bytes: webidl.ArrayBuffer = .{ .data = @constCast(record.data), .detached = false };
                const parts = [_]typedefs.BlobPart{.{ .buffer_source = .{ .array_buffer = &bytes } }};
                break :blk try interfaces.File.call_constructor(instance.ctx, &parts, entry.filename orelse "blob", .passed(.{
                    .base = .{ .type = runtime.DOMString.initInterned(record.content_type orelse "text/plain") },
                }));
            },
        };
        const generation = runtime.SlabAllocator.generationOf(file);
        defer if (entry.value == .file) file.releaseIfUnwrapped(generation);
        const keep = try engine.retainValue(instance.ctx, .{ .instance = file });
        prepared[prepared_len] = .{ .entry = entry, .file = file, .keep = keep };
        values[prepared_len] = keep.value;
        prepared_len += 1;
    }

    // All fallible work precedes replacement: the caller's records remain
    // unchanged on error, and each prepared File is rooted across allocations.
    const trace = try engine.createSequenceOfValues(instance.ctx, values);
    for (prepared) |item| {
        if (item.entry.value == .file) item.entry.value.deinit(list.allocator);
        item.entry.value = .{ .blob_instance = storedFile(item.file) };
    }
    return trace;
}

fn getInternal(instance: *runtime.Instance) ?*InternalState {
    return Own.get(instance);
}

/// The entry list of the FormData whose State a direct member is given. A look at it may drop entries whose File is gone.
fn listOf(data: *const State) error{AskGeneric}!*InternalFormData {
    return @constCast(&(Own.ofState(data) orelse return error.AskGeneric).form_data);
}

/// Operation: append (string overload)
///
/// Spec: https://xhr.spec.whatwg.org/#dom-formdata-append
/// Appends a new value to an existing key, or adds the key if it doesn't exist.
pub fn call_append(instance: *runtime.Instance, name: runtime.USVString, value: runtime.USVString) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidState;
    try internal.form_data.appendString(name, value);
    // HTML create an entry 1-2: native form controls supply DOMStrings,
    // too. These are the entry's owned copies, so scalarize in place.
    const entry = &internal.form_data.entries.items[internal.form_data.entries.items.len - 1];
    @import("infra").string.replaceLoneSurrogatesWtf8(@constCast(entry.name));
    @import("infra").string.replaceLoneSurrogatesWtf8(@constCast(entry.value.string));
}

/// XHR append steps 1–3, with HTML's create-an-entry File conversion.
pub fn call_append__1(instance: *runtime.Instance, name: runtime.USVString, blob: *runtime.Instance, filename: webidl.Opt(runtime.USVString)) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidState;
    const file = try entryFile(instance.ctx, blob, filename);
    const generation = runtime.SlabAllocator.generationOf(file);
    defer if (file != blob) file.releaseIfUnwrapped(generation);
    const trace = try prepareFileTrace(instance, internal, null, file);
    defer if (trace) |value| value.release();
    try internal.form_data.appendBlobInstance(name, storedFile(file), null);
    const entry = &internal.form_data.entries.items[internal.form_data.entries.items.len - 1];
    @import("infra").string.replaceLoneSurrogatesWtf8(@constCast(entry.name));
    try setFileTrace(instance, internal, trace);
}

/// A File an entry keeps: with its slab generation and realm, and the check
/// that reads them. The traced "entryFiles" array keeps it; when that edge
/// is lost the entry reads as gone - dropped, never a freed or reissued
/// object (CE2-M2; dom.custom_elements.KeptInstance's rule).
fn storedFile(file: *runtime.Instance) xhr.form_data.BlobInstance {
    return .{ .object = file, .generation = runtime.SlabAllocator.generationOf(file), .realm = file.ctx, .is_live = &fileIsLive };
}

fn keptFile(blob: xhr.form_data.BlobInstance) @import("dom").custom_elements.KeptInstance {
    return .{ .instance = @ptrCast(@alignCast(blob.object)), .generation = blob.generation, .realm = @ptrCast(@alignCast(blob.realm)) };
}

fn fileIsLive(blob: xhr.form_data.BlobInstance) bool {
    return keptFile(blob).get() != null;
}

/// An entry's File, read after the entry list dropped the gone ones
/// (InternalFormData.pruneGone).
fn fileOf(blob: xhr.form_data.BlobInstance) *runtime.Instance {
    return @ptrCast(@alignCast(blob.object));
}

fn entryFile(realm: runtime.Context, blob: *runtime.Instance, filename: webidl.Opt(runtime.USVString)) !*runtime.Instance {
    if (!filename.was_passed and blob.stateAs(interfaces.File.State) != null) return blob;
    // `new File([blob], ...)`: the one part is the Blob, converted.
    const parts = [_]typedefs.BlobPart{.{ .blob = blob }};
    var content_type = try interfaces.Blob.get_type(blob);
    defer content_type.deinit(blob.ctx.allocator);
    // HTML create an entry, step 3.2: renaming a File keeps its other attributes.
    const modified = if (blob.stateAs(interfaces.File.State) != null) try interfaces.File.get_lastModified(blob) else null;
    const file = try interfaces.File.call_constructor(realm, &parts, filename.getOrDefault("blob"), .passed(.{
        .base = .{ .type = content_type },
        .lastModified = modified,
    }));
    const generation = runtime.SlabAllocator.generationOf(file);
    errdefer file.releaseIfUnwrapped(generation);
    // HTML "create an entry" 3.1/3.2 does not normalize the Blob's type.
    // As for XHR's response Blob (codex-xhr Q8), preserve it exactly before
    // tracing or exposing this fresh File; the constructor copied its data.
    try @import("dom").blob_bytes.setExactType(file, content_type.asSlice());
    return file;
}

fn prepareFileTrace(instance: *runtime.Instance, internal: *InternalState, excluding_name: ?[]const u8, added: ?*runtime.Instance) !?engine.Owned {
    if (!instance.ctx.hasEngine()) return null;
    internal.form_data.pruneGone();
    var files: std.ArrayList(*runtime.Instance) = .empty;
    defer files.deinit(internal.form_data.allocator);
    for (internal.form_data.entries.items) |entry| {
        if (excluding_name) |name| if (std.mem.eql(u8, entry.name, name)) continue;
        switch (entry.value) {
            .blob_instance => |blob| try files.append(internal.form_data.allocator, fileOf(blob)),
            else => {},
        }
    }
    if (added) |file| try files.append(internal.form_data.allocator, file);
    if (files.items.len == 0) return null;
    return try engine.createSequenceOfPlatformObjects(instance.ctx, files.items);
}

/// Fails when the array could not be kept (engine.traceValueChecked; lane
/// traceerr1). Every caller but construction is a method script calls on
/// this object, so the edge hangs from a wrapper that exists - a private
/// property, whose failure ends the process; what can fail there is a realm
/// whose engine went.
fn setFileTrace(instance: *runtime.Instance, internal: *InternalState, trace: ?engine.Owned) engine.Error!void {
    const array = trace orelse {
        if (internal.files_traced) engine.forgetTracedChild(instance, .{ .name = "entryFiles" });
        internal.files_traced = false;
        return;
    };
    try engine.traceValueChecked(instance, array.value, .{ .name = "entryFiles" });
    internal.files_traced = true;
}

/// Operation: delete
///
/// Spec: https://xhr.spec.whatwg.org/#dom-formdata-delete
/// Removes all values associated with a given key.
pub fn call_delete(instance: *runtime.Instance, name: runtime.USVString) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidState;
    const trace = try prepareFileTrace(instance, internal, name, null);
    defer if (trace) |value| value.release();
    internal.form_data.delete(name);
    try setFileTrace(instance, internal, trace);
}

/// Operation: get
///
/// Spec: https://xhr.spec.whatwg.org/#dom-formdata-get
/// Returns the first value associated with a given key.
pub fn call_get(instance: *runtime.Instance, name: runtime.USVString) anyerror!?typedefs.FormDataEntryValue {
    const internal = getInternal(instance) orelse return error.InvalidState;

    const entry = internal.form_data.get(name) orelse return null;

    return switch (entry) {
        .string => |s| .{ .usvstring = s }, // USVString is []const u8
        .file => invariant.fail(@src(), "construction materializes every native file record"),
        .blob_instance => |blob| .{ .file = fileOf(blob) }, // The stored File (get dropped gone ones)
    };
}

// Direct members (codegen direct_members.zig).

/// `get` where the first entry of the name is a string: BORROWED from it. A File is the operation's to hand out.
pub fn direct_get(data: *const State, name: *dom.CallText) error{AskGeneric}!?[]const u8 {
    const entry = (try listOf(data)).get(name.bytes()) orelse return null;
    return if (entry == .string) entry.string else error.AskGeneric;
}

pub fn direct_has(data: *const State, name: *dom.CallText) error{AskGeneric}!bool {
    return (try listOf(data)).has(name.bytes());
}

/// Operation: getAll
///
/// Spec: https://xhr.spec.whatwg.org/#dom-formdata-getall
/// Returns all values associated with a given key.
pub fn call_getAll(instance: *runtime.Instance, name: runtime.USVString) anyerror!runtime.JSValue {
    const internal = getInternal(instance) orelse return error.InvalidState;

    const values = try internal.form_data.getAll(internal.form_data.allocator, name);
    defer internal.form_data.allocator.free(values);
    // XHR getAll: preserve File values, including repeated references.
    const js_values = try internal.form_data.allocator.alloc(runtime.JSValue, values.len);
    defer internal.form_data.allocator.free(js_values);
    for (values, js_values) |entry, *value| value.* = switch (entry) {
        .string => |text| runtime.JSValue.fromStringRef(text),
        .blob_instance => |blob| .{ .instance = fileOf(blob) },
        .file => invariant.fail(@src(), "construction materializes every native file record"),
    };
    const array = try engine.createSequenceOfValues(instance.ctx, js_values);
    return array.take();
}

/// Operation: has
///
/// Spec: https://xhr.spec.whatwg.org/#dom-formdata-has
/// Returns whether a FormData object contains a certain key.
pub fn call_has(instance: *runtime.Instance, name: runtime.USVString) anyerror!bool {
    const internal = getInternal(instance) orelse return error.InvalidState;
    return internal.form_data.has(name);
}

/// Operation: set
///
/// Spec: https://xhr.spec.whatwg.org/#dom-formdata-set
/// Sets a new value for an existing key, or adds the key if it doesn't exist.
/// Replaces all existing values.
pub fn call_set(instance: *runtime.Instance, name: runtime.USVString, value: runtime.USVString) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidState;
    const trace = try prepareFileTrace(instance, internal, name, null);
    defer if (trace) |kept| kept.release();
    try internal.form_data.setString(name, value);
    try setFileTrace(instance, internal, trace);
}

pub fn call_set__1(instance: *runtime.Instance, name: runtime.USVString, blob: *runtime.Instance, filename: webidl.Opt(runtime.USVString)) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidState;
    const file = try entryFile(instance.ctx, blob, filename);
    const generation = runtime.SlabAllocator.generationOf(file);
    defer if (file != blob) file.releaseIfUnwrapped(generation);
    const trace = try prepareFileTrace(instance, internal, name, file);
    defer if (trace) |value| value.release();
    try internal.form_data.setBlobInstance(name, storedFile(file), null);
    try setFileTrace(instance, internal, trace);
}

/// Get entries for iterable protocol (used by V8Interface)
///
/// Returns entries that can be iterated by entries(), keys(), values(), Symbol.iterator.
/// File values are the same platform objects returned by get and getAll.
pub fn getEntriesForIterable(instance: *runtime.Instance) ?[]const IterableEntry {
    const internal = getInternal(instance) orelse return null;

    // Build array of IterableEntry from internal form data entries
    // We need to store these in InternalState since the slice must outlive this call
    internal.form_data.pruneGone();
    const entries = internal.form_data.entries.items;

    // Allocate space for iterable entries (cached in internal state)
    // Free previous cache if any
    if (internal.iterable_cache) |cache| {
        internal.form_data.allocator.free(cache);
        internal.iterable_cache = null;
    }

    const iterable_entries = internal.form_data.allocator.alloc(IterableEntry, entries.len) catch return null;
    for (iterable_entries, entries) |*pair, *entry| pair.* = pairOf(entry);

    // Cache for lifetime management
    internal.iterable_cache = iterable_entries;

    return iterable_entries;
}

/// The pair at `index` alone, which a step of an iterator reads: the list of
/// them all was made for each step.
pub fn getEntryInternal(instance: *runtime.Instance, index: usize) ?IterableEntry {
    const internal = getInternal(instance) orelse return null;
    internal.form_data.pruneGone();
    const entries = internal.form_data.entries.items;
    return if (index < entries.len) pairOf(&entries[index]) else null;
}

fn pairOf(entry: *const xhr.form_data.FormDataEntry) IterableEntry {
    return .{
        .name = entry.name,
        .value = switch (entry.value) {
            .string => |s| .{ .usvstring = s },
            .file => invariant.fail(@src(), "construction materializes every native file record"),
            // A File the entry keeps (gone ones were just dropped).
            .blob_instance => |blob| .{ .file = fileOf(blob) },
        },
    };
}

/// Alias for getEntriesForIterable - called by generated interface
pub const getEntriesInternal = getEntriesForIterable;
