//! Implementation for Headers interface
//!
//! Wraps Fetch internal HeaderList to provide WebIDL interface.
//! Spec: https://fetch.spec.whatwg.org/#headers-class

const std = @import("std");
const runtime = @import("runtime");
const dom = @import("dom");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");

// Import Fetch internal structures
const fetch = @import("fetch");
const webidl = @import("webidl");
const HeaderList = fetch.internal.HeaderList;
const HeaderGuard = fetch.internal.HeaderGuard;
const validation = fetch.internal.validation;
const headers_class = fetch.webidl.headers;
const engine = @import("engine");

const Headers = interfaces.Headers;
const same_object = dom.same_object;

pub const State = Headers.State;

/// Entry type for pair iterable support
/// Must have .name and .value fields as []const u8 for V8 iteration
pub const IterableEntry = fetch.internal.header_list.Header;

pub const ImplError = error{
    OutOfMemory,
    TypeError,
    InvalidHeader,
};

/// Internal state wraps Fetch HeaderList
pub const InternalState = struct {
    /// In the object's own State (runtime.OwnState): `list` may name `header_list` there.
    pub const embedded_in_state = true;
    /// Its wrapper's place for its owner's (codegen same_object_children.zig, `in_fields`).
    pub const traced_fields: u8 = 1;

    allocator: std.mem.Allocator,
    /// Storage for a Headers object that owns its list - `new Headers()`.
    /// Unused for a Request's or Response's headers; see `list`.
    header_list: HeaderList,
    /// The header list this object IS, per the spec: `&header_list` when
    /// `owns_headers`, otherwise the owning Request's or Response's own list.
    ///
    /// A POINTER, not a copy. `initWithHeaderList` used to take
    /// `header_list.*` - a by-value copy of the owner's ArrayList header - so
    /// the two shared one buffer through two headers. The first append past
    /// capacity reallocated it under the owner, who then freed the old buffer's
    /// entries again at deinit (a double free, 0xAA-poisoned), and an append
    /// that did not reallocate was invisible to the owner, whose length never
    /// moved: `request.headers.append(...)` never reached `fetch(request)`.
    list: *HeaderList,
    guard: HeaderGuard,
    /// `list` sorted and combined, which is what an iteration goes over
    /// (Fetch, "value pairs to iterate over"), as it was when its `changes`
    /// was `sorted_at`: made once for the steps between two changes.
    sorted_list: ?HeaderList = null,
    sorted_at: u32 = 0,
    /// If true, we own the header_list and should deinit it.
    /// If false, we're wrapping another object's header_list (e.g., Response/Request)
    /// and should NOT deinit it (the owner will).
    owns_headers: bool = true,
    /// For a Request's or Response's headers whose owner script had not seen
    /// when they were made: the owner, kept alive by this object, because
    /// `list` points into it.
    owner: ?Owner = null,

    /// The Request or Response whose list this object is.
    ///
    /// The dependency runs from the Headers to its owner, the reverse of
    /// `xhr.upload`: the data is the OWNER's header list, so it is the owner
    /// that must outlive the Headers - `const h = (await fetch(u)).headers`
    /// holds only the Headers. So this object's wrapper keeps the owner's: by
    /// the field each has for the other, which the owner's generated getter
    /// writes as soon as the object is made (dom.same_object_cache.
    /// madeInFields), and by an edge of its own for an owner that has no
    /// wrapper (same_object.Traced), which makes that. The owner's
    /// `cached_headers` is weak: a pair that script drops is collected.
    const Owner = struct {
        edge: same_object.Traced,
    };

    /// runtime.VTable.ends_plainly: the list is a Request's or a Response's, or its own and nothing was ever in it, and nobody went over
    /// it. The edge to an owner went with its wrapper.
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{});
            runtime.endKnowsFields(InternalState, &.{ "allocator", "header_list", "list", "guard", "sorted_list", "sorted_at", "owns_headers", "owner" });
            runtime.endKnowsFields(HeaderList, &.{ "allocator", "entries", "changes" });
        }
        const self: *const InternalState = &state._embedded;
        return self.sorted_list == null and (!self.owns_headers or self.header_list.entries.capacity == 0);
    }
};

const Own = runtime.OwnState(State, InternalState);

/// The internal state of `instance`, a Headers object whose wrapper the binding was called with.
inline fn internalOf(instance: *runtime.Instance) *InternalState {
    return Own.get(instance).?;
}

