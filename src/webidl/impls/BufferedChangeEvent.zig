//! Implementation for BufferedChangeEvent interface
//!
//! https://w3c.github.io/media-source/#bufferedchangeevent-interface

const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dictionary_event = @import("dom").dictionary_event;
const same_object = @import("dom").same_object;
const BufferedChangeEvent = @import("interfaces").BufferedChangeEvent;
const TimeRanges = @import("interfaces").TimeRanges;

pub const State = BufferedChangeEvent.State;
/// What the event keeps, its construction, its teardown and its trace: its dictionary's members (dom.dictionary_event).
pub const InternalState = dictionary_event.DictionaryEvent(BufferedChangeEvent, dictionaries.BufferedChangeEventInit);
pub const initOwn = InternalState.initOwn;
pub const deinitOwn = InternalState.deinitOwn;

/// A member the dictionary was not given leaves its attribute with no value to
/// return, and its type has no null (w3c/media-source issue 370, open). Here
/// it is a TimeRanges with no ranges in it: nothing was added, or removed, and
/// a listener may read its length. WebKit returns null against the type
/// (BufferedChangeEvent.cpp keeps the RefPtr as given); Blink and Gecko have
/// no such interface. WPT tests neither, naming the issue.
pub fn call_constructor(instance: *runtime.Instance, @"type": runtime.DOMString, eventInitDict: webidl.Opt(dictionaries.BufferedChangeEventInit)) !void {
    var given: dictionaries.BufferedChangeEventInit = if (eventInitDict.was_passed) eventInitDict.value else .{ .base = .{} };
    // Until the event keeps one, by its wrapper, it is this function's.
    var made: [2]?same_object.Link = @splat(null);
    errdefer for (made) |link| if (link) |ranges| ranges.instance.releaseIfUnwrapped(ranges.generation);
    for ([_]*?*runtime.Instance{ &given.addedRanges, &given.removedRanges }, &made) |member, *link| {
        if (member.* != null) continue;
        member.* = try TimeRanges.init(instance.ctx.allocator, instance.ctx);
        link.* = .to(member.*.?);
    }
    try InternalState.construct(instance, @"type", given);
}

pub fn get_addedRanges(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return (try InternalState.get(instance, .addedRanges)) orelse error.InvalidStateError;
}

pub fn get_removedRanges(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return (try InternalState.get(instance, .removedRanges)) orelse error.InvalidStateError;
}
