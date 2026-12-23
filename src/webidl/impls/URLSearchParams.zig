//! Implementation for URLSearchParams interface
//!
//! WHATWG URL Standard implementation
//! Spec: https://url.spec.whatwg.org/#interface-urlsearchparams

const std = @import("std");
const sorting = @import("sorting");
const runtime = @import("runtime");
const webidl = @import("webidl");
const engine = @import("engine");
const dom = @import("dom");
const interfaces = @import("interfaces");
const URLSearchParams = interfaces.URLSearchParams;
const typedefs = @import("typedefs");

// Import URL infrastructure
const infra = @import("infra");
const form_parser = @import("form_parser");
const form_serializer = @import("form_serializer");
const Tuple = form_parser.Tuple;

pub const State = URLSearchParams.State;

/// The constructor's `init`: (sequence<sequence<USVString>> or
/// record<USVString, USVString> or USVString), converted by the binding
/// (WebIDL 3.2.25).
const Init = typedefs.SequenceOfSequenceUSVStringOrRecordOfUSVStringToUSVStringOrUSVString;

/// Internal state for URLSearchParams implementation
/// Stores the list of name-value tuples
pub const InternalState = struct {
    list: infra.List(Tuple),
    url_object: ?*runtime.Instance, // Back-reference to URL
    allocator: std.mem.Allocator,

    pub fn deinit(self: *InternalState, allocator: std.mem.Allocator) void {
        // Free all tuples
        for (0..self.list.len) |i| {
            if (self.list.get(i)) |tuple| {
                tuple.deinit(self.allocator);
            }
        }
        self.list.deinit();
        allocator.destroy(self);
    }
};

/// The hooks this type owns (src/dom), installed once, at process start, by crane.Process through the generated interface.
pub fn installHooks() void {
    dom.url_query.installQuery(.{ .initialize = &initializeForUrl, .set_list = &setList });
}

/// `dom.url_query`: "initialize a URL object" steps 4-5, for its new query object.
fn initializeForUrl(instance: *runtime.Instance, url: *runtime.Instance, text: []const u8) anyerror!void {
    try setList(instance, text);
    const internal = (instance.stateAs(State) orelse return error.InvalidState).own._internal orelse return error.InvalidState;
    internal.url_object = url;
}

/// `dom.url_query`: "Set query's list to the result of parsing" `text`.
fn setList(instance: *runtime.Instance, text: []const u8) anyerror!void {
    const internal = (instance.stateAs(State) orelse return error.InvalidState).own._internal orelse return error.InvalidState;
    for (internal.list.toSlice()) |tuple| tuple.deinit(internal.allocator);
    internal.list.clear();
    try appendParsed(internal, text);
}

/// The result of parsing `text` ("application/x-www-form-urlencoded parsing"), at the list's end.
fn appendParsed(internal: *InternalState, text: []const u8) !void {
    if (text.len == 0) return;
    const tuples = try form_parser.parse(internal.allocator, text);
    defer internal.allocator.free(tuples);
    for (tuples, 0..) |tuple, at| internal.list.append(tuple) catch |err| {
        // The list has the ones before it.
        for (tuples[at..]) |left| left.deinit(internal.allocator);
        return err;
    };
}

/// Initialize instance
pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    const instance = try runtime.Instance.init(allocator, StateType, vtable, ctx);
    return instance;
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    if (state.own._internal) |internal| {
        // The URL object must not free this again, nor read it.
        if (internal.url_object) |url| dom.url_query.queryObjectEnds(url);

        const allocator = internal.allocator;
        internal.deinit(allocator);
        state.own._internal = null; // Mark as cleaned up to prevent double-free
    }
    // NOTE: Do NOT call runtime.Instance.deinit() - GC layer handles slab freeing
}

/// Constructor implementation
/// Spec: https://url.spec.whatwg.org/#dom-urlsearchparams-urlsearchparams
///
/// `init` is `optional (sequence<sequence<USVString>> or record<USVString,
/// USVString> or USVString) init = ""`. The binding converts it (WebIDL
/// 3.2.25: an Object with @@iterator is the sequence, any other Object the
/// record, everything else the USVString) and frees what it converted once
/// this returns, so every string kept is copied.
pub fn call_constructor(instance: *runtime.Instance, init_data: webidl.Opt(Init)) !void {
    const allocator = instance.ctx.allocator;
    // The optional argument's default, "", for undefined as for absent.
    if (!init_data.was_passed) return initializeFromString(allocator, instance, "");
    switch (init_data.value) {
        // "Initialize" step 1: for each innerSequence of init, if its size is
        // not 2, throw a TypeError; otherwise append (innerSequence[0],
        // innerSequence[1]).
        .sequence_usvstring_sequence => |sequences| return initializeFromPairs(allocator, instance, sequences),
        // "Initialize" step 2: for each name -> value of init, append
        // (name, value).
        .usvstring_usvstring_record => |record| return initializeFromPairs(allocator, instance, record),
        // Constructor step 1: a string starting with "?" loses it. Then
        // "initialize" step 3: parse it.
        .usvstring => |text| {
            const query = if (text.len > 0 and text[0] == '?') text[1..] else text;
            return initializeFromString(allocator, instance, query);
        },
    }
}

