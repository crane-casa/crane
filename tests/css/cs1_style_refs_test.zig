//! Lane cs1: a ComputedStyle counts its holders (ComputedStyle.refs) - the
//! elements it is the style of, each caller reading it now (dom.style.
//! HeldStyle) and the entries of the matched-properties cache - and the last
//! holder's release frees it.

const std = @import("std");
const css = @import("css");
const testing = std.testing;

const ComputedStyle = css.computed_style.ComputedStyle;

test "a style outlives its owner's release while another holder reads it; the last release frees it" {
    const style = try ComputedStyle.initial(testing.allocator);
    try testing.expectEqual(@as(u32, 1), style.refs);
    style.retain();
    try testing.expectEqual(@as(u32, 2), style.refs);
    // The owner lets go (an element's cache replacing it): the reader's
    // reference keeps it (std.testing.allocator poisons what it frees).
    style.release();
    try testing.expectEqual(@as(u32, 1), style.refs);
    try testing.expectEqual(css.style_values.Keyword.visible, style.keyword(.visibility));
    // The reader's release frees it (std.testing.allocator fails on a leak).
    style.release();
}

test "a holder writes into a style that nobody else holds, and into a copy of any other" {
    var mine = try ComputedStyle.initial(testing.allocator);
    const first = mine;
    try testing.expect(try ComputedStyle.writable(&mine) == first);
    // As many holders as a page has elements.
    for (0..100_000) |_| first.retain();
    const copy = try ComputedStyle.writable(&mine);
    try testing.expect(mine == copy and copy != first);
    try testing.expectEqual(@as(u32, 1), copy.refs);
    try copy.set(.visibility, .{ .keyword = .hidden });
    try testing.expectEqual(css.style_values.Keyword.visible, first.keyword(.visibility));
    copy.release();
    for (0..100_000) |_| first.release();
}

test "the records of a style that only a cache holds are the cache's, and an element's again when one takes it" {
    const allocator = testing.allocator;
    var block = try css.declarations.DeclarationBlock.parse(.{ .allocator = allocator }, "--a: 1px");
    defer block.deinit();
    const style = try css.cascade.cascade(.{ .allocator = allocator, .parent = null, .is_root = true }, &.{.{ .block = &block, .source = .{ .origin = .author } }});
    const record = style.custom orelse return error.NoRecord;
    try testing.expectEqual(@as(u16, 0), record.cache_holds);
    style.keep();
    style.keep();
    try testing.expectEqual(@as(u16, 0), record.cache_holds);
    style.release();
    try testing.expectEqual(@as(u16, 1), record.cache_holds);
    style.letGo();
    try testing.expectEqual(@as(u16, 1), record.cache_holds);
    style.retain();
    try testing.expectEqual(@as(u16, 0), record.cache_holds);
    // It outlives the style here, to be looked at.
    record.retain();
    defer record.release();
    style.release();
    try testing.expectEqual(@as(u16, 1), record.cache_holds);
    style.letGo();
    try testing.expectEqual(@as(u16, 0), record.cache_holds);
    try testing.expectEqual(@as(u32, 1), record.refs);
}

test "a style that only a cache has as well takes the same custom properties in another record; one that another element has does not" {
    const allocator = testing.allocator;
    var block = try css.declarations.DeclarationBlock.parse(.{ .allocator = allocator }, "--a: 1px");
    defer block.deinit();
    var made: [3]*ComputedStyle = undefined;
    for (&made) |*style| style.* = try css.cascade.cascade(.{ .allocator = allocator, .parent = null, .is_root = true }, &.{.{ .block = &block, .source = .{ .origin = .author } }});
    defer for (made) |style| style.release();
    const had, const kept, const shared = made;
    try testing.expect(had.custom != kept.custom and had.custom != shared.custom);
    kept.keep();
    defer kept.letGo();
    kept.takeSameCustom(had.custom);
    try testing.expect(kept.custom == had.custom);
    shared.retain();
    defer shared.release();
    const its = shared.custom;
    shared.takeSameCustom(had.custom);
    try testing.expect(shared.custom == its);
}
