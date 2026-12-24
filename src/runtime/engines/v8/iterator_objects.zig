//! The iterator objects of an interface with an iterable, a setlike or a maplike declaration, and its forEach (WebIDL 3.7.9 to
//! 3.7.12; lane bind621, GitHub #828).
//!
//! `params.entries()` is an object of the realm's "URLSearchParams Iterator" prototype with a target, a kind and an index (3.7.10.1).
//! V8 keeps them in two internal fields of the object (v8_wrapper.cpp IteratorField), which no script sees, and asks of every call of
//! `next` whether its `this` is such an object, by the function's signature. A new one is a copy of one the realm prepared.
//!
//! What a step gives is read from the target then, so a page sees what it changed since (3.7.10.2 steps 8 to 12). Where, a source says,
//! one for each kind of declaration (interface.zig):
//!
//!     const ends: bool
//!         An iterator that came to the end stays there, and lets its target go, as a Set's and a Map's do; a default iterator
//!         object goes on when there is more.
//!     fn read(isolate: *Isolate, object: *runtime.Instance, at: u64, kind: Kind, pair: *Pair) anyerror!?u64
//!         What is at `at`, as far as an iterator of `kind` gives it, and the place after it; null at the end. 0 is the first place.
//!
//! The three were properties of the iterator until #828, by name: `Object.keys(params.entries())` listed them, `iterator._index = 0`
//! began again, and a step was 34,000 instructions, of which the pair was none.
//!
//! The engines keep the three in an object of C++'s with a JavaScript object of a class of its own: Blink's SyncIteratorBase
//! (bindings/core/v8/iterable.h), Gecko's IterableIterator (dom/bindings/IterableIterator.h), WebKit's JSDOMIteratorBase
//! (bindings/js/JSDOMIterator.h). The two fields need no object of ours, so there is none to free.
const std = @import("std");
const runtime = @import("runtime");
const ffi = @import("ffi.zig");
const conv = @import("conversions.zig");
const interface_binding = @import("interface.zig");
const layout = @import("v8_layout.zig");
const protocol_agents = @import("protocol_agents.zig");
const webidl_conversions = @import("webidl_conversions.zig");

const Isolate = ffi.Isolate;
const FunctionCallbackInfo = ffi.FunctionCallbackInfo;

/// What an iterator gives: « key, value », the key or the value. The C++ side's IteratorKind.
pub const Kind = enum(u2) { entries = 0, keys = 1, values = 2 };

/// Where an iterator is, and its kind: one Number in the object, whole and exact for 2^51 places.
const Place = struct {
    at: u64 = 0,
    kind: Kind,

    fn of(number: f64) Place {
        return ofBits(@intFromFloat(number));
    }

    fn ofBits(bits: u64) Place {
        return .{ .at = bits >> 2, .kind = @fromBackingInt(@as(u2, @truncate(bits))) };
    }

    fn toNumber(self: Place) f64 {
        return @floatFromInt(self.at << 2 | @backingInt(self.kind));
    }
};

const State = struct { ?*runtime.Instance, Place };

/// What `this`, an iterator object, goes over, and where it is: its two fields, read in place. The API reads them for one that goes over
/// nothing any more - it let its target go at the end, or its target's realm ended - and for a place that no Smi holds.
inline fn stateOf(isolate: *Isolate, info: *const FunctionCallbackInfo) State {
    if (layout.smiOf(layout.receiverField(info, layout.iterator_place_field))) |number| {
        switch (layout.wrappedValue(isolate, layout.receiverField(info, layout.iterator_target_field))) {
            .object => |link| if (link.instance()) |instance| return .{ @ptrCast(instance), .ofBits(@as(u32, @bitCast(number))) },
            // No interface of a node's is iterable.
            .node, .none => {},
        }
    }
    return askedState(isolate, info);
}

