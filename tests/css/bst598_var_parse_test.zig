//! A declaration whose value has var() in it is substituted and parsed once for the custom properties that it was given, however many
//! elements it matches: the next element whose custom properties are the same texts takes what came out (css/pending_values.zig `Kept`).
//! Held here: how often each is parsed, and that what an element takes is what the text itself, written in the rule, comes out as.
const std = @import("std");
const css = @import("css");
const testing = std.testing;
const cascade_mod = css.cascade;
const ComputedStyle = css.computed_style.ComputedStyle;
const DeclarationBlock = css.declarations.DeclarationBlock;
const Longhand = css.properties.Longhand;
const Pending = css.pending_values.Pending;

fn styled(parent: ?*const ComputedStyle, block: *const DeclarationBlock) !*ComputedStyle {
    return cascade_mod.cascade(.{ .allocator = testing.allocator, .parent = parent, .is_root = parent == null }, &.{.{ .block = block, .source = .{ .origin = .author } }});
}

const Owned = struct {
    block: DeclarationBlock,
    style: *ComputedStyle,

    fn init(self: *Owned, parent: ?*const ComputedStyle, text: []const u8) !void {
        self.block = try DeclarationBlock.parse(.{ .allocator = testing.allocator }, text);
        errdefer self.block.deinit();
        self.style = try styled(parent, &self.block);
    }

    fn deinit(self: *Owned) void {
        self.style.destroy();
        self.block.deinit();
    }
};

/// The value with var() in it that the first declaration of `block` has.
fn pendingOf(block: *const DeclarationBlock) *Pending {
    return switch (block.entries.items[0]) {
        .typed => |typed| typed.value.value.pending,
        .custom => |custom| custom.value.pending,
        .unparsed => unreachable,
    };
}

/// How often it was substituted and parsed.
fn times(pending: *const Pending) !u32 {
    if (comptime !@hasField(Pending, "times")) return error.EveryElementParses;
    return pending.times;
}

test "bst598 var parse: a declaration with var() is parsed once for the texts that it is given, and comes out as they say" {
    if (@import("builtin").mode != .debug) return error.SkipZigTest;
    var light: Owned = undefined;
    try light.init(null, "--fg: rgb(1, 2, 3); --gap: 8px; --line: 1px solid var(--fg); --bad: 3px; --pair: 1px 2px; font-size: 20px");
    defer light.deinit();
    var dark: Owned = undefined;
    try dark.init(null, "--fg: rgb(9, 8, 7); --gap: 4px; --line: 2px dotted var(--fg); --bad: 5px; --none: red; font-size: 20px");
    defer dark.deinit();
    const Case = struct {
        /// The declaration, and what stands for it below each parent.
        text: []const u8,
        below_light: []const u8,
        below_dark: []const u8,
        longhands: []const Longhand,
    };
    for ([_]Case{
        .{ .text = "color: var(--fg)", .below_light = "color: rgb(1, 2, 3)", .below_dark = "color: rgb(9, 8, 7)", .longhands = &.{.color} },
        .{ .text = "color: VAR( --fg )", .below_light = "color: rgb(1, 2, 3)", .below_dark = "color: rgb(9, 8, 7)", .longhands = &.{.color} },
        .{ .text = "margin: var(--gap)", .below_light = "margin: 8px", .below_dark = "margin: 4px", .longhands = &.{ .margin_top, .margin_right, .margin_bottom, .margin_left } },
        .{ .text = "border: var(--line)", .below_light = "border: 1px solid rgb(1, 2, 3)", .below_dark = "border: 2px dotted rgb(9, 8, 7)", .longhands = &.{ .border_top_width, .border_left_style, .border_bottom_color } },
        .{ .text = "padding: calc(var(--gap) / 2) var(--gap)", .below_light = "padding: 4px 8px", .below_dark = "padding: 2px 4px", .longhands = &.{ .padding_top, .padding_left } },
        .{ .text = "margin: var(--pair, 1em var(--gap))", .below_light = "margin: 1px 2px", .below_dark = "margin: 1em 4px", .longhands = &.{ .margin_top, .margin_left } },
        // A text that the property's grammar has no place for, and a name that nobody has: as if there were no declaration.
        .{ .text = "color: var(--bad)", .below_light = "", .below_dark = "", .longhands = &.{.color} },
        .{ .text = "color: var(--none)", .below_light = "", .below_dark = "color: red", .longhands = &.{.color} },
        // A keyword for every property.
        .{ .text = "font-size: var(--nobody, inherit)", .below_light = "font-size: inherit", .below_dark = "font-size: inherit", .longhands = &.{.font_size} },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case.text});
        var block = try DeclarationBlock.parse(.{ .allocator = testing.allocator }, case.text);
        defer block.deinit();
        const pending = pendingOf(&block);
        for ([_]struct { *const Owned, []const u8, u32 }{
            .{ &light, case.below_light, 1 },
            .{ &light, case.below_light, 1 },
            .{ &light, case.below_light, 1 },
            .{ &dark, case.below_dark, 2 },
            .{ &dark, case.below_dark, 2 },
            .{ &light, case.below_light, 3 },
        }) |turn| {
            const style = try styled(turn[0].style, &block);
            defer style.destroy();
            var literal: Owned = undefined;
            try literal.init(turn[0].style, turn[1]);
            defer literal.deinit();
            for (case.longhands) |l| {
                if (!style.get(l).eql(literal.style.get(l))) {
                    std.debug.print("{s} is another below {s}\n", .{ @tagName(l), turn[1] });
                    return error.AnotherValue;
                }
            }
            // Where both parents give it the same, the text of the one stands for the other's.
            if (std.mem.indexOf(u8, case.text, "--nobody") == null) try testing.expectEqual(turn[2], try times(pending)) else try testing.expectEqual(@as(u32, 1), try times(pending));
        }
    }
}

