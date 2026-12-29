//! A time as a script has it (Web Animations 2, `CSSNumberish`): milliseconds, and on a timeline with an end - a scroll or a view progress timeline - a percentage of it.
const runtime = @import("runtime");
const exception_text = runtime.exception_text;
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const typed_om = @import("../style/typed_om.zig");

/// "When associated with a progress-based timeline, ... must be returned as a CSSNumericValue with percent units. Otherwise ... as a double value, representing the time in units
/// of milliseconds."
pub fn toScript(realm: runtime.Context, time: ?f64, is_percentage: bool) !?typedefs.CSSNumberish {
    const value = time orelse return null;
    return if (is_percentage) .{ .cssnumeric_value = try interfaces.CSSUnitValue.call_constructor(realm, value, "percent") } else .{ .double = value };
}

/// Web Animations 2 2.3.4, "validate a CSSNumberish time".
pub fn fromScript(value: ?typedefs.CSSNumberish, is_percentage: bool) !?f64 {
    const given = value orelse return null;
    switch (given) {
        .double => |time| return if (is_percentage) needsPercentage() else time,
        .cssnumeric_value => |number| {
            const kind = try interfaces.CSSNumericValue.call_type(number);
            const others = (kind.length orelse 0) != 0 or (kind.angle orelse 0) != 0 or (kind.frequency orelse 0) != 0 or (kind.resolution orelse 0) != 0 or (kind.flex orelse 0) != 0;
            const percent = kind.percent orelse 0;
            const time = kind.time orelse 0;
            if (is_percentage) {
                if (others or percent != 1 or time != 0) return needsPercentage();
                return try in(number, "percent");
            }
            if (others or percent != 0 or time != 1) return exception_text.fail(error.TypeError, "The time of an animation that no scrolling drives is a number, or a CSSNumericValue of a unit of time.");
            return try in(number, "ms");
        },
    }
}

fn needsPercentage() error{TypeError} {
    return exception_text.fail(error.TypeError, "The time of an animation that the scrolling drives is a percentage: CSS.percent(50).");
}

/// `number` in `unit`, which its type allows.
pub fn in(number: *runtime.Instance, unit: []const u8) !f64 {
    const converted = try typed_om.numericTo(number, unit);
    defer converted.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(converted));
    return interfaces.CSSUnitValue.get_value(converted);
}