noinline fn askedState(isolate: *Isolate, info: *const FunctionCallbackInfo) State {
    protocol_agents.countReadPath(isolate, "iterator_api_reads");
    var number: f64 = undefined;
    const target = ffi.v8_FunctionCallbackInfo_ReadIterator(info, &number);
    return .{ @ptrCast(@alignCast(target)), .of(number) };
}

/// A key or a value on its way to script: a text, BORROWED from the object for the step, or a handle.
pub const Part = struct {
    item: ffi.ListItem,
    /// A handle made for this step.
    owned: bool = false,

    /// A DOMString's or a USVString's.
    pub fn text(isolate: *Isolate, bytes: []const u8) error{OutOfMemory}!Part {
        if (webidl_conversions.textItem(bytes)) |item| return .{ .item = item };
        return ofHandle(conv.newStringFromWtf8(isolate, bytes) orelse return error.OutOfMemory);
    }

    /// A ByteString's.
    pub fn byteString(bytes: []const u8) Part {
        return .{ .item = .ofBytes(bytes) };
    }

    /// `value`, taken over.
    pub fn ofHandle(value: *ffi.Value) Part {
        return .{ .item = .ofHandle(value), .owned = true };
    }

    fn release(self: Part) void {
        if (self.owned) ffi.v8_Value_Dispose(@ptrCast(@constCast(self.item.data.?)));
    }
};

/// What a source read.
pub const Pair = struct {
    key: ?Part = null,
    value: ?Part = null,

    fn release(self: Pair) void {
        if (self.key) |part| part.release();
        if (self.value) |part| part.release();
    }

    /// The items a step of `kind` gives: a set's entry, which has no key, is its value twice (3.7.12.3).
    fn items(self: *const Pair, kind: Kind) struct { ?*const ffi.ListItem, ?*const ffi.ListItem } {
        const value = if (self.value) |*part| &part.item else null;
        const key = if (self.key) |*part| &part.item else value;
        return switch (kind) {
            .entries => .{ key, value },
            .keys => .{ key, null },
            .values => .{ null, value },
        };
    }
};

/// The iterator objects of the interface `name`, over what `Source` reads.
pub fn IteratorObjects(comptime name: []const u8, comptime parent: ffi.IteratorInterface.Parent, comptime Source: type) type {
    return struct {
        pub const objects = describe(name, parent, next);

        /// A new one of `kind` over `this`, an object of the interface, as the call's result.
        pub fn begin(info: *const FunctionCallbackInfo, kind: Kind) void {
            beginOver(info, &objects, null, kind);
        }

        /// `next` (3.7.10.2 step 5 on: V8 has asked what `this` is).
        pub fn next(info: *const FunctionCallbackInfo) callconv(.c) void {
            const isolate = layout.isolateOf(info);
            const target, const place = stateOf(isolate, info);
            var pair: Pair = .{};
            defer pair.release();
            // A target whose realm ended is an object no more: nothing is left of it.
            const after = if (target) |object|
                Source.read(isolate, object, place.at, place.kind, &pair) catch |err| return interface_binding.throwSpecialOperationError(isolate, err)
            else
                null;
            const at = after orelse {
                if (comptime Source.ends) ffi.v8_FunctionCallbackInfo_EndIterator(info);
                return ffi.v8_FunctionCallbackInfo_SetReturnEnd(info);
            };
            const key, const value = pair.items(place.kind);
            const next_place = (Place{ .at = at, .kind = place.kind }).toNumber();
            // A small integer is written into the field, with no handle of it.
            const small = layout.smallInteger(next_place);
            if (!ffi.v8_FunctionCallbackInfo_SetReturnStep(info, key, value, if (small == null) next_place else -1)) return throwNoString(isolate);
            if (small) |number| layout.setReceiverField(info, layout.iterator_place_field, number);
        }

        /// forEach (3.7.9 step 2.4, 3.7.11.3, 3.7.12.6) of `this`, which `receiver` gives as long as it is an object of the interface:
        /// asked before each call, for the callback can end the object with its realm, as it can change it.
        pub fn forEach(info: *const FunctionCallbackInfo, comptime receiver: anytype) void {
            const isolate = layout.isolateOf(info);
            if (!isCallable(isolate, info)) return;
            var at: u64 = 0;
            while (receiver(info, isolate)) |object| {
                var pair: Pair = .{};
                defer pair.release();
                at = (Source.read(isolate, object, at, .entries, &pair) catch |err| return interface_binding.throwSpecialOperationError(isolate, err)) orelse return;
                const key, const value = pair.items(.entries);
                var made: bool = undefined;
                if (ffi.v8_FunctionCallbackInfo_CallForPair(info, value.?, key.?, &made)) continue;
                if (!made) throwNoString(isolate);
                return;
            }
        }
    };
}

