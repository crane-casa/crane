//! Implementation for PushEvent interface
//!
//! https://w3c.github.io/push-api/#pushevent-interface

const runtime = @import("runtime");
const engine = @import("engine");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const interfaces = @import("interfaces");
const dictionary_event = @import("dom").dictionary_event;
const PushEvent = @import("interfaces").PushEvent;

pub const State = PushEvent.State;
/// What the attributes are initialized to: the data as the object that reads it.
const Members = struct { base: dictionaries.ExtendableEventInit, data: ?*runtime.Instance = null, notification: ?*runtime.Instance };
pub const InternalState = dictionary_event.DictionaryEvent(PushEvent, Members);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// The event constructing steps, extended (Push API 10.2).
pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.PushEventInit)) !void {
    const given: dictionaries.PushEventInit = if (eventInitDict.was_passed) eventInitDict.value else .{ .base = .{ .base = .{} } };
    var made: dictionary_event.MadeObjects(1) = .{};
    errdefer made.release();
    var members: Members = .{ .base = given.base, .notification = given.notification };
    // 1. No data member: the attribute is null.
    if (given.data) |data| members.data = made.add(try messageData(instance.ctx, data));
    try InternalState.construct(instance, @"type", members);
}

/// Steps 2-3: a new PushMessageData whose bytes are "extract a byte sequence" of `data` - a copy of a BufferSource's contents, or
/// the UTF-8 of a string.
fn messageData(ctx: runtime.Context, data: @import("typedefs").PushMessageDataInit) !*runtime.Instance {
    const bytes = switch (data) {
        .usvstring => |text| try ctx.allocator.dupe(u8, text),
        .buffer_source => |source| if (source.jsValue(runtime.JSValue)) |value|
            (try engine.getCopyOfBufferSourceBytes(ctx, value, ctx.allocator)) orelse return error.TypeError
        else
            try ctx.allocator.dupe(u8, try source.asBytes()),
    };
    errdefer ctx.allocator.free(bytes);
    return interfaces.PushMessageData.initWith(ctx.allocator, ctx, .{ .bytes = bytes });
}

pub fn get_data(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return InternalState.get(instance, .data);
}

pub fn get_notification(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return InternalState.get(instance, .notification);
}
