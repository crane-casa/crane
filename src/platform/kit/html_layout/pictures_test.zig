//! The pictures among what a pseudo-element has written (LayoutStyle.pictures; GitHub #1708): boxes of nobody's on its line, each between the texts that
//! it stands between, laid out again as the whole layout has them. (What a page sees of it: tests/html/sites2_generated_pictures_test.zig.)

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const box_tree = @import("box_tree.zig");
const test_tree = @import("test_tree.zig");
const Fixture = @import("incremental_test.zig").Fixture;

fn picture(at: u32, width: f64, height: f64) platform.LayoutPicture {
    return .{ .at = at, .size = .{ .has_width = true, .has_height = true, .width = width, .height = height } };
}

fn illustrate(f: *Fixture, pseudo: u64, pictures: []const platform.LayoutPicture) void {
    const style = &f.tree.at(pseudo).style;
    style.pictures = pictures.ptr;
    style.picture_count = @intCast(pictures.len);
}

/// The texts of the boxes in that of `pseudo`, with a `#` for each picture.
fn written(f: *Fixture, pseudo: u64, out: []u8) ![]const u8 {
    const doc = f.doc();
    const src = f.tree.source();
    const reader: @import("source.zig").Reader = .{ .source = &src, .scratch = testing.allocator };
    const own = doc.tree.of(.{ .id = pseudo }).?;
    var writer: std.Io.Writer = .fixed(out);
    var at = doc.tree.get(own).first_child;
    while (at != box_tree.none) : (at = doc.tree.following(at, own)) {
        const box = doc.tree.get(at);
        if (box.replaced == .image) try writer.writeByte('#') else if (box.kind == .text) try writer.writeAll(box_tree.textOf(&doc.tree, reader, at));
    }
    return writer.buffered();
}

test "a picture stands between the texts that it is written between, and what comes behind it is behind it" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "p", test_tree.block());
    const before = try f.tree.pseudo(p, .before, "ABC", test_tree.inlineBox());
    const text = try f.tree.text(p, "X");
    // (A letter of these tests is 10 px wide, 8 above the baseline and 2 below it.)
    illustrate(&f, before, &.{ picture(1, 30, 20), picture(1, 5, 4), picture(3, 7, 9) });
    try f.start();
    var said: [16]u8 = undefined;
    try testing.expectEqualStrings("A##BC#", try written(&f, before, &said));
    try testing.expectEqual(@as(f64, 72), (try f.rect(text)).x - (try f.rect(p)).x);
    try testing.expectEqual(@as(f64, 72), (try f.rect(before)).width);
    try testing.expectEqual(@as(f64, 22), (try f.rect(p)).height);
    const boxes = try f.layout.textBoxes(.{ .id = 1 }, .{ .id = before }, testing.allocator);
    defer testing.allocator.free(boxes);
    try testing.expectEqual(@as(usize, 2), boxes.len);
    try testing.expectEqual([4]f64{ 0, 1, 1, 3 }, [4]f64{ @floatFromInt(boxes[0].first), @floatFromInt(boxes[0].last), @floatFromInt(boxes[1].first), @floatFromInt(boxes[1].last) });
    try testing.expectEqual(@as(f64, 45), boxes[1].rect.x - boxes[0].rect.x);
    // One comes as another size, the text is another one, a picture goes, all do, and come again.
    illustrate(&f, before, &.{ picture(1, 50, 40), picture(1, 5, 4), picture(3, 7, 9) });
    f.restyled(p);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 92), (try f.rect(before)).width);
    try testing.expectEqual(@as(f64, 42), (try f.rect(p)).height);
    f.tree.at(before).text = "ABCDE";
    f.restyled(p);
    try f.expectWhole();
    try testing.expectEqualStrings("A##BC#DE", try written(&f, before, &said));
    illustrate(&f, before, &.{picture(5, 7, 9)});
    f.restyled(p);
    try f.expectWhole();
    try testing.expectEqualStrings("ABCDE#", try written(&f, before, &said));
    illustrate(&f, before, &.{});
    f.restyled(p);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 50), (try f.rect(text)).x - (try f.rect(p)).x);
    f.tree.at(before).text = "";
    illustrate(&f, before, &.{picture(0, 7, 9)});
    f.restyled(p);
    try f.expectWhole();
    try testing.expectEqualStrings("#", try written(&f, before, &said));
    try testing.expectEqual(@as(f64, 7), (try f.rect(text)).x - (try f.rect(p)).x);
}