/// The iterator objects of the interface `name`, whose pairs are taken once, when an iterator or a forEach begins (`iterable_snapshot`):
/// an Array of them, each key followed by its value, which is the target and no script's.
pub fn TakenIteratorObjects(comptime name: []const u8) type {
    return struct {
        const objects = describe(name, .iterator, next);
        pub const next = ffi.v8_Iterator_NextOfTaken;

        pub fn begin(info: *const FunctionCallbackInfo, pairs: *ffi.Array, kind: Kind) void {
            beginOver(info, &objects, @ptrCast(pairs), kind);
        }

        pub fn forEach(info: *const FunctionCallbackInfo, pairs: *ffi.Array) void {
            if (isCallable(layout.isolateOf(info), info)) ffi.v8_FunctionCallbackInfo_ForEachTaken(info, pairs);
        }
    };
}

fn describe(comptime name: []const u8, comptime parent: ffi.IteratorInterface.Parent, comptime next: ffi.FunctionCallback) ffi.IteratorInterface {
    const tag = name ++ " Iterator";
    return .{ .next = next, .tag = tag.ptr, .tag_length = tag.len, .parent = parent };
}

fn beginOver(info: *const FunctionCallbackInfo, objects: *const ffi.IteratorInterface, target: ?*const ffi.Value, kind: Kind) void {
    if (!ffi.v8_FunctionCallbackInfo_SetReturnIterator(info, objects, target, (Place{ .kind = kind }).toNumber())) conv.throwError(layout.isolateOf(info), "Failed to create iterator");
}

/// "If IsCallable(callbackFn) is false, throw a TypeError."
fn isCallable(isolate: *Isolate, info: *const FunctionCallbackInfo) bool {
    if (ffi.v8_FunctionCallbackInfo_ArgumentIsCallable(info, 0)) return true;
    conv.throwTypeError(isolate, "forEach: argument 1 is not a function");
    return false;
}

/// V8 made no String of a text: it is longer than one can be.
fn throwNoString(isolate: *Isolate) void {
    conv.throwError(isolate, "A string is too long");
}

const testing = std.testing;

test "a place is a whole number a double has exactly, and comes back as it was" {
    for ([_]u64{ 0, 1, 2, 1 << 29, 1 << 30, (1 << 51) - 1 }) |at| for (std.enums.values(Kind)) |kind| {
        const place: Place = .{ .at = at, .kind = kind };
        try testing.expectEqual(place, Place.of(place.toNumber()));
    };
    try testing.expectEqual(@as(f64, 0), (Place{ .kind = .entries }).toNumber());
}

test "an entry of a set is its value twice, one item, and a map's is two" {
    const value: Part = .byteString("v");
    const set: Pair = .{ .value = value };
    const first, const second = set.items(.entries);
    try testing.expect(first != null and first == second);
    try testing.expectEqual(@as(?*const ffi.ListItem, null), set.items(.values)[0]);
    const map: Pair = .{ .key = .byteString("k"), .value = value };
    try testing.expect(map.items(.entries)[0] != map.items(.entries)[1]);
    try testing.expectEqualStrings("k", @as([*]const u8, @ptrCast(map.items(.keys)[0].?.data.?))[0..1]);
}
