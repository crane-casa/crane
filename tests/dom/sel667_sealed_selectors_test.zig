//! Matching a style writes nothing into a rule's selector. Others read the same one: a parent's is in every rule nested in it,
//! sealed (selector.nesting.SharedList), a sheet's is in each document that has adopted it, and the user agent's is every
//! Browser's, on threads of their own. A DOM query keeps what it looked up - a class's token, the ids of an attribute's
//! name - in its selector, which its document alone has (parser.ClassOperand, parser.AttributeOperand).
//!
//! :has() walks the elements under its anchor for both, and the walk kept the class's token whoever asked: a page with
//! `#a:has(.b) { & .c { ... } }` ended the process when its sheet went, where the seal is looked at.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const runtime = @import("runtime");
const selector = @import("selector");
const interfaces = @import("interfaces");
const real_nodes = @import("real_nodes.zig");
const Instance = real_nodes.Instance;

/// What a simple selector can keep of a look-up is as the parser left it.
fn expectUntouched(list: *const selector.SelectorList) !void {
    for (list.selectors) |*complex| {
        try expectCompound(&complex.compound);
        for (complex.combinators) |*pair| try expectCompound(&pair.compound);
    }
}

fn expectCompound(compound: *const selector.CompoundSelector) anyerror!void {
    for (compound.simple_selectors) |*simple| switch (simple.*) {
        .Class => |*class| try testing.expectEqual(selector.ClassOperand{}, class.operand),
        .Attribute => |*attribute| try testing.expectEqual(selector.AttributeOperand{}, attribute.operand),
        .PseudoClass => |*pseudo| switch (pseudo.kind) {
            .Is, .Where, .Not, .Has => |list| try expectUntouched(list),
            .NthChild, .NthLastChild => |pattern| if (pattern.of) |list| try expectUntouched(list),
            else => {},
        },
        else => {},
    };
}

/// Every place of a selector that has a class or an attribute in it, matching and not.
const selectors = [_][]const u8{
    ".o",                         "[data-o]",                 "[data-o='1']",              ".top .o",                        ".top > .o",
    ".before + .o",               ".before ~ [data-o]",       ":is(.o, .p)",               ":not(.p)",                       ":where([data-o]).o",
    ":nth-child(2 of .o, .test)", ":nth-last-child(1 of .o)", "#outer:has(.test)",         "#outer:has(> .test)",            "#outer:has(+ .test)",
    "#outer:has(~ .test .x)",     "#outer:has(.test .x)",     "#outer:has(.nope)",         "#outer:has(.nope .x)",           "#outer:has(+ .nope)",
    "#outer:has(~ .nope .x)",     "#outer:has([data-x])",     "#outer:has([data-x='1'])",  "#outer:has(> [data-x] ~ .test)", "#outer:has(:is(.nope, .x))",
    "#outer:has(:not(.nope))",    "#outer:has(.x, .test)",    "#outer:has(.test):has(.x)", ".top:has(#outer .x)",            ".top:has(> .o + .test .x)",
};

test "matching a style writes nothing into the selector of its rule, nor into the parent's that nested rules share" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const document = try nodes.document();
    var elements: [7]*Instance = undefined;
    const top = try nodes.element(document, "div");
    const before = try nodes.element(document, "div");
    const outer = try nodes.element(document, "div");
    const inner = try nodes.element(document, "p");
    const after = try nodes.element(document, "div");
    const below = try nodes.element(document, "p");
    const last = try nodes.element(document, "p");
    elements = .{ top, before, outer, inner, after, below, last };
    try nodes.append(document, top);
    for ([_]*Instance{ before, outer, after }) |element| try nodes.append(top, element);
    try nodes.append(outer, inner);
    try nodes.append(inner, last);
    try nodes.append(after, below);
    for ([_]struct { *Instance, []const u8, []const u8 }{
        .{ top, "class", "top t" },    .{ before, "class", "before" }, .{ outer, "class", "o wide" }, .{ outer, "id", "outer" }, .{ outer, "data-o", "1" },
        .{ inner, "class", "test y" }, .{ after, "class", "test" },    .{ below, "class", "x" },      .{ inner, "data-x", "1" }, .{ last, "class", "x z" },
    }) |set| try nodes.setAttribute(set[0], set[1], set[2]);

    var matched: usize = 0;
    for (selectors) |text| {
        errdefer std.debug.print("selector: {s}\n", .{text});
        var source: [256]u8 = undefined;
        const record = try dom.style.SheetRecord.create(testing.allocator, try std.fmt.bufPrint(&source, "{0s} {{ & .x {{ color: red }} &.wide {{ color: red }} }} {0s} {{ color: red }}", .{text}), .{});
        defer record.unref();
        const rules = try record.rulesWith(.{ .allocator = testing.allocator });
        const parent = rules.items[0];
        const nested = parent.children().?.items;
        try testing.expectEqual(@as(usize, 2), nested.len);
        const shared = parent.matchingSelectors().?.shared_owner.?;
        for ([_]*const selector.SelectorList{ parent.matchingSelectors().?, nested[0].matchingSelectors().?, nested[1].matchingSelectors().?, rules.items[1].matchingSelectors().? }) |list| {
            for (elements) |element| {
                var reads: dom.selector_matching.StateReads = .{};
                var matcher = dom.selector_matching.StyleMatcher.init(element, &reads, null) orelse return error.MissingMatcher;
                for (list.selectors) |*complex| if (matcher.matches(element, complex, null)) {
                    matched += 1;
                };
            }
            try expectUntouched(list);
        }
        try testing.expect(shared.isUnchanged());
    }
    // The tree is one that they match in.
    try testing.expect(matched >= selectors.len);
}

test "a DOM query keeps what it looked up in its own selector" {
    var nodes: real_nodes.Nodes = undefined;
    try nodes.open(testing.allocator);
    defer nodes.close();
    const document = try nodes.document();
    const top = try nodes.element(document, "div");
    try nodes.append(document, top);
    const inner = try nodes.element(document, "p");
    try nodes.setAttribute(inner, "class", "test");
    try nodes.append(top, inner);
    try testing.expect(try interfaces.Element.call_matches(top, real_nodes.str("div:has(.test)")));
    try testing.expect(!try interfaces.Element.call_matches(top, real_nodes.str("div:has(.nope)")));
    try testing.expect((try interfaces.Element.call_querySelector(top, real_nodes.str(".test"))) == inner);
}