/// "Initialize" with a list of name-value pairs - `init`'s sequence member
/// (each inner sequence must hold two strings: a TypeError otherwise) or its
/// record member - each appended in order. The strings are copied.
fn initializeFromPairs(
    allocator: std.mem.Allocator,
    instance: *runtime.Instance,
    pairs: anytype,
) !void {
    const from_sequences = comptime @TypeOf(pairs) == []const []const runtime.USVString;
    const state = instance.getState(State);

    // Create InternalState. The instance holds it from here, so a failure
    // below frees it with the pairs already appended (`deinit`, run by the
    // generated constructor's `releaseFailedConstruction`).
    const internal = try allocator.create(InternalState);
    internal.* = InternalState{
        .list = infra.List(Tuple).init(allocator),
        .url_object = null,
        .allocator = allocator,
    };
    state.own._internal = internal;

    for (pairs) |pair| {
        if (from_sequences and pair.len != 2) return error.TypeError;
        const pair_name: []const u8 = if (from_sequences) pair[0] else pair.key;
        const pair_value: []const u8 = if (from_sequences) pair[1] else pair.value;

        const name = try allocator.dupe(u8, pair_name);
        errdefer allocator.free(name);

        const value = try allocator.dupe(u8, pair_value);
        errdefer allocator.free(value);

        try internal.list.append(.{ .name = name, .value = value });
    }
}

/// Initialize from string (query string)
/// Spec: https://url.spec.whatwg.org/#concept-urlsearchparams-new step 3
fn initializeFromString(
    allocator: std.mem.Allocator,
    instance: *runtime.Instance,
    query: []const u8,
) !void {
    const state = instance.getState(State);

    // Create InternalState
    const internal = try allocator.create(InternalState);
    errdefer allocator.destroy(internal);

    internal.* = InternalState{
        .list = infra.List(Tuple).init(allocator),
        .url_object = null,
        .allocator = allocator,
    };

    // "Initialize" step 3 parses the string as it is: the constructor's step
    // 1 has already removed ONE leading "?" ("??a=b" is "%3Fa=b": Chrome,
    // Firefox and Safari, url/urlsearchparams-constructor.any.js).
    const query_string = query;

    errdefer internal.list.deinit();
    try appendParsed(internal, query_string);

    state.own._internal = internal;
}

// ========================================================================
// Update Steps
// ========================================================================

/// Update associated URL's query
/// Spec: https://url.spec.whatwg.org/#concept-urlsearchparams-update (lines 2057-2065)
fn updateSteps(instance: *runtime.Instance) !void {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return error.InvalidState;

    // 1. If query's URL object is null, then return.
    const url = internal.url_object orelse return;
    // 2. Let serializedQuery be the serialization of query's list.
    const serialized = try form_serializer.serialize(internal.allocator, internal.list.toSlice());
    defer internal.allocator.free(serialized);
    // 3. If serializedQuery is the empty string, then set serializedQuery to null.
    // 4. Set query's URL object's URL's query to serializedQuery.
    try dom.url_query.setQuery(url, if (serialized.len == 0) null else serialized);
}

// ========================================================================
// Getters
// ========================================================================

/// size getter
/// Spec: https://url.spec.whatwg.org/#dom-urlsearchparams-size (line 2062)
pub fn get_size(instance: *runtime.Instance) anyerror!u32 {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return error.InvalidState;
    return @intCast(internal.list.len);
}

// ========================================================================
// Methods
// ========================================================================

/// append method
/// Spec: https://url.spec.whatwg.org/#dom-urlsearchparams-append (lines 2064-2066)
pub fn call_append(instance: *runtime.Instance, name: runtime.USVString, value: runtime.USVString) anyerror!void {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return error.InvalidState;

    // Create owned copies
    const name_copy = try internal.allocator.dupe(u8, name);
    errdefer internal.allocator.free(name_copy);

    const value_copy = try internal.allocator.dupe(u8, value);
    errdefer internal.allocator.free(value_copy);

    // Append to list
    try internal.list.append(.{ .name = name_copy, .value = value_copy });

    // Run update steps
    try updateSteps(instance);
}

