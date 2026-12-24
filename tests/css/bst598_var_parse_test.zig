//! A declaration whose value has var() in it is substituted and parsed once for the custom properties that it was given, however many
//! elements it matches: from the second element on, the next one whose custom properties are the same texts takes what came out
//! (css/pending_values.zig `Kept`, GitHub #1066). Held here: how often each is parsed, and that what an element takes is what the text
//! itself, written in the rule, comes out as. Debug builds also go the general way for every one, and compare (cascade.zig
//! `checkOutcome`).
const std = @import("std");
const css = @import("css");
const testing = std.testing;
const cascade_mod = css.cascade;
const ComputedStyle = css.computed_style.ComputedStyle;
const DeclarationBlock = css.declarations.DeclarationBlock;
const Longhand = css.properties.Longhand;
const Pending = css.pending_values.Pending;

fn styledBy(allocator: std.mem.Allocator, parent: ?*const ComputedStyle, block: *const DeclarationBlock) !*ComputedStyle {
    return cascade_mod.cascade(.{ .allocator = allocator, .parent = parent, .is_root = parent == null }, &.{.{ .block = block, .source = .{ .origin = .author } }});
}

fn styled(parent: ?*const ComputedStyle, block: *const DeclarationBlock) !*ComputedStyle {
    return styledBy(testing.allocator, parent, block);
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

/// The value with var() in it that the declaration at `index` of `block` has.
fn pendingOf(block: *const DeclarationBlock, index: usize) *Pending {
    return switch (block.entries.items[index]) {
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
    try light.init(null, "--fg: rgb(1, 2, 3); --gap: 8px; --line: 1px solid var(--fg); --bad: 3px; --pair: 1px 2px; --font: \"A b\", serif; font-size: 20px");
    defer light.deinit();
    var dark: Owned = undefined;
    try dark.init(null, "--fg: rgb(9, 8, 7); --gap: 4px; --line: 2px dotted var(--fg); --bad: 5px; --none: red; --font: C /* d */, url; font-size: 20px");
    defer dark.deinit();
    const Case = struct {
        /// The declaration, and what stands for it below each parent.
        text: []const u8,
        below_light: []const u8,
        below_dark: []const u8,
        longhands: []const Longhand,
        /// Both parents give it the same.
        alike: bool = false,
    };
    for ([_]Case{
        .{ .text = "color: var(--fg)", .below_light = "color: rgb(1, 2, 3)", .below_dark = "color: rgb(9, 8, 7)", .longhands = &.{.color} },
        .{ .text = "color: VAR( --fg )", .below_light = "color: rgb(1, 2, 3)", .below_dark = "color: rgb(9, 8, 7)", .longhands = &.{.color} },
        .{ .text = "margin: var(--gap)", .below_light = "margin: 8px", .below_dark = "margin: 4px", .longhands = &.{ .margin_top, .margin_right, .margin_bottom, .margin_left } },
        .{ .text = "border: var(--line)", .below_light = "border: 1px solid rgb(1, 2, 3)", .below_dark = "border: 2px dotted rgb(9, 8, 7)", .longhands = &.{ .border_top_width, .border_left_style, .border_bottom_color } },
        .{ .text = "padding: calc(var(--gap) / 2) var(--gap)", .below_light = "padding: 4px 8px", .below_dark = "padding: 2px 4px", .longhands = &.{ .padding_top, .padding_left } },
        .{ .text = "margin: var(--pair, 1em var(--gap))", .below_light = "margin: 1px 2px", .below_dark = "margin: 1em 4px", .longhands = &.{ .margin_top, .margin_left } },
        .{ .text = "font-family: var(--font)", .below_light = "font-family: \"A b\", serif", .below_dark = "font-family: C /* d */, url", .longhands = &.{.font_family} },
        // A text that the property's grammar has no place for, and a name that nobody has: as if there were no declaration.
        .{ .text = "color: var(--bad)", .below_light = "", .below_dark = "", .longhands = &.{.color} },
        .{ .text = "color: var(--none)", .below_light = "", .below_dark = "color: red", .longhands = &.{.color} },
        // A keyword for every property.
        .{ .text = "font-size: var(--nobody, inherit)", .below_light = "font-size: inherit", .below_dark = "font-size: inherit", .longhands = &.{.font_size}, .alike = true },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case.text});
        var block = try DeclarationBlock.parse(.{ .allocator = testing.allocator }, case.text);
        defer block.deinit();
        const pending = pendingOf(&block, 0);
        // What one element asks for alone is not kept: the second time is.
        for ([_]struct { *const Owned, []const u8, u32 }{
            .{ &light, case.below_light, 1 },
            .{ &light, case.below_light, 2 },
            .{ &light, case.below_light, 2 },
            .{ &light, case.below_light, 2 },
            .{ &dark, case.below_dark, if (case.alike) 2 else 3 },
            .{ &dark, case.below_dark, if (case.alike) 2 else 3 },
            .{ &light, case.below_light, if (case.alike) 2 else 4 },
        }) |turn| {
            const style = try styled(turn[0].style, &block);
            defer style.destroy();
            var literal: Owned = undefined;
            try literal.init(turn[0].style, turn[1]);
            defer literal.deinit();
            for (case.longhands) |l| if (!style.get(l).eql(literal.style.get(l))) {
                std.debug.print("{s} is another than of {s}\n", .{ @tagName(l), turn[1] });
                return error.AnotherValue;
            };
            try testing.expectEqual(turn[2], try times(pending));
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
    var styles: [4]*ComputedStyle = undefined;
    for (&styles, 0..) |*style, i| {
        errdefer for (styles[0..i]) |made| made.destroy();
        style.* = try styled(parent.style, &block);
    }
    defer for (styles) |style| style.destroy();
    for ([_][2][]const u8{ .{ "--d", "calc(3px * 2)" }, .{ "--e", "calc(3px * 2)" }, .{ "--f", "a  b" }, .{ "--g", "a  b" } }) |case| for (styles) |style| {
        try testing.expectEqualStrings(case[1], style.customValue(case[0]).?.bytes);
    };
    for (0..4) |i| try testing.expectEqual(@as(u32, 2), try times(pendingOf(&block, i)));
    for (styles) |style| {
        try testing.expectEqual(style.customValue("--d").?, style.customValue("--e").?);
        try testing.expectEqual(parent.style.customValue("--word").?, style.customValue("--f").?);
    }
    for (styles[2..]) |style| for ([_][]const u8{ "--d", "--g" }) |name| {
        try testing.expectEqual(styles[1].customValue(name).?, style.customValue(name).?);
    };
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
        const pending = pendingOf(&block, 0);
        const keeps = case[1] and !user_agent;
        try testing.expectEqual(@as(u32, if (keeps) 2 else 0), try times(pending));
        if (comptime @hasField(Pending, "kept")) try testing.expectEqual(keeps, pending.kept != null);
    };
    // `--b` and `--c` are invalid for being in the circle; `--d` only names one that is.
    var circle = try DeclarationBlock.parse(.{ .allocator = testing.allocator }, "--b: var(--c); --c: var(--b); --d: var(--b, 7px); width: var(--d)");
    defer circle.deinit();
    for (0..4) |_| {
        const style = try styled(parent.style, &circle);
        defer style.destroy();
        try testing.expect(style.customValue("--b") == null and style.customValue("--c") == null);
        try testing.expectEqualStrings("7px", style.customValue("--d").?.bytes);
        try testing.expectEqual(@as(f64, 7), style.get(.width).length.value);
    }
}

test "bst598 var parse: whatever a custom property's text is and wherever it is put, it comes out as its tokens do" {
    // The Debug build's own comparison is what says so, for each of the three ways that a value goes: the first element's, the one that
    // is kept, and what is taken of it.
    const pieces = [_][]const u8{ "red", "1px", "2", "50%", "--x", "#0af", "\"a b\"", "'c'", "url(a.png)", "url(\"b.png\")", "/* d */", "/**/", "calc(1px + 2px)", "f(", "(", ")", "[", "]", "{", "}", ",", " ", " ", " ", "\t", "\n", "\\66 oo", "\\", "*", "/", "+", "-", ".", "@", "#", "%", "\u{e9}", "inherit", "INITIAL", "revert-layer" };
    const shapes = [_][]const u8{
        "var(--p)",                                     "var(--p) ",               " var( --p )",           "1px var(--p)",
        "var(--p) 1px",                                 "var(--p)var(--q)",        "var(--p),var(--q)",     "a var(--p) b var(--q) c",
        "calc(var(--p) * 2)",                           "calc(1px)var(--p)",       "f(var(--p))",           "f(var(--p),var(--q))",
        "-var(--p)",                                    "var(--p)px",              "#var(--p)",             "1var(--p)",
        "var(--p)/var(--q)",                            "var(--p)/* c */var(--q)", "var(--p)/**/ 1px",      "[var(--p)] {var(--q)}",
        "var(--none, var(--p))",                        "var(--none,var(--p) 1)",  "var(--none,)",          "a var(--none,) b",
        "var(--none, {var(--p)})",                      "var(--none, a, b)",       "var(--p, var(--none))", "f(var(--none)) var(--p)",
        "var(--none) var(--p)",                         "var(--\\70 )",            "var(var(--name), 1px)", "var({--p})",
        "...var(--p)",                                  "url(a.png) var(--p)",     "\"var(--p)\" var(--p)", "var(/* c */--p/* d */)",
        "((((((((((((((((((var(--p)))))))))))))))))))",
    };
    var random = std.Random.DefaultPrng.init(testing.random_seed);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    for (0..400) |_| {
        text.clearRetainingCapacity();
        for ([_][]const u8{ "--p", "--q" }) |name| {
            try text.print(testing.allocator, "{s}: ", .{name});
            for (0..random.random().uintLessThan(usize, 6)) |_| try text.appendSlice(testing.allocator, pieces[random.random().uintLessThan(usize, pieces.len)]);
            try text.append(testing.allocator, ';');
        }
        try text.appendSlice(testing.allocator, "--name: --q;");
        errdefer std.debug.print("{f}\n", .{std.json.fmt(text.items, .{})});
        var parent: Owned = undefined;
        try parent.init(null, text.items);
        defer parent.deinit();
        const shape = shapes[random.random().uintLessThan(usize, shapes.len)];
        errdefer std.debug.print("{s}\n", .{shape});
        for ([_][]const u8{ "--z", "font-family", "margin", "background-image", "width" }) |property| {
            var buffer: [160]u8 = undefined;
            var block = try DeclarationBlock.parse(.{ .allocator = testing.allocator }, try std.fmt.bufPrint(&buffer, "{s}: {s}", .{ property, shape }));
            defer block.deinit();
            for (0..3) |_| (try styled(parent.style, &block)).destroy();
        }
    }
}

test "bst598 var parse: what is kept goes with its declaration, under every allocation failure" {
    const Run = struct {
        fn once(allocator: std.mem.Allocator) !void {
            var root_block = try DeclarationBlock.parse(.{ .allocator = allocator }, "--fg: rgb(1, 2, 3); --family: \"Arial b\", serif; --gap: 1px");
            defer root_block.deinit();
            const root = try styledBy(allocator, null, &root_block);
            defer root.destroy();
            var other_block = try DeclarationBlock.parse(.{ .allocator = allocator }, "--fg: rgb(1, 2, 4); --family: serif; --gap: 2px");
            defer other_block.deinit();
            const other = try styledBy(allocator, null, &other_block);
            defer other.destroy();
            var block = try DeclarationBlock.parse(.{ .allocator = allocator }, "color: var(--fg); font-family: var(--family); --own: var(--fg) var(--family); border: 1px solid var(--fg); width: calc(var(--gap) * 2 + 1em)");
            defer block.deinit();
            for ([_]*const ComputedStyle{ root, root, root, other, other }) |parent| {
                const style = try styledBy(allocator, parent, &block);
                defer style.destroy();
                try testing.expectEqualStrings(if (parent == root) "rgb(1, 2, 3) \"Arial b\", serif" else "rgb(1, 2, 4) serif", style.customValue("--own").?.bytes);
            }
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, Run.once, .{});
}
