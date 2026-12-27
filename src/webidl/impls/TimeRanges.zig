//! Implementation for TimeRanges interface
//!
//! HTML 4.8.11.14: ranges that stay as they were when the object was made.

const interfaces = @import("interfaces");
const runtime = @import("runtime");
const std = @import("std");
const Range = @import("html_core").media.time_ranges.Range;

pub const State = interfaces.TimeRanges.State;

/// The ranges, normalized; copied. None without them.
pub const construction_args = .{"ranges"};

pub const InternalState = struct {
    pub const embedded_in_state = true;

    /// OWNED.
    list: []const Range = &.{},
};
const Own = runtime.OwnState(State, InternalState);

pub fn initOwn(instance: *runtime.Instance, _: std.mem.Allocator, comptime Made: type, args: anytype) !void {
    const list: []const Range = if (comptime @hasField(@TypeOf(args), "ranges")) try runtime.allocatorOf(instance).dupe(Range, args.ranges) else &.{};
    Own.createFor(Made, instance).* = .{ .list = list };
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    const own = Own.get(instance) orelse return;
    runtime.allocatorOf(instance).free(own.list);
    Own.remove(instance);
}

pub fn get_length(instance: *runtime.Instance) anyerror!u32 {
    return @intCast((Own.get(instance) orelse return error.InvalidStateError).list.len);
}

pub fn call_start(instance: *runtime.Instance, index: u32) anyerror!f64 {
    return (try rangeAt(instance, index)).start;
}

pub fn call_end(instance: *runtime.Instance, index: u32) anyerror!f64 {
    return (try rangeAt(instance, index)).end;
}

fn rangeAt(instance: *runtime.Instance, index: u32) !Range {
    const list = (Own.get(instance) orelse return error.InvalidStateError).list;
    // "These methods must throw "IndexSizeError" DOMExceptions if called with an index argument greater than or equal to the number of ranges
    // represented by the object."
    if (index >= list.len) return runtime.exception_text.failWith(error.IndexSizeError, "{d} is not the index of one of its {d} ranges.", .{ index, list.len });
    return list[index];
}