/// delete method
/// Spec: https://url.spec.whatwg.org/#dom-urlsearchparams-delete (lines 2068-2073)
pub fn call_delete(instance: *runtime.Instance, name: runtime.USVString, value: webidl.Opt(runtime.USVString)) anyerror!void {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return error.InvalidState;

    // "If value is given, remove all tuples whose name is name and value is
    // value" - the empty string included; "otherwise, remove all tuples
    // whose name is name".
    const value_slice = if (value.was_passed) value.value else "";
    const should_match_value = value.was_passed;

    var i: usize = 0;
    while (i < internal.list.len) {
        const tuple = internal.list.get(i).?;

        const should_remove = if (should_match_value)
            std.mem.eql(u8, tuple.name, name) and std.mem.eql(u8, tuple.value, value_slice)
        else
            std.mem.eql(u8, tuple.name, name);

        if (should_remove) {
            const removed = try internal.list.remove(i);
            removed.deinit(internal.allocator);
            // Don't increment i, check same index again
        } else {
            i += 1;
        }
    }

    // Run update steps
    try updateSteps(instance);
}

/// get method
/// Spec: https://url.spec.whatwg.org/#dom-urlsearchparams-get (lines 2075-2080)
pub fn call_get(instance: *runtime.Instance, name: runtime.USVString) anyerror!?runtime.USVString {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return error.InvalidState;

    // Find first tuple with matching name
    for (0..internal.list.len) |i| {
        const tuple = internal.list.get(i).?;
        if (std.mem.eql(u8, tuple.name, name)) {
            // Return copy of value using ctx.allocator so V8 interface layer can free it
            return try instance.ctx.allocator.dupe(u8, tuple.value);
        }
    }

    // Return null if not found (spec says return null, not empty string)
    return null;
}

// Direct members (codegen direct_members.zig): of the list itself, the value BORROWED from it.

pub fn direct_size(query: *const State) error{AskGeneric}!u32 {
    return @intCast((query.own._internal orelse return error.AskGeneric).list.len);
}

pub fn direct_get(query: *const State, name: *dom.CallText) error{AskGeneric}!?[]const u8 {
    for ((query.own._internal orelse return error.AskGeneric).list.toSlice()) |tuple| if (name.is(tuple.name)) return tuple.value;
    return null;
}

pub fn direct_has(query: *const State, name: *dom.CallText, _: dom.Omitted) error{AskGeneric}!bool {
    return try direct_get(query, name) != null;
}

/// getAll method
/// Spec: https://url.spec.whatwg.org/#dom-urlsearchparams-getall (lines 2082-2091)
/// Returns sequence<USVString> - all values for the given name
/// Uses instance.ctx.allocator so V8 interface layer can free the result.
pub fn call_getAll(instance: *runtime.Instance, name: runtime.USVString) anyerror!runtime.JSValue {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return error.InvalidState;

    // The return type is `sequence<USVString>`, and an impl's return value IS
    // the JavaScript return value - nothing marshals it on the way out
    // (AGENTS.md, "An impl's return value is the JS return value, verbatim").
    // So the Array is made here, including for no matches: the spec's answer
    // is an EMPTY LIST. (`websockets/constants.sub.js` opens with
    // `params.getAll("wpt_flags").indexOf(flag)`; an `undefined` here aborted
    // every websockets/*.any.js before any WebSocket was constructed.)
    const allocator = instance.ctx.allocator;
    var values: std.ArrayListUnmanaged(runtime.JSValue) = .empty;
    defer values.deinit(allocator);
    for (0..internal.list.len) |i| {
        const tuple = internal.list.get(i).?;
        // BORROWED for the call: the list keeps the string.
        if (std.mem.eql(u8, tuple.name, name)) try values.append(allocator, runtime.JSValue.fromStringRef(tuple.value));
    }

    // In the current realm; OWNED, handed to the binding.
    const array = try engine.createSequenceOfValues(engine.currentRealm() orelse instance.ctx, values.items);
    return array.take();
}