/// A Request's or Response's headers are given at construction: the owner's
/// header list (`header_list`, by reference), its guard and the owner - the
/// three go together. This object then IS that list and does NOT own it: the
/// owner frees the header strings. It keeps `owner` alive - see
/// `InternalState.Owner`.
pub const construction_args = .{ "header_list", "guard", "owner" };

/// Headers' own construction steps: an empty list of its own under the guard
/// "none" (`new Headers()`), or a Request's or Response's list when given.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    const internal = Own.createFor(StateType, instance);
    if (@hasField(@TypeOf(args), "header_list")) {
        const owner: *runtime.Instance = args.owner;
        internal.* = .{
            .allocator = allocator,
            .header_list = HeaderList.init(allocator), // unused storage
            .list = args.header_list, // the owner's own list, by reference
            .guard = args.guard,
            .owns_headers = false, // We don't own the headers - Response/Request does
            .owner = if (engine.hasWrapper(owner)) null else .{
                .edge = .{ .slot = .{ .name = "owner" } },
            },
        };
        // Fails the construction when the edge could not be drawn (lane
        // traceerr1): a Headers that names its owner's list must keep it.
        if (internal.owner) |*link| try link.edge.hold(instance, owner);
    } else {
        internal.* = .{
            .allocator = allocator,
            .header_list = HeaderList.init(allocator),
            .list = &internal.header_list,
            .guard = .none,
        };
    }
}

/// Deinitialize - clean up owned resources only
/// NOTE: Do NOT call runtime.Instance.deinit() here!
/// The GC integration layer (gc_integration.onObjectFreed) handles:
/// 1. Calling this deinit function (via vtable.deinit)
/// 2. Freeing the Instance handle back to the SlabAllocator
/// Calling Instance.deinit from here would cause infinite recursion.
pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = Own.get(instance) orelse return;
    // Free cached sorted list if any (we always own this)
    if (internal.sorted_list) |*sorted| {
        sorted.deinit();
    }
    // Only free header_list if we own it
    // When created via initWithHeaderList, we don't own the headers -
    // the Response/Request does and will free them in its deinit
    if (internal.owns_headers) {
        internal.header_list.deinit();
    }
    // The owner hands out a fresh Headers over the same list next time.
    if (internal.owner) |*owner| owner.edge.release(instance);
    Own.remove(instance);
    // NOTE: Do NOT call runtime.Instance.deinit(instance) here!
    // The GC integration layer handles slab freeing after this returns.
}

/// Constructor
pub fn call_constructor(instance: *runtime.Instance, init_data: webidl.Opt(typedefs.HeadersInit)) !void {
    // Handle init_data based on its variant
    if (init_data.wasPassed()) {
        const headers_init = init_data.getValue();
        // 2. Fill this with init: every sequence item a pair, then Headers'
        //    "append" - under this object's guard, "none".
        const internal = internalOf(instance);
        switch (headers_init) {
            .sequence_byte_string_sequence => |outer_seq| {
                try headers_class.fillFromSequence(internal.allocator, internal.list, internal.guard, outer_seq);
            },
            .byte_string_byte_string_record => |entries| {
                for (entries) |entry| {
                    try headers_class.append(internal.allocator, internal.list, internal.guard, entry.key, entry.value);
                }
            },
        }
    }
}

/// append(name, value): Fetch "append" under this object's guard.
///
/// Spec: https://fetch.spec.whatwg.org/#dom-headers-append
pub fn call_append(instance: *runtime.Instance, name: runtime.ByteString, value: runtime.ByteString) anyerror!void {
    const internal = internalOf(instance);
    try headers_class.append(internal.allocator, internal.list, internal.guard, name, value);
}

/// delete(name)
///
/// Spec: https://fetch.spec.whatwg.org/#dom-headers-delete
pub fn call_delete(instance: *runtime.Instance, name: runtime.ByteString) anyerror!void {
    const internal = internalOf(instance);
    try headers_class.delete(internal.list, internal.guard, name);
}

/// get(name) -> ByteString?
///
/// Spec: https://fetch.spec.whatwg.org/#dom-headers-get
pub fn call_get(instance: *runtime.Instance, name: runtime.ByteString) anyerror!?runtime.ByteString {
    const internal = internalOf(instance);

    // 1. If name is not a header name, then throw a TypeError.
    if (!validation.isValidHeaderName(name)) {
        return error.TypeError;
    }

    // 2. Return the result of getting name from this's header list.
    return internal.list.get(internal.allocator, name) catch |err| {
        return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
        };
    };
}

