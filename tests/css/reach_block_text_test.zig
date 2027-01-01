//! The text of a declaration block (CSSOM 6.7.2, "serialize a CSS declaration block") takes work that grows with its declarations, and not with their cube
//! (GitHub #2630).
//!
//! Each longhand asks for the shorthands that have it, and `all` has every one. `all: unset; opacity: .5` cannot be written by `all`, which each of several
//! hundred longhands found out again, and each time for the place of each of them from the first declaration on: 7 ms for one `cssText`. A shorthand that
//! cannot be written once is not asked for again, and a block of many says where each longhand is once.
//!
//! - Random blocks have the text that the steps of the standard give with nothing remembered.
//! - Counted: `all` and another property cost no more than some times what their text is long.
const std = @import("std");
const css = @import("css");
const instruction_count = @import("instruction_count");

const a = std.testing.allocator;
const DeclarationBlock = css.declarations.DeclarationBlock;

/// Declarations whose shorthands hold, or do not by one of their longhands.
const some = [_][]const u8{
    "all: unset",                    "all: inherit",                "all: revert !important",        "margin: 1px 2px",            "margin-left: 3px",             "margin-top: 1px !important",
    "margin: inherit",               "padding: var(--p)",           "padding-left: 2px",             "border: 1px solid red",      "border-left: none",            "border-top-color: blue",
    "border-width: 1px 2px 3px 4px", "border-image: none",          "background: red",               "background-color: blue",     "background: url(a.png), blue", "background-size: 1px",
    "font: 12px/14px serif",         "font-size: 2em",              "font-variant: small-caps",      "font-variant-caps: normal",  "font-weight: 700 !important",  "line-clamp: 3",
    "-webkit-line-clamp: 2",         "flex: 1",                     "flex-grow: 2",                  "flex-flow: row wrap",        "grid: auto / 1fr",             "grid-template: none",
    "grid-area: a",                  "grid-row: 1 / 2",             "gap: 1px",                      "row-gap: 2px",               "inset: 0",                     "top: 1px",
    "inset-block: 1px 2px",          "overflow: hidden",            "overflow-y: scroll",            "transition: color 1s",       "transition-property: all",     "animation: k 1s",
    "animation-name: l",             "list-style: none",            "list-style-type: square",       "text-decoration: underline", "text-decoration-line: none",   "columns: 2 auto",
    "column-rule: 1px solid",        "outline: none",               "outline-width: 2px",            "mask: none",                 "place-items: center",          "align-items: start",
    "perspective: var(--q)",         "-webkit-perspective: 10px",   "-webkit-perspective: var(--q)", "scroll-margin: 1px",         "container: a / size",          "container-type: normal",
    "--custom: a  b",                "--\\31 x: 2",                 "opacity: .5",                   "color: red",                 "color: inherit !important",    "unknown-one: 1",
    "border-radius: 1px 2px",        "border-top-left-radius: 9px", "margin-inline: 1px",            "margin-inline-start: 2px",   "border-inline: 1px solid",     "white-space: pre",
};

fn textOf(block: *const DeclarationBlock, comptime way: enum { as_ever, step_by_step }) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    if (way == .as_ever) try block.serialize(&out) else try block.serializeStepByStep(&out);
    return out.toOwnedSlice(a);
}

test "random blocks have the text that the steps give with nothing remembered (GitHub #2630)" {
    var prng = std.Random.DefaultPrng.init(std.testing.random_seed);
    const random = prng.random();
    // (Others in each run. A block with `all` is a billion instructions the long way.)
    for (0..300) |round| {
        var source: std.ArrayList(u8) = .empty;
        defer source.deinit(a);
        for (0..1 + random.uintLessThan(usize, if (round % 2 == 0) 6 else 60)) |_| {
            if (random.uintLessThan(u32, 4) == 0) {
                const l: css.properties.Longhand = @fromBackingInt(random.uintLessThan(u16, css.properties.Longhand.count));
                try source.print(a, "{s}: {s}", .{ l.name(), ([_][]const u8{ "inherit", "unset", "initial" })[random.uintLessThan(usize, 3)] });
            } else {
                // (`all` is the first of a few blocks alone: what was before it in a block goes by it.)
                const k = random.uintLessThan(usize, some.len);
                try source.appendSlice(a, if (k < 3 and round % 16 != 0) some[k + 3] else some[k]);
            }
            try source.appendSlice(a, if (random.uintLessThan(u32, 9) == 0) " !important; " else "; ");
        }
        errdefer std.debug.print("round {d} of seed 0x{x}: {s}\n", .{ round, std.testing.random_seed, source.items });
        var block = try DeclarationBlock.parse(.{ .allocator = a }, source.items);
        defer block.deinit();
        const plain = try textOf(&block, .step_by_step);
        defer a.free(plain);
        const text = try textOf(&block, .as_ever);
        defer a.free(text);
        try std.testing.expectEqualStrings(plain, text);
    }
}

fn read(block: *const DeclarationBlock, out: *std.ArrayList(u8)) !void {
    out.clearRetainingCapacity();
    try block.serialize(out);
}

test "the text of `all` and one property more takes no more than some work for each letter of it (GitHub #2630)" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    var block = try DeclarationBlock.parse(.{ .allocator = a }, "all: unset; opacity: .5");
    defer block.deinit();
    const cost = try instruction_count.perCall(1, 3, read, .{ &block, &out });
    try std.testing.expect(std.mem.indexOf(u8, out.items, "opacity: 0.5;") != null);
    errdefer std.debug.print("{d} instructions for a text of {d} letters\n", .{ cost, out.items.len });
    try std.testing.expect(out.items.len > 4000);
    // (A Debug build. It took 1,394 million, 230,000 for each letter.)
    try std.testing.expect(cost < instruction_count.budget(2000 * out.items.len));
}