test "bst598 var parse: a custom property that is var() alone has the text that it names, and one made of others has one text for the same ones" {
    if (@import("builtin").mode != .debug) return error.SkipZigTest;
    var parent: Owned = undefined;
    try parent.init(null, "--i: 3px; --word: a  b");
    defer parent.deinit();
    var block = try DeclarationBlock.parse(.{ .allocator = testing.allocator }, "--d: calc(var(--i) * 2); --e: var(--d); --f: var(--word); --g: var(--nobody, var(--f))");
    defer block.deinit();
    const first = try styled(parent.style, &block);
    defer first.destroy();
    const second = try styled(parent.style, &block);
    defer second.destroy();
    for ([_][2][]const u8{ .{ "--d", "calc(3px * 2)" }, .{ "--e", "calc(3px * 2)" }, .{ "--f", "a  b" }, .{ "--g", "a  b" } }) |case| for ([_]*const ComputedStyle{ first, second }) |style| {
        try testing.expectEqualStrings(case[1], style.customValue(case[0]).?.bytes);
    };
    try testing.expectEqual(@as(u32, 1), try times(pendingOf(&block)));
    try testing.expectEqual(first.customValue("--d").?, first.customValue("--e").?);
    try testing.expectEqual(parent.style.customValue("--word").?, first.customValue("--f").?);
    try testing.expectEqual(first.customValue("--d").?, second.customValue("--d").?);
}

test "bst598 var parse: what asks for more than custom properties, what every thread reads, and what goes round in a circle is kept by nobody" {
    if (@import("builtin").mode != .debug) return error.SkipZigTest;
    var parent: Owned = undefined;
    try parent.init(null, "--a: 1px");
    defer parent.deinit();
    for ([_]struct { []const u8, bool }{
        .{ "width: env(nothing, var(--a))", false },
        .{ "width: if(style(--a: 1px): 2px; else: 3px)", false },
        .{ "width: attr(data-width type(<length>), var(--a))", false },
        .{ "width: inherit(--a)", false },
        .{ "width: var(--a)", true },
    }) |case| for ([_]bool{ false, true }) |user_agent| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var block = try DeclarationBlock.parse(.{ .allocator = testing.allocator, .user_agent = user_agent }, case[0]);
        defer block.deinit();
        for (0..3) |_| (try styled(parent.style, &block)).destroy();
        try testing.expectEqual(@as(u32, if (case[1] and !user_agent) 1 else 3), try times(pendingOf(&block)));
    };
    // `--b` and `--c` are invalid for being in the circle; `--d` only names one that is.
    var circle = try DeclarationBlock.parse(.{ .allocator = testing.allocator }, "--b: var(--c); --c: var(--b); --d: var(--b, 7px); width: var(--d)");
    defer circle.deinit();
    for (0..2) |_| {
        const style = try styled(parent.style, &circle);
        defer style.destroy();
        try testing.expect(style.customValue("--b") == null and style.customValue("--c") == null);
        try testing.expectEqualStrings("7px", style.customValue("--d").?.bytes);
        try testing.expectEqual(@as(f64, 7), style.get(.width).length.value);
    }
}

test "bst598 var parse: what is kept goes with its declaration, under every allocation failure" {
    const Run = struct {
        fn once(allocator: std.mem.Allocator) !void {
            var root_block = try DeclarationBlock.parse(.{ .allocator = allocator }, "--fg: rgb(1, 2, 3); --family: Arial, serif");
            defer root_block.deinit();
            const context: cascade_mod.Context = .{ .allocator = allocator, .parent = null, .is_root = true };
            const root = try cascade_mod.cascade(context, &.{.{ .block = &root_block, .source = .{ .origin = .author } }});
            defer root.destroy();
            var block = try DeclarationBlock.parse(.{ .allocator = allocator }, "color: var(--fg); font-family: var(--family); --own: var(--fg) var(--family); border: 1px solid var(--fg)");
            defer block.deinit();
            for (0..2) |_| {
                const style = try cascade_mod.cascade(.{ .allocator = allocator, .parent = root }, &.{.{ .block = &block, .source = .{ .origin = .author } }});
                defer style.destroy();
                try testing.expectEqualStrings("rgb(1, 2, 3) Arial, serif", style.customValue("--own").?.bytes);
            }
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, Run.once, .{});
}
