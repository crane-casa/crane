//! The ends of an animation attachment range (Scroll-driven Animations 1, Appendix A) as a style and as a script say them: `animation-range-start` and `animation-range-end`, and
//! `(TimelineRangeOffset or CSSNumericValue or CSSKeywordValue or DOMString)` of Animation and of animate(); and the places that a script gives to keyframes in the same ranges.
const std = @import("std");
const runtime = @import("runtime");
const exception_text = runtime.exception_text;
const css = @import("css");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const keyframes = @import("keyframes.zig");
const model = @import("model.zig");
const times = @import("times.zig");
const typed_om = @import("../style/typed_om.zig");

const Allocator = std.mem.Allocator;
const Longhand = css.properties.Longhand;
const Range = css.keyframe_values.Range;
const RangeOffset = typedefs.TimelineRangeOffsetOrCSSNumericValueOrCSSKeywordValueOrDOMString;

const longhands = [2]Longhand{ .animation_range_start, .animation_range_end };

/// One of the values of `animation-range-start` or `animation-range-end`. OWNED.
pub fn fromStyle(item: ?css.animation_values.Item) model.RangeEnd {
    const given = item orelse return .{};
    if (given != .range) return .{};
    given.range.offset.ref();
    return .{ .name = given.range.name, .offset = given.range.offset };
}

/// Web Animations 2 KeyframeAnimationOptions rangeStart / rangeEnd, `index` 0 and 1:
/// A DOMString is parsed as a value of the property (`normal |
/// <timeline-range-name> <length-percentage>? | <length-percentage>`), a
/// CSSKeywordValue other than "normal" throws a TypeError, a CSSNumericValue is an
/// offset with no range name, and a TimelineRangeOffset names a range (a
/// <timeline-range-name>; `none` is none) and an offset. Every offset must be
/// computationally independent: units of a font, which nothing resolves for a
/// script-set range, throw a TypeError, and so do those of the viewport
/// (csswg-drafts#13853; web-animations/interfaces/Animation/
/// animation-range-invalid.html and scroll-animations/view-timelines/
/// view-timeline-range.html: Firefox 162 and Safari 27.3, and Chrome 160 not
/// yet). OWNED.
pub fn fromScript(allocator: Allocator, value: RangeOffset, index: u1) !model.RangeEnd {
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(allocator);
    switch (value) {
        .csskeyword_value => |instance| {
            const keyword = try interfaces.CSSKeywordValue.get_value(instance);
            defer instance.ctx.allocator.free(keyword);
            if (!std.mem.eql(u8, keyword, "normal")) return notARange();
            return .{};
        },
        .cssnumeric_value => |instance| {
            const serialized = try typed_om.serializeNumeric(instance);
            defer instance.ctx.allocator.free(serialized);
            return parsed(allocator, serialized, index, true);
        },
        // TimelineRangeOffset: rangeName (CSSOMString?), offset
        // (CSSNumericValue) - any other object, a platform object of
        // another interface included (WebIDL 3.2.25 step 11).
        .timeline_range_offset => |offset| {
            if (offset.rangeName.getOrDefault(null)) |name| {
                if (rangeNamed(name.asSlice()) == null) return notARange();
                try text.appendSlice(allocator, name.asSlice());
            }
            const instance = offset.offset orelse return if (text.items.len == 0) .{} else parsed(allocator, text.items, index, false);
            const serialized = try typed_om.serializeNumeric(instance);
            defer instance.ctx.allocator.free(serialized);
            if (text.items.len != 0) try text.append(allocator, ' ');
            try text.appendSlice(allocator, serialized);
            return parsed(allocator, text.items, index, true);
        },
        // The DOMString arm (ToString of anything else).
        .domstring => |string| return parsed(allocator, string.asSlice(), index, false),
    }
}

fn notARange() error{TypeError} {
    return exception_text.fail(error.TypeError, "A range is 'normal', the name of a range of the timeline, a length or a percentage in it, or both.");
}

/// Scroll Animations 1 <timeline-range-name>.
fn rangeNamed(name: []const u8) ?Range {
    return for (std.enums.values(Range)) |range| {
        if (std.mem.eql(u8, name, range.name())) break range;
    } else null;
}

/// `text` as one value of the property (`offset_only`: a <length-percentage>, with any
/// range name already checked) whose offset is computationally independent; else a
/// TypeError.
fn parsed(allocator: Allocator, text: []const u8, index: u1, offset_only: bool) !model.RangeEnd {
    var tokenizer = css.tokenizer.Tokenizer.init(text);
    var items: usize = 0;
    while (true) {
        const token = tokenizer.next();
        switch (token.token_type) {
            .eof => break,
            // One value, not a list.
            .comma => return notARange(),
            .whitespace => continue,
            .ident => if (offset_only and items == 0 and std.ascii.eqlIgnoreCase(token.value, "normal")) return notARange(),
            .dimension => if (isRelative(token)) return exception_text.fail(error.TypeError, "A range that a script gives has no unit of a font or of the window."),
            else => {},
        }
        items += 1;
    }
    var block = css.declarations.DeclarationBlock.init(allocator);
    defer block.deinit();
    if (!try block.setProperty(.{ .allocator = allocator }, longhands[index].name(), text, "")) return notARange();
    const entry = block.entries.items[0];
    if (entry != .typed or entry.typed.value != .value) return notARange();
    return switch (entry.typed.value.value) {
        .keyword => .{},
        .animation_list => |list| computed: {
            const item = list.items.items[0];
            if (item != .range) return notARange();
            // (No unit of a font, so nothing of an element is asked for.)
            break :computed .{ .name = item.range.name, .offset = try item.range.offset.compute(allocator, .{}) };
        },
        else => notARange(),
    };
}

