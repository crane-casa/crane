//! A young collection at each allocation of a call, one after the other (GitHub #1632).
//!
//! V8 collects where something is allocated. A call that has an object by a handle that keeps nothing - a wrapper by its
//! slot or its record, weak on purpose (docs/lessons/architecture-a-borrowed-wrapper-is-droppable-read-it-before-the-
//! next-allocation.md) - is wrong when a collection begins between the handle and its reading, and at no other time: in
//! one call of thousands on a page, in none of a test's. So a realm is given
//!
//! - `leave(room)`: its agent's young generation has `room` bytes left, and whatever allocates past them collects;
//! - `collections()`: the number of the agent's last collection;
//! - `everyAllocation({ make, call, right, before, least })`: `call(made)` with 0 bytes left, with 8, with 16, until
//!   there is room for all that it allocates. No object is smaller than 12 bytes, so a collection has come at every one
//!   of its allocations by then. `made` is what `make(room)` answered, a new one each time, and `right(made, got, room)`
//!   says whether the call's answer is what it should be: what an emptied handle gives is most often a wrong value, not
//!   an end. `before(made)` runs with the bytes counted already. "ok" when nothing was wrong and at least `least`
//!   collections came inside the calls (`everyAllocation.came`), which says that there was something to look at;
//! - `collectAt(place, full)`: the agent collects at the `place`th place from here on where the adapter asks V8 for memory
//!   (engines/v8/collects.h) - everything, or its young generation - and with 0 at none; it answers how many places were
//!   left to the one that it was told before. `everyPlace({ make, call, right, before, least, full })` goes through the
//!   places of a call with it as `everyAllocation` does through its bytes: with a full collection at each, or with a
//!   young one for `full` false. V8 makes a full one there, too, while it marks, but at no place that a test could
//!   choose. "ok" when nothing was wrong and the call has at least `least` places (`everyPlace.came`);
//! - `markAt(place)`: as `collectAt`, and V8 begins to mark for a full collection there, beside the page's script: every step from the place on
//!   is one of an agent that marks. `everyPlace({ ..., marks: true })` goes through the places so, and `right` is asked while V8 marks;
//! - `wrapForPage(node)`: the node's wrapper in the page's world is made, and nothing holds it. `isWrappedForPage(node)`;
//! - `isHeldOf(object, node)`: whether `object` is a held object (engines/v8/held_objects.zig) of that very node.
//!
//! A helper, not a test file: the suite's root takes `*_test.zig` only.

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");

const Info = ffi.FunctionCallbackInfo;

const harness =
    \\globalThis.everyAllocation = ({ make, call, right, before = null, least }) => {
    \\  let came = 0, quiet = 0, room = 0;
    \\  const wrong = [];
    \\  for (; quiet < 16 && room < 1 << 17; room += 8) {
    \\    const made = make(room);
    \\    if (!leave(room)) return 'the young generation cannot be left with ' + room + ' bytes';
    \\    if (before) before(made);
    \\    const last = collections(), got = call(made);
    \\    if (collections() === last) quiet++; else { came++; quiet = 0; }
    \\    try {
    \\      if (!right(made, got, room)) wrong.push(room + ' (' + String(got) + ')');
    \\    } catch (error) {
    \\      wrong.push(room + ' (' + String(error) + ')');
    \\    }
    \\  }
    \\  everyAllocation.came = came;
    \\  if (quiet < 16) return 'no end after ' + came + ' collections';
    \\  if (wrong.length) return 'with ' + came + ' collections, wrong with these bytes left: ' + wrong.join(', ');
    \\  return came < least ? 'only ' + came + ' collections' : 'ok';
    \\};
    \\globalThis.everyPlace = ({ make, call, right, before = null, least, full = true, marks = false }) => {
    \\  const wrong = [];
    \\  for (let place = 1; place < 1 << 12; place++) {
    \\    const made = make(place);
    \\    if (before) before(made);
    \\    if (marks) markAt(place); else collectAt(place, full);
    \\    const got = call(made), left = collectAt(0, false);
    \\    try {
    \\      if (!right(made, got, place)) wrong.push(place + ' (' + String(got) + ')');
    \\    } catch (error) {
    \\      wrong.push(place + ' (' + String(error) + ')');
    \\    }
    \\    if (left === 0) continue;
    \\    everyPlace.came = place - 1;
    \\    if (wrong.length) return 'of ' + (place - 1) + ' places, wrong with a collection at these: ' + wrong.join(', ');
    \\    return place - 1 < least ? 'only ' + (place - 1) + ' places' : 'ok';
    \\  }
    \\  return 'no end';
    \\};
    \\'ok'
;

/// Give `realm`, a page's or a world's, what the head comment says.
pub fn install(realm: runtime.Context) !void {
    var natives: Natives = .{};
    try engine.runInRealm(realm, Natives.run, &natives);
    if (natives.failed) |err| return err;
    try fixture.ok(realm, harness);
}

