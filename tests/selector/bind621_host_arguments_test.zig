//! Lane bind621: `selectorText` of a selector with a compound in a function, as CSSOM writes it ("serialize a simple selector"): the function's name,
//! its argument as a selector is written, and a `)`. White space that the page wrote around the argument is no part of it.

const std = @import("std");
const testing = std.testing;
const selector = @import("selector");

test "the argument of :host() and ::slotted() is written with no white space around it" {
    for ([_][2][]const u8{
        .{ ":host( .a ) b", ":host(.a) b" },
        .{ ":host(\n\t*.a )::before", ":host(.a)::before" },
        .{ ":host( * )", ":host(*)" },
        .{ "::slotted( * )", "::slotted(*)" },
        .{ "a::slotted( :is( .b , c ) )::after", "a::slotted(:is(.b, c))::after" },
        .{ ":host(.a):not( :host( .b ) )", ":host(.a):not(:host(.b))" },
    }) |row| {
        errdefer std.debug.print("{s}\n", .{row[0]});
        var read = try selector.parseCssomOwned(testing.allocator, try testing.allocator.dupe(u8, row[0]), .{});
        defer {
            testing.allocator.free(read.text);
            read.selectors.deinit();
        }
        try testing.expectEqualStrings(row[1], read.text);
    }
}