/// Whether `token` is a length of so many of something else.
pub fn isRelative(token: css.tokenizer.Token) bool {
    const unit = css.math_values.Unit.parse(token.unit orelse return false) orelse return false;
    return unit.base() == .length and switch (unit) {
        .px, .cm, .mm, .q, .in, .pt, .pc => false,
        else => true,
    };
}

/// "The returned value is either a TimelineRangeOffset or the DOMString "normal"."
pub fn toScript(realm: runtime.Context, end: model.RangeEnd) !RangeOffset {
    const offset = end.offset orelse return .{ .domstring = runtime.DOMString.initInterned("normal") };
    return .{ .timeline_range_offset = .{
        .rangeName = .passed(if (end.name) |name| runtime.DOMString.initInterned(name.name()) else null),
        .offset = try typed_om.reifyNumber(realm, offset),
    } };
}

/// The place of a keyframe.
pub const Place = struct {
    offset: ?f64 = null,
    range: ?keyframes.RangePlace = null,
};

fn notAPlace() error{TypeError} {
    return exception_text.fail(error.TypeError, "The offset of a keyframe is a number from 0 to 1, a percentage, or a percentage in a named range of the timeline ('entry 50%').");
}

/// Web Animations 2 4.10.2: a keyframe's `offset`, `given` a (double or CSSNumericValue or TimelineRangeOffset or DOMString).
pub fn placeFromScript(allocator: Allocator, given: anytype) error{ TypeError, OutOfMemory }!Place {
    switch (given) {
        .double => |offset| return .{ .offset = offset },
        .cssnumeric_value => |number| return .{ .offset = try percentageOf(number) / 100 },
        .timeline_range_offset => |offset| {
            const name = offset.rangeName.getOrDefault(null);
            const number = offset.offset orelse return if (name == null) .{} else notAPlace();
            const percentage = try percentageOf(number);
            const named = name orelse return .{ .offset = percentage / 100 };
            return .{ .range = .{ .name = rangeNamed(named.asSlice()) orelse return notAPlace(), .percentage = percentage } };
        },
        .domstring => |string| return (try placeFromText(allocator, string.asSlice())) orelse notAPlace(),
    }
}

fn percentageOf(number: *runtime.Instance) error{ TypeError, OutOfMemory }!f64 {
    const time = times.fromScript(.{ .cssnumeric_value = number }, true) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else notAPlace();
    return time.?;
}

/// `<keyframe-selector>`, and a number as a script would give it.
fn placeFromText(allocator: Allocator, text: []const u8) Allocator.Error!?Place {
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    var stream: css.properties.Stream = .init(text);
    const first = stream.peek();
    if (first.token_type == .ident) {
        if (css.tokenizer.nameEql(first.value, "from") or css.tokenizer.nameEql(first.value, "to")) {
            _ = stream.next();
            return if (stream.atEnd()) .{ .offset = if (css.tokenizer.nameEql(first.value, "from")) 0 else 1 } else null;
        }
        const name = Range.parse(first) orelse return null;
        _ = stream.next();
        const percentage = (try numberIn(arena.allocator(), &stream, .percentage)) orelse return null;
        return .{ .range = .{ .name = name, .percentage = percentage.value } };
    }
    const number = (try numberIn(arena.allocator(), &stream, .number_percentage)) orelse return null;
    return .{ .offset = if (number.unit == .percent) number.value / 100 else number.value };
}

/// The number or the percentage that is the rest of `stream`, a calculation too.
fn numberIn(allocator: Allocator, stream: *css.properties.Stream, kind: @FieldType(css.math_values.Grammar, "kind")) Allocator.Error!?css.math_values.Numeric {
    const number = (try css.numeric_values.Number.consume(.{ .allocator = allocator }, stream, .{ .kind = kind }, false)) orelse return null;
    if (!stream.atEnd()) return null;
    const known = (try number.compute(allocator, .{})).known() orelse return null;
    return known;
}

test "a keyframe's place is a number, a percentage, or one of a named range" {
    const allocator = std.testing.allocator;
    for ([_]struct { []const u8, ?f64 }{ .{ "0.5", 0.5 }, .{ "50%", 0.5 }, .{ "calc(20% + 30%)", 0.5 }, .{ " 25% ", 0.25 }, .{ "from", 0 }, .{ "to", 1 }, .{ "-1", -1 }, .{ "0.5 more", null }, .{ "3px", null }, .{ "here 0%", null }, .{ "entry 3px", null }, .{ "entry", null }, .{ "", null } }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        const place = try placeFromText(allocator, row[0]);
        try std.testing.expectEqual(row[1] != null, place != null);
        if (place) |found| try std.testing.expectEqual(row[1], found.offset);
    }
    const named = (try placeFromText(allocator, "exit-crossing 110%")).?;
    try std.testing.expectEqual(Range.exit_crossing, named.range.?.name);
    try std.testing.expectEqual(110, named.range.?.percentage);
    try std.testing.expectEqual(null, named.offset);
}
