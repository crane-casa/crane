//! Lane bind621 (GitHub #1094): the names that the Compatibility Standard keeps for the web's old style sheets, each the property that it says.
const std = @import("std");
const testing = std.testing;
const css = @import("css");
const properties = css.properties;

/// "3.4.1. Legacy name aliases" and "3.4.2. Prefixed legacy name aliases": `-webkit-` before each of these is the property without it, or the one beside it.
/// https://compat.spec.whatwg.org/#css-simple-aliases
const names = [_]struct { []const u8, ?[]const u8 }{
    .{ "align-items", null },                           .{ "align-content", null },
    .{ "align-self", null },                            .{ "animation-name", null },
    .{ "animation-duration", null },                    .{ "animation-timing-function", null },
    .{ "animation-iteration-count", null },             .{ "animation-direction", null },
    .{ "animation-play-state", null },                  .{ "animation-delay", null },
    .{ "animation-fill-mode", null },                   .{ "animation", null },
    .{ "backface-visibility", null },                   .{ "background-clip", null },
    .{ "background-origin", null },                     .{ "background-size", null },
    .{ "border-bottom-left-radius", null },             .{ "border-bottom-right-radius", null },
    .{ "border-top-left-radius", null },                .{ "border-top-right-radius", null },
    .{ "border-radius", null },                         .{ "box-shadow", null },
    .{ "box-sizing", null },                            .{ "flex", null },
    .{ "flex-basis", null },                            .{ "flex-direction", null },
    .{ "flex-flow", null },                             .{ "flex-grow", null },
    .{ "flex-shrink", null },                           .{ "flex-wrap", null },
    .{ "filter", null },                                .{ "justify-content", null },
    .{ "mask", null },                                  .{ "mask-box-image", "mask-border" },
    .{ "mask-box-image-outset", "mask-border-outset" }, .{ "mask-box-image-repeat", "mask-border-repeat" },
    .{ "mask-box-image-slice", "mask-border-slice" },   .{ "mask-box-image-source", "mask-border-source" },
    .{ "mask-box-image-width", "mask-border-width" },   .{ "mask-clip", null },
    .{ "mask-composite", null },                        .{ "mask-image", null },
    .{ "mask-origin", null },                           .{ "mask-position", null },
    .{ "mask-repeat", null },                           .{ "mask-size", null },
    .{ "order", null },                                 .{ "perspective", null },
    .{ "perspective-origin", null },                    .{ "transform-origin", null },
    .{ "transform-style", null },                       .{ "transform", null },
    .{ "transition-delay", null },                      .{ "transition-duration", null },
    .{ "transition-property", null },                   .{ "transition-timing-function", null },
    .{ "transition", null },                            .{ "text-size-adjust", null },
};

test "each name of the Compatibility Standard is the property that it maps it to" {
    for (names) |row| {
        var room: [64]u8 = undefined;
        const prefixed = try std.fmt.bufPrint(&room, "-webkit-{s}", .{row[0]});
        errdefer std.debug.print("{s}\n", .{prefixed});
        const known = properties.lookup(prefixed) orelse return error.UnknownProperty;
        // One that had the prefix first is a property of that name in Crane.
        if (known == .longhand and std.mem.eql(u8, known.longhand.name(), prefixed)) continue;
        if (known == .shorthand and std.mem.eql(u8, known.shorthand.name(), prefixed)) continue;
        try testing.expectEqual(properties.lookup(row[1] orelse row[0]).?, known);
    }
}

test "a declaration of a prefixed name is one of the property, and is written as that" {
    const DeclarationBlock = css.declarations.DeclarationBlock;
    for ([_]struct { []const u8, []const u8 }{
        .{ "-webkit-animation: spin 1s linear", "animation: 1s linear spin;" },
        .{ "-webkit-animation-name: spin; animation-name: turn", "animation-name: turn;" },
        .{ "-webkit-box-shadow: 0 0 1px red", "box-shadow: red 0px 0px 1px;" },
        .{ "-webkit-background-clip: text", "background-clip: text;" },
        .{ "-WEBKIT-Mask-Image: none", "mask-image: none;" },
        .{ "-webkit-mask-box-image-slice: 1", "mask-border-slice: 1;" },
        .{ "-webkit-text-size-adjust: 100%", "text-size-adjust: 100%;" },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        var block = try DeclarationBlock.parse(.{ .allocator = testing.allocator }, row[0]);
        defer block.deinit();
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(testing.allocator);
        try block.serialize(&text);
        try testing.expectEqualStrings(row[1], text.items);
    }
}
