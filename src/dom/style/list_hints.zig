//! HTML 15.3.7's presentational hints of lists that are algorithms and not rules: an li's `value` for `counter-set`, an ol's `start` and
//! `reversed` for `counter-reset`. One declaration on the element's style state, as font_hints.zig keeps the font element's.

const std = @import("std");
const css = @import("css");
const ElementStyle = @import("element_style.zig").ElementStyle;
const Hint = @import("element_style.zig").Hint;
const reflection = @import("../reflection.zig");

const Allocator = std.mem.Allocator;
const DeclarationBlock = css.declarations.DeclarationBlock;

/// The attributes of an li or an ol that a hint reads, as the style engine's attribute scan finds them (borrowed for the resolve).
pub const Attributes = struct {
    value: ?[]const u8 = null,
    start: ?[]const u8 = null,
    reversed: bool = false,

    /// Note the no-namespace attribute `name` = `value` if it is one of them.
    pub fn take(self: *Attributes, name: []const u8, value: []const u8) void {
        if (std.mem.eql(u8, name, "value")) {
            self.value = value;
        } else if (std.mem.eql(u8, name, "start")) {
            self.start = value;
        } else if (std.mem.eql(u8, name, "reversed")) {
            self.reversed = true;
        }
    }

    pub fn any(self: Attributes) bool {
        return self.value != null or self.start != null or self.reversed;
    }

    const Said = struct { property: []const u8, text: []const u8 };

    /// The hint of the element `local`, its text in `room`; null for none.
    fn says(self: Attributes, local: []const u8, room: *[64]u8) ?Said {
        if (std.mem.eql(u8, local, "li")) {
            const value = integer(self.value) orelse return null;
            return .{ .property = "counter-set", .text = std.fmt.bufPrint(room, "list-item {d}", .{value}) catch return null };
        }
        // Steps 1 and 2.
        const value = integer(self.start);
        // Step 3.
        if (self.reversed) return .{
            .property = "counter-reset",
            .text = if (value) |start| std.fmt.bufPrint(room, "reversed(list-item) {d}", .{start +| 1}) catch return null else "reversed(list-item)",
        };
        // Step 4.
        return .{ .property = "counter-reset", .text = std.fmt.bufPrint(room, "list-item {d}", .{(value orelse return null) -| 1}) catch return null };
    }
};

/// The rules for parsing integers, for a counter's value: one that a counter cannot have is an error (Blink's ParseHTMLInteger, Gecko's
/// nsAttrValue::ParseIntValue).
fn integer(input: ?[]const u8) ?i32 {
    return std.math.cast(i32, reflection.parseInteger(input orelse return null) orelse return null);
}

/// One element's hint: what it says, and the declaration. No DOM or realm back link.
pub const ListHint = struct {
    /// The slot's header (element_style.Hint).
    header: Hint = .{ .kind = .list },
    allocator: Allocator,
    property: []const u8,
    text: []u8,
    block: DeclarationBlock,

    pub fn destroy(self: *ListHint) void {
        self.block.deinit();
        self.allocator.free(self.text);
        self.allocator.destroy(self);
    }
};

/// The presentational hint of the HTML element `local`, an li or an ol, with `attributes`, cached on `state` and rebuilt only when it says
/// something else; null when they give none (the cache is dropped then).
pub fn listHint(state: *ElementStyle, local: []const u8, attributes: Attributes) Allocator.Error!?*const DeclarationBlock {
    var room: [64]u8 = undefined;
    const said = attributes.says(local, &room) orelse {
        state.dropListHint();
        return null;
    };
    if (state.listHint()) |old| if (std.mem.eql(u8, old.property, said.property) and std.mem.eql(u8, old.text, said.text)) return &old.block;
    const allocator = state.allocator;
    const hint = try allocator.create(ListHint);
    errdefer allocator.destroy(hint);
    const text = try allocator.dupe(u8, said.text);
    errdefer allocator.free(text);
    hint.* = .{ .allocator = allocator, .property = said.property, .text = text, .block = .init(allocator) };
    errdefer hint.block.deinit();
    _ = try hint.block.setProperty(.{ .allocator = allocator }, said.property, text, "");
    state.setHint(&hint.header);
    return &hint.block;
}

test "what the attributes of a list and of its items say" {
    const testing = std.testing;
    var room: [64]u8 = undefined;
    for ([_]struct { []const u8, Attributes, ?[]const u8 }{
        .{ "li", .{ .value = " +7x" }, "counter-set: list-item 7" },
        .{ "li", .{ .value = "-3" }, "counter-set: list-item -3" },
        .{ "li", .{ .value = "x" }, null },
        .{ "li", .{ .value = "99999999999" }, null },
        .{ "li", .{ .start = "3", .reversed = true }, null },
        .{ "ol", .{}, null },
        .{ "ol", .{ .start = "5" }, "counter-reset: list-item 4" },
        .{ "ol", .{ .start = "-2147483648" }, "counter-reset: list-item -2147483648" },
        .{ "ol", .{ .start = "" }, null },
        .{ "ol", .{ .start = "x", .reversed = true }, "counter-reset: reversed(list-item)" },
        .{ "ol", .{ .start = "5", .reversed = true, .value = "9" }, "counter-reset: reversed(list-item) 6" },
    }) |case| {
        const said = case[1].says(case[0], &room) orelse {
            try testing.expectEqual(@as(?[]const u8, null), case[2]);
            continue;
        };
        const whole = try std.fmt.allocPrint(testing.allocator, "{s}: {s}", .{ said.property, said.text });
        defer testing.allocator.free(whole);
        try testing.expectEqualStrings(case[2] orelse return error.TestUnexpectedResult, whole);
    }
}
