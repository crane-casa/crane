//! What a layout after a change does with a picture that is not there, whose text stands in its place (GitHub #1505): it is laid out as the whole
//! layout has it. (Where the text stands is a page's to say: tests/html/sel667_alternative_text_test.zig.)

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const test_tree = @import("test_tree.zig");
const Fixture = @import("incremental_test.zig").Fixture;

const picture: platform.NaturalSize = .{ .has_width = true, .has_height = true, .width = 40, .height = 30 };
const text: platform.NaturalSize = .{ .nested_content = true };

test "a picture that does not come is as large as its text beside the sign for it, until one is there; and its text and its style may be others by then" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    _ = try f.tree.text(body, "XX ");
    const image = try f.tree.element(body, "img", test_tree.inlineBox());
    f.tree.at(image).text = "XXX";
    _ = try f.tree.text(body, " XX");
    try f.start();
    try testing.expectEqual(@as(f64, 0), (try f.rect(image)).width);
    f.tree.setNatural(image, text);
    f.mutated(image, .attribute);
    try f.expectWhole();
    // (A letter of these tests is 10 px wide.)
    try testing.expectEqual(@as(f64, 46), (try f.rect(image)).width);
    f.tree.at(image).text = "XXXXX";
    f.mutated(image, .attribute);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 66), (try f.rect(image)).width);
    f.tree.at(image).style.direction = .rtl;
    f.restyled(image);
    try f.expectWhole();
    f.tree.at(image).style.font_size = 20;
    f.restyled(image);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 116), (try f.rect(image)).width);
    f.tree.setNatural(image, picture);
    f.mutated(image, .attribute);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 40), (try f.rect(image)).width);
}

test "the text of a picture goes on under the sign for it, and nothing after the picture does" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var narrow = test_tree.block();
    narrow.width = platform.LayoutLength.fixed(46);
    const image = try f.tree.element(try f.tree.element(body, "div", narrow), "img", test_tree.block());
    f.tree.at(image).text = "XXX XXXX XXXX";
    f.tree.setNatural(image, text);
    const after = try f.tree.element(body, "div", test_tree.block());
    _ = try f.tree.text(after, "XX");
    try f.start();
    // A line of 10 px beside the sign, one that begins beside it and goes under it, and one below.
    const at = try f.rect(image);
    try testing.expectEqual(@as(f64, 46), at.width);
    try testing.expectEqual((try f.rect(after)).y, at.y + at.height);
    try testing.expect(at.height >= 30);
    try f.expectWhole();
}