test "a picture is an item where its pseudo-element is a flex container, and the texts beside it are others" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    const p = try f.tree.element(body, "p", test_tree.block());
    var row = test_tree.block();
    row.display.inner = .flex;
    const before = try f.tree.pseudo(p, .before, "AB", row);
    illustrate(&f, before, &.{picture(1, 30, 20)});
    try f.start();
    // As high as the picture: no letter hangs below its line.
    try testing.expectEqual(@as(f64, 20), (try f.rect(before)).height);
    var said: [16]u8 = undefined;
    try testing.expectEqualStrings("A#B", try written(&f, before, &said));
    f.tree.at(before).text = "ABC";
    f.restyled(p);
    try f.expectWhole();
    try testing.expectEqualStrings("A#BC", try written(&f, before, &said));
    f.tree.at(before).style.display.inner = .flow;
    f.restyled(p);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 22), (try f.rect(before)).height);
}

test "the pictures of a marker beside its item make the first line of that as high as they are, and nothing else is another one" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var item = test_tree.block();
    item.display.list_item = true;
    const li = try f.tree.element(body, "li", item);
    var beside = test_tree.inlineBox();
    beside.list_style_position = .outside;
    const marker = try f.tree.pseudo(li, .marker, "", beside);
    const text = try f.tree.text(li, "XX");
    illustrate(&f, marker, &.{picture(0, 30, 20)});
    try f.start();
    try testing.expectEqual(@as(f64, 22), (try f.rect(li)).height);
    try testing.expectEqual(@as(f64, 0), (try f.rect(text)).x - (try f.rect(li)).x);
    try testing.expectError(error.NoBox, f.rect(marker));
    // A small one, one that makes it higher, a second line, nothing in the item, a block after its text, a block alone, and no marker.
    illustrate(&f, marker, &.{picture(0, 30, 5)});
    f.restyled(li);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 10), (try f.rect(li)).height);
    illustrate(&f, marker, &.{ picture(0, 30, 5), picture(0, 1, 38) });
    f.restyled(li);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 40), (try f.rect(li)).height);
    f.tree.at(li).style.width = platform.LayoutLength.fixed(25);
    f.tree.at(text).text = "XX XX";
    f.mutated(text, .text);
    f.restyled(li);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 50), (try f.rect(li)).height);
    f.tree.at(text).text = "";
    f.mutated(text, .text);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 40), (try f.rect(li)).height);
    f.tree.at(text).text = "XX";
    f.mutated(text, .text);
    const block = try f.tree.element(li, "div", test_tree.block());
    _ = try f.tree.text(block, "X");
    f.inserted(li, block);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 50), (try f.rect(li)).height);
    illustrate(&f, marker, &.{picture(0, 30, 28)});
    f.restyled(li);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 40), (try f.rect(li)).height);
    f.tree.at(text).text = "";
    f.mutated(text, .text);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 10), (try f.rect(li)).height);
    f.tree.at(marker).style.display = .{ .box = .none };
    f.tree.at(text).text = "XX";
    f.mutated(text, .text);
    f.restyled(li);
    try f.expectWhole();
    try testing.expectEqual(@as(f64, 20), (try f.rect(li)).height);
    try testing.expectEqual(@as(usize, 0), f.doc().tree.markers.count());
}

test "a marker that has its item's own letters is none beside it, whether the source names it or not (GitHub #2644)" {
    var f = try Fixture.init();
    defer f.deinit();
    _, const body = try test_tree.page(&f.tree);
    var item = test_tree.block();
    item.display.list_item = true;
    const li = try f.tree.element(body, "li", item);
    const text = try f.tree.text(li, "XX");
    try f.start();
    const height = (try f.rect(li)).height;
    // A rule for another item came: from here on the source names this one's marker too, and nobody says so, for nothing of it is another.
    var beside = test_tree.inlineBox();
    beside.list_style_position = .outside;
    const marker = try f.tree.pseudo(li, .marker, "", beside);
    f.tree.at(text).text = "XX XX";
    f.mutated(text, .text);
    try f.expectWhole();
    try testing.expectEqual(@as(usize, 0), f.doc().tree.markers.count());
    try testing.expectEqual(height, (try f.rect(li)).height);
    // One of its own letters is one, until the item has the same.
    f.tree.at(marker).style.font_size = 40;
    f.restyled(li);
    try f.expectWhole();
    try testing.expectEqual(@as(usize, 1), f.doc().tree.markers.count());
    try testing.expect((try f.rect(li)).height > height + 20);
    f.tree.at(li).style.font_size = 40;
    f.restyled(li);
    try f.expectWhole();
    try testing.expectEqual(@as(usize, 0), f.doc().tree.markers.count());
}
