//! Lane bind621: the text that CSSOM gives the selector of a rule in a rule names the `&` it implies (CSS Nesting 1 3.1), whatever the selector
//! begins with.
//!
//! `.a { :before { top: 0 } }`: the parser writes the implied `& ` and, for a pseudo-element of old, a second colon, both at the selector's first
//! byte, and took the one for the other said twice: `::before`, where Chrome 160 says `& ::before`. Read again outside of its rule it is another
//! selector.
const std = @import("std");
const testing = std.testing;
const selector = @import("selector");

test "the selector of a rule in a rule is written with the ampersand that it implies, before a pseudo-element of old too" {
    for ([_][2][]const u8{
        .{ ":before", "& ::before" },
        .{ "::before", "& ::before" },
        .{ ":after, b", "& ::after, & b" },
        .{ "b, :first-line", "& b, & ::first-line" },
        .{ ":first-letter", "& ::first-letter" },
        .{ "> :before", "& > ::before" },
        .{ "b:before", "& b::before" },
        .{ "&:before", "&::before" },
        .{ "*:after", "& ::after" },
        .{ ":hover:before", "& :hover::before" },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        var read = try selector.parseCssomOwned(testing.allocator, try testing.allocator.dupe(u8, row[0]), .{ .nesting = .style });
        defer {
            testing.allocator.free(read.text);
            read.selectors.deinit();
        }
        try testing.expectEqualStrings(row[1], read.text);
    }
}
