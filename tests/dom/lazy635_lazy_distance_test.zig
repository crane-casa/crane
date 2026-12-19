//! The lazy load intersection observer's distance ([rulings lazy635-2,
//! lazy635-3]): a target loads once one of its client rects intersects its
//! document's viewport grown by Chrome's lazy-loading distance for its kind -
//! 2500 px on every side for a frame, 1250 px above and below and 625 px
//! beside for an img, video or audio (Chrome's "4G" values, the ones headless
//! Chrome uses: third_party/blink/renderer/core/frame/settings.json5
//! lazyLoadingFrameMarginPx4G and lazyLoadingImageMarginPx4G;
//! html/lazy_load_frame_observer.cc and html/media/lazy_load_media_observer.cc,
//! whose scroll margin is the image margin above and below and half of it
//! beside). A target with no box is never within distance.
const std = @import("std");
const lazy_load_observer = @import("dom").lazy_load_observer;

test "a frame within 2500 px of the viewport on any side is within distance; one past it is not" {
    const Rect = lazy_load_observer.Rect;
    const viewport: lazy_load_observer.Size = .{ .width = 800, .height = 600 };
    // Below: the viewport's bottom is 600, so the margin reaches 3100.
    try std.testing.expect(lazy_load_observer.withinDistance(&.{Rect{ .x = 0, .y = 3000, .width = 200, .height = 100 }}, viewport, .frame));
    try std.testing.expect(lazy_load_observer.withinDistance(&.{Rect{ .x = 0, .y = 3100, .width = 200, .height = 100 }}, viewport, .frame));
    try std.testing.expect(!lazy_load_observer.withinDistance(&.{Rect{ .x = 0, .y = 3100.5, .width = 200, .height = 100 }}, viewport, .frame));
    // Above, right and left.
    try std.testing.expect(lazy_load_observer.withinDistance(&.{Rect{ .x = 0, .y = -2600, .width = 200, .height = 100 }}, viewport, .frame));
    try std.testing.expect(!lazy_load_observer.withinDistance(&.{Rect{ .x = 0, .y = -2700, .width = 200, .height = 100 }}, viewport, .frame));
    try std.testing.expect(lazy_load_observer.withinDistance(&.{Rect{ .x = 3300, .y = 0, .width = 200, .height = 100 }}, viewport, .frame));
    try std.testing.expect(!lazy_load_observer.withinDistance(&.{Rect{ .x = 3301, .y = 0, .width = 200, .height = 100 }}, viewport, .frame));
    try std.testing.expect(!lazy_load_observer.withinDistance(&.{Rect{ .x = -2701, .y = 0, .width = 200, .height = 100 }}, viewport, .frame));
    // Any one of a box's fragments is enough.
    try std.testing.expect(lazy_load_observer.withinDistance(&.{ Rect{ .x = 0, .y = 9000, .width = 10, .height = 10 }, Rect{ .x = 0, .y = 50, .width = 10, .height = 10 } }, viewport, .frame));
}

test "an img, video or audio is within 1250 px above or below the viewport and 625 px beside it" {
    const Rect = lazy_load_observer.Rect;
    const viewport: lazy_load_observer.Size = .{ .width = 800, .height = 600 };
    try std.testing.expect(lazy_load_observer.withinDistance(&.{Rect{ .x = 0, .y = 1850, .width = 10, .height = 10 }}, viewport, .media));
    try std.testing.expect(!lazy_load_observer.withinDistance(&.{Rect{ .x = 0, .y = 1851, .width = 10, .height = 10 }}, viewport, .media));
    try std.testing.expect(lazy_load_observer.withinDistance(&.{Rect{ .x = 0, .y = -1260, .width = 10, .height = 10 }}, viewport, .media));
    try std.testing.expect(!lazy_load_observer.withinDistance(&.{Rect{ .x = 0, .y = -1261, .width = 10, .height = 10 }}, viewport, .media));
    try std.testing.expect(lazy_load_observer.withinDistance(&.{Rect{ .x = 1425, .y = 0, .width = 10, .height = 10 }}, viewport, .media));
    try std.testing.expect(!lazy_load_observer.withinDistance(&.{Rect{ .x = 1426, .y = 0, .width = 10, .height = 10 }}, viewport, .media));
    try std.testing.expect(!lazy_load_observer.withinDistance(&.{Rect{ .x = -636, .y = 0, .width = 10, .height = 10 }}, viewport, .media));
}

test "a target with no client rect - no box - is never within distance" {
    try std.testing.expect(!lazy_load_observer.withinDistance(&.{}, .{ .width = 800, .height = 600 }, .frame));
    try std.testing.expect(!lazy_load_observer.withinDistance(&.{}, .{ .width = 800, .height = 600 }, .media));
}

test "with no kind - a target in a cross-origin document - only what the viewport shows is within distance" {
    const Rect = lazy_load_observer.Rect;
    const viewport: lazy_load_observer.Size = .{ .width = 200, .height = 100 };
    try std.testing.expect(lazy_load_observer.withinDistance(&.{Rect{ .x = 0, .y = 50, .width = 50, .height = 50 }}, viewport, null));
    // Touching the viewport's bottom edge counts; one pixel past it does not.
    try std.testing.expect(lazy_load_observer.withinDistance(&.{Rect{ .x = 0, .y = 100, .width = 50, .height = 50 }}, viewport, null));
    try std.testing.expect(!lazy_load_observer.withinDistance(&.{Rect{ .x = 0, .y = 101, .width = 50, .height = 50 }}, viewport, null));
    // 2000 px below a 100 px viewport: inside a frame's margin, outside the view.
    try std.testing.expect(lazy_load_observer.withinDistance(&.{Rect{ .x = 0, .y = 2100, .width = 50, .height = 50 }}, viewport, .frame));
    try std.testing.expect(!lazy_load_observer.withinDistance(&.{Rect{ .x = 0, .y = 2100, .width = 50, .height = 50 }}, viewport, null));
}