/// has method
/// Spec: https://url.spec.whatwg.org/#dom-urlsearchparams-has (lines 2093-2098)
pub fn call_has(instance: *runtime.Instance, name: runtime.USVString, value: webidl.Opt(runtime.USVString)) anyerror!bool {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return error.InvalidState;

    // "If value is given, return true if there is a tuple whose name is name
    // and value is value" - an empty string is a value too ("e=" has the
    // value ""): url/urlsearchparams-has.any.js in all three browsers.
    const value_slice = if (value.was_passed) value.value else "";
    const should_match_value = value.was_passed;

    for (0..internal.list.len) |i| {
        const tuple = internal.list.get(i).?;

        const matches = if (should_match_value)
            std.mem.eql(u8, tuple.name, name) and std.mem.eql(u8, tuple.value, value_slice)
        else
            std.mem.eql(u8, tuple.name, name);

        if (matches) return true;
    }

    return false;
}

/// set method
/// Spec: https://url.spec.whatwg.org/#dom-urlsearchparams-set (lines 2100-2109)
pub fn call_set(instance: *runtime.Instance, name: runtime.USVString, value: runtime.USVString) anyerror!void {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return error.InvalidState;

    // Find first tuple with matching name
    var found_index: ?usize = null;
    var i: usize = 0;
    while (i < internal.list.len) {
        const tuple = internal.list.get(i).?;

        if (std.mem.eql(u8, tuple.name, name)) {
            if (found_index == null) {
                // This is the first match - update it
                found_index = i;

                // Replace the tuple with new value
                const old_tuple = try internal.list.remove(i);
                old_tuple.deinit(internal.allocator);

                const name_copy = try internal.allocator.dupe(u8, name);
                errdefer internal.allocator.free(name_copy);
                const value_copy = try internal.allocator.dupe(u8, value);

                try internal.list.insert(i, .{ .name = name_copy, .value = value_copy });

                i += 1;
            } else {
                // This is a subsequent match - remove it
                const removed = try internal.list.remove(i);
                removed.deinit(internal.allocator);
                // Don't increment i
            }
        } else {
            i += 1;
        }
    }

    // If no match was found, append new tuple
    if (found_index == null) {
        const name_copy = try internal.allocator.dupe(u8, name);
        errdefer internal.allocator.free(name_copy);

        const value_copy = try internal.allocator.dupe(u8, value);
        errdefer internal.allocator.free(value_copy);

        try internal.list.append(.{ .name = name_copy, .value = value_copy });
    }

    // Run update steps
    try updateSteps(instance);
}

/// sort method
/// Spec: https://url.spec.whatwg.org/#dom-urlsearchparams-sort (lines 2111-2113)
pub fn call_sort(instance: *runtime.Instance) anyerror!void {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return error.InvalidState;

    // Step 1: "Sort all tuples in this's list, if any, by their names.
    // Sorting must be done by comparison of code units. The relative order
    // between tuples with equal names must be preserved." The names are
    // UTF-8, so they are compared as the UTF-16 code units they encode - a
    // name outside the BMP starts with a high surrogate and sorts before one
    // at or above U+E000, where comparing the UTF-8 bytes (code point order)
    // put it after.
    const items = internal.list.toSliceMut();
    sorting.stable(Tuple, items, {}, struct {
        fn lessThan(_: void, a: Tuple, b: Tuple) bool {
            return infra.wtf8.order(a.name, b.name) == .lt;
        }
    }.lessThan);

    // Run update steps
    try updateSteps(instance);
}

/// Internal: stringifier implementation
///
/// Returns the serialization of the URLSearchParams' list.
/// NOT a WebIDL operation - stringifiers are handled differently.
/// Spec: https://url.spec.whatwg.org/#urlsearchparams-stringification-behavior
pub fn serialize(instance: *runtime.Instance) anyerror!runtime.USVString {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return error.InvalidState;

    // Use the form serializer to serialize the list
    const serialized = try form_serializer.serialize(internal.allocator, internal.list.toSlice());
    return serialized;
}

/// Entry type for pair iterable support
/// NOTE: This has the same memory layout as Tuple, allowing zero-copy casting
pub const IterableEntry = struct {
    name: []const u8,
    value: []const u8,
};

/// Get entries for pair iterable support (used by V8 for iteration)
/// Returns a slice that points directly to internal state - NO ALLOCATION.
/// The returned slice is valid as long as the URLSearchParams instance exists.
pub fn getEntriesInternal(instance: *runtime.Instance) ?[]const IterableEntry {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return null;

    const tuples = internal.list.toSlice();
    if (tuples.len == 0) return &[_]IterableEntry{};

    // Tuple and IterableEntry have the same memory layout (two []const u8 fields).
    // We can safely cast the slice without allocation.
    // This is a zero-copy operation - we're just reinterpreting the existing data.
    const entries: []const IterableEntry = @ptrCast(tuples);
    return entries;
}
