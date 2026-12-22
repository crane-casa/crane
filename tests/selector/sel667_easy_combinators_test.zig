//! Lane sel667 (GitHub #667, #689, [ruling sel667-9] R3-4): which complex
//! selectors' combinators are easy (parser.BacktrackingInfo.
//! easy_combinators) - every combinator a descendant or child one, and
//! every compound left of one made only of type, `*`, class and ID
//! selectors. The matcher walks those combinators in one loop (Blink's
//! EasySelectorChecker); the subject compound may be anything, since it is
//! matched first by the general path. A selector with no combinator, a
//! relative one, or one with a sibling combinator, a pseudo-class, an
//! attribute or a namespace left of a combinator is not easy.

const std = @import("std");
const selector = @import("selector");

/// Each selector of the list `input`'s easy_combinators flag, in order.
fn flags(input: []const u8, out: []bool) !usize {
    var tokenizer = selector.Tokenizer.init(std.testing.allocator, input);
    var parser = try selector.Parser.init(std.testing.allocator, &tokenizer);
    defer parser.deinit();
    var list = try parser.parse();
    defer list.deinit();
    for (list.selectors, 0..) |*complex, i| out[i] = complex.backtracking.easy_combinators;
    return list.selectors.len;
}

fn expectAll(expected: bool, inputs: []const []const u8) !void {
    var wrong: usize = 0;
    for (inputs) |input| {
        var out: [8]bool = undefined;
        const n = try flags(input, &out);
        for (out[0..n]) |easy| if (easy != expected) {
            std.debug.print("expected {s}: \"{s}\"\n", .{ if (expected) "easy" else "not easy", input });
            wrong += 1;
        };
    }
    try std.testing.expectEqual(@as(usize, 0), wrong);
}

test "descendant and child combinators over type, *, class and ID compounds are easy" {
    try expectAll(true, &.{
        ".a .b",                                  "div > p.c",       "#x .y > z *", ".restyled *",
        "article.featured .items > li.item span", "html body div p", "*|* .b",      "a.b.c#d > e",
        // The subject compound is matched first by the general path: it
        // may be anything.
        "ul li:nth-child(odd)",                   ".a > .b:hover",   ".a [x]",      ".k .v::before",
    });
}

test "sibling combinators, relative selectors, and pseudo-classes, attributes or namespaces left of a combinator are not" {
    try expectAll(false, &.{
        // No combinator: nothing to walk.
        ".a",         "div",                 "*",          ":hover",
        // Sibling combinators.
        ".a + .b",    ".a ~ .b",             ".a .b + .c", ".a ~ .b > .c",
        // Left of a combinator: a pseudo-class, an attribute, `|*`.
        ":hover .b",  ".a:not(.c) .b",       "[x] .b",     "|* .b",
        ":is(.a) .b", "div:first-child > p",
    });
}

test "a :has() argument's relative selectors are not easy, and the outer selector is judged alone" {
    var out: [8]bool = undefined;
    // The outer selector: `.x:has(...)` has no combinator.
    _ = try flags(".x:has(.a .b)", &out);
    try std.testing.expect(!out[0]);
    // An easy ancestor chain beside a :has() in the subject compound.
    _ = try flags(".a > .x:has(> .b)", &out);
    try std.testing.expect(out[0]);
}
