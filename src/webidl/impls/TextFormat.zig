//! Implementation for TextFormat interface
//!
//! https://w3c.github.io/edit-context/#textformat

const std = @import("std");
const runtime = @import("runtime");
const dictionaries = @import("dictionaries");
const enums = @import("enums");
const webidl = @import("webidl");
const TextFormat = @import("interfaces").TextFormat;

pub const State = TextFormat.State;
pub const InternalState = struct {
    pub const embedded_in_state = true;
    rangeStart: u32 = 0,
    rangeEnd: u32 = 0,
    underlineStyle: enums.UnderlineStyle = ._none_,
    underlineThickness: enums.UnderlineThickness = ._none_,
};
const Own = runtime.OwnState(State, InternalState);

pub fn initOwn(instance: *runtime.Instance, _: std.mem.Allocator, comptime Made: type, _: anytype) !void {
    Own.createFor(Made, instance).* = .{};
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    Own.remove(instance);
}

/// Each attribute is initialized to the member of its name, or to that member's default.
pub fn call_constructor(instance: *runtime.Instance, options: webidl.Opt(dictionaries.TextFormatInit)) !void {
    if (!options.was_passed) return;
    const own = try ownOf(instance);
    inline for (.{ "rangeStart", "rangeEnd", "underlineStyle", "underlineThickness" }) |name| {
        if (@field(options.value, name)) |given| @field(own, name) = given;
    }
}

fn ownOf(instance: *runtime.Instance) error{InvalidStateError}!*InternalState {
    return Own.get(instance) orelse error.InvalidStateError;
}

pub fn get_rangeStart(instance: *runtime.Instance) anyerror!u32 {
    return (try ownOf(instance)).rangeStart;
}

pub fn get_rangeEnd(instance: *runtime.Instance) anyerror!u32 {
    return (try ownOf(instance)).rangeEnd;
}

pub fn get_underlineStyle(instance: *runtime.Instance) anyerror!enums.UnderlineStyle {
    return (try ownOf(instance)).underlineStyle;
}

pub fn get_underlineThickness(instance: *runtime.Instance) anyerror!enums.UnderlineThickness {
    return (try ownOf(instance)).underlineThickness;
}