// Direct members (codegen direct_members.zig). A name that is no header name throws, the operation's to do.

/// `get` of a name one header has, or none: BORROWED. The values of two are joined for the call.
pub fn direct_get(headers: *const State, name: *dom.CallText) error{AskGeneric}!?[]const u8 {
    if (!validation.isValidHeaderName(name.bytes())) return error.AskGeneric;
    var found: ?[]const u8 = null;
    for (Own.ofState(headers).?.list.entries.items) |header| {
        if (!std.ascii.eqlIgnoreCase(header.name, name.bytes())) continue;
        if (found != null) return error.AskGeneric;
        found = header.value;
    }
    return found;
}

pub fn direct_has(headers: *const State, name: *dom.CallText) error{AskGeneric}!bool {
    if (!validation.isValidHeaderName(name.bytes())) return error.AskGeneric;
    return Own.ofState(headers).?.list.contains(name.bytes());
}

/// getSetCookie() -> sequence<ByteString>: the values of every `Set-Cookie`
/// header, in order - not combined, and an empty list when there is none.
///
/// Spec: https://fetch.spec.whatwg.org/#dom-headers-getsetcookie
pub fn call_getSetCookie(instance: *runtime.Instance) anyerror!runtime.JSValue {
    const internal = internalOf(instance);
    const allocator = internal.allocator;

    // The return value IS the JavaScript value (AGENTS.md), so the Array is
    // made here. A ByteString is isomorphic-decoded: each byte one code
    // point.
    var decoded: std.ArrayListUnmanaged([]u8) = .empty;
    defer {
        for (decoded.items) |d| allocator.free(d);
        decoded.deinit(allocator);
    }
    var values: std.ArrayListUnmanaged(runtime.JSValue) = .empty;
    defer values.deinit(allocator);
    // 1. If this's header list does not contain `Set-Cookie`, then return «».
    // 2. Return the values of all headers in this's header list whose name
    //    is a byte-case-insensitive match for `Set-Cookie`, in order.
    for (internal.list.entries.items) |header| {
        if (!std.ascii.eqlIgnoreCase(header.name, "set-cookie")) continue;
        const text = try isomorphicDecode(allocator, header.value);
        decoded.append(allocator, text) catch |err| {
            allocator.free(text);
            return err;
        };
        try values.append(allocator, runtime.JSValue.fromStringRef(text));
    }
    const array = try engine.createSequenceOfValues(engine.currentRealm() orelse instance.ctx, values.items);
    return array.take();
}

/// Infra "isomorphic decode", as UTF-8: each byte the code point of its
/// value. Owned.
fn isomorphicDecode(allocator: std.mem.Allocator, bytes: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    for (bytes) |byte| {
        if (byte < 0x80) {
            try out.append(allocator, byte);
        } else {
            try out.appendSlice(allocator, &.{ 0xC0 | (byte >> 6), 0x80 | (byte & 0x3F) });
        }
    }
    return out.toOwnedSlice(allocator);
}

/// has(name) -> boolean
pub fn call_has(instance: *runtime.Instance, name: runtime.ByteString) anyerror!bool {
    const internal = internalOf(instance);

    // Validate name
    if (!validation.isValidHeaderName(name)) {
        return error.TypeError;
    }

    return internal.list.contains(name);
}

/// set(name, value)
///
/// Spec: https://fetch.spec.whatwg.org/#dom-headers-set
pub fn call_set(instance: *runtime.Instance, name: runtime.ByteString, value: runtime.ByteString) anyerror!void {
    const internal = internalOf(instance);
    try headers_class.set(internal.list, internal.guard, name, value);
}

/// The value pairs to iterate over: "the return value of running sort and
/// combine with this's header list" (Fetch 5.1), BORROWED until the list
/// changes. Each step of an iterator asks for one, and sorted them all anew;
/// the browsers keep them until a change (Blink HeadersIterationSource, WebKit
/// FetchHeaders::Iterator by an update counter, Gecko InternalHeaders'
/// mSortedList).
pub fn getEntriesInternal(instance: *runtime.Instance) ?[]const IterableEntry {
    const internal = Own.get(instance) orelse return null;
    if (internal.sorted_list) |*sorted| {
        if (internal.sorted_at == internal.list.changes) return sorted.entries.items;
        sorted.deinit();
        internal.sorted_list = null;
    }
    internal.sorted_list = internal.list.sortAndCombine(internal.allocator) catch return null;
    internal.sorted_at = internal.list.changes;
    return internal.sorted_list.?.entries.items;
}