const Natives = struct {
    failed: ?anyerror = null,

    fn run(data: ?*anyopaque) void {
        const self: *Natives = @ptrCast(@alignCast(data.?));
        inline for (.{
            .{ "leave", leave },
            .{ "collections", collections },
            .{ "collectAt", collectAt },
            .{ "markAt", markAt },
            .{ "wrapForPage", wrapForPage },
            .{ "isWrappedForPage", isWrappedForPage },
            .{ "isHeldOf", isHeldOf },
        }) |native| setNative(native[0], native[1]) catch |err| {
            self.failed = err;
        };
    }

    fn setNative(name: []const u8, callback: ffi.FunctionCallback) !void {
        const isolate = ffi.v8_Isolate_GetCurrent() orelse return error.NoIsolate;
        const context = ffi.v8_Isolate_GetCurrentContext(isolate) orelse return error.NoContext;
        defer ffi.v8_Context_Dispose(context);
        const template = ffi.v8_FunctionTemplate_New(isolate, callback, null) orelse return error.TemplateFailed;
        defer ffi.v8_FunctionTemplate_Dispose(template);
        const function = ffi.v8_FunctionTemplate_GetFunction(template, context) orelse return error.FunctionFailed;
        defer ffi.v8_Function_Dispose(function);
        const global = ffi.v8_Context_Global(context) orelse return error.NoGlobal;
        defer ffi.v8_Object_Dispose(global);
        const key = ffi.v8_String_NewFromUtf8(isolate, name.ptr, @intCast(name.len)) orelse return error.StringFailed;
        defer ffi.v8_String_Dispose(key);
        if (!ffi.v8_Object_Set(global, context, @ptrCast(key), @ptrCast(function))) return error.SetFailed;
    }
};

fn leave(info: *const Info) callconv(.c) void {
    var room: i32 = -1;
    const counted = ffi.v8_FunctionCallbackInfo_DebugArgumentInt32(info, 0, &room) and room >= 0;
    Info.v8_FunctionCallbackInfo_SetReturnValueBool(info, counted and ffi.v8_test_Isolate_LeaveYoung(info.getIsolate(), @intCast(room)));
}

fn collections(info: *const Info) callconv(.c) void {
    v8.v8_layout.returnInteger(info, ffi.v8_Isolate_CollectionSerial(info.getIsolate()));
}

fn collectAt(info: *const Info) callconv(.c) void {
    var place: i32 = 0;
    _ = ffi.v8_FunctionCallbackInfo_DebugArgumentInt32(info, 0, &place);
    const isolate = info.getIsolate();
    const full = info.get(1);
    defer ffi.v8_Global_Dispose(full);
    v8.v8_layout.returnInteger(info, ffi.v8_test_Isolate_CollectAt(isolate, @intCast(place), ffi.v8_Value_BooleanValue(full, isolate)));
}

fn markAt(info: *const Info) callconv(.c) void {
    var place: i32 = 0;
    _ = ffi.v8_FunctionCallbackInfo_DebugArgumentInt32(info, 0, &place);
    v8.v8_layout.returnInteger(info, ffi.v8_test_Isolate_MarkAt(info.getIsolate(), @intCast(place)));
}

fn wrapForPage(info: *const Info) callconv(.c) void {
    const node = platformObject(info, 0) orelse return;
    const wrapper = v8.conversions.instanceToV8InWorld(info.getIsolate(), node, engine.main_world) catch return;
    // An undefined is the conversion's own.
    if (ffi.v8_Value_IsUndefined(wrapper)) ffi.v8_Global_Dispose(wrapper);
}

fn isWrappedForPage(info: *const Info) callconv(.c) void {
    const node = platformObject(info, 0) orelse return;
    Info.v8_FunctionCallbackInfo_SetReturnValueBool(info, v8.node_wrappers.wrapperOfInstance(node) != null);
}

fn isHeldOf(info: *const Info) callconv(.c) void {
    const node = platformObject(info, 1) orelse return;
    const object = info.get(0);
    defer ffi.v8_Global_Dispose(object);
    const of = if (ffi.v8_Value_IsObject(object)) ffi.v8_Object_HeldInstance(info.getIsolate(), @ptrCast(object)) else null;
    Info.v8_FunctionCallbackInfo_SetReturnValueBool(info, of == @as(?*anyopaque, @ptrCast(node)));
}

/// Argument `index` as the platform object it is.
fn platformObject(info: *const Info, index: c_int) ?*runtime.Instance {
    const realm = v8.context_manager.currentRealm(info.getIsolate()) orelse return null;
    const value = info.get(index);
    defer ffi.v8_Global_Dispose(value);
    return engine.convertToPlatformObject(realm, runtime.JSValue.fromHandle(@ptrCast(value)));
}
