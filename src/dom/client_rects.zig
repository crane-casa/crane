//! CSSOM View's client rects: the bounding rect a getBoundingClientRect()
//! derives from its getClientRects() list.
//!
//! Spec: https://drafts.csswg.org/cssom-view/#dom-range-getboundingclientrect
//!       https://drafts.csswg.org/cssom-view/#element-get-the-bounding-box
//!
//! Range's getBoundingClientRect() and Element's "get the bounding box" run
//! the same steps 2-4 over the list their getClientRects() returns. The rects
//! themselves are a READ on the rendering engine the compiled-in platform
//! plugs in (docs/platform-protocol.md 6.9): Crane never computes a box
//! itself, and with no `layout` capability no node has one, so every list is
//! empty and every bounding rect is (0, 0, 0, 0).

const std = @import("std");
const platform = @import("platform");

/// A client rect in CSS pixels, as the platform's renderer reports it.
pub const Rect = platform.Rect;

/// What a direct member answers that makes a DOMRect of `rect` for each call: the numbers, of which the binding makes the
/// JavaScript object (engines/v8 number_objects.zig `give`).
pub const NewRect = struct {
    /// The interface of the object.
    pub const object_of_numbers = "DOMRect";

    rect: Rect,

    /// In the order that the interface's constructor takes them.
    pub fn numbers(self: NewRect) [4]f64 {
        return .{ self.rect.x, self.rect.y, self.rect.width, self.rect.height };
    }
};

/// Steps 2-4 of Range.getBoundingClientRect() (and of Element's "get the
/// bounding box") over `list`, the getClientRects() result of step 1.
pub fn boundingRect(list: []const Rect) Rect {
    // Step 2: "If list is empty return a DOMRect object whose x, y, width
    // and height members are zero."
    if (list.len == 0) return .{ .x = 0, .y = 0, .width = 0, .height = 0 };
    // (One is as large as it is, to the last digit, wherever it stands: a page asks whether two boxes are as high as one another.)
    if (list.len == 1 and list[0].width >= 0 and list[0].height >= 0) return list[0];

    // Step 3: "If all rectangles in list have zero width or height, return
    // the first rectangle in list."
    // Step 4: "Otherwise, return a DOMRect object describing the smallest
    // rectangle that includes all of the rectangles in list of which the
    // height or width is not zero" - the rectangles step 3 did not set aside,
    // as Blink's Range::BoundingRect unions them (chromium/chromium 1509ea574,
    // third_party/blink/renderer/core/dom/range.cc: gfx::RectF::Union skips
    // an empty rect, and an all-empty list answers its first). A DOMRect's edges are
    // min/max(x, x + width) and min/max(y, y + height) (Geometry Interfaces
    // 1, DOMRectReadOnly left/right/top/bottom), so a renderer's negative
    // width or height still spans its real extent.
    var left: f64 = std.math.inf(f64);
    var top: f64 = std.math.inf(f64);
    var right: f64 = -std.math.inf(f64);
    var bottom: f64 = -std.math.inf(f64);
    var any = false;
    for (list) |rect| {
        if (rect.width == 0 or rect.height == 0) continue;
        any = true;
        left = @min(left, @min(rect.x, rect.x + rect.width));
        right = @max(right, @max(rect.x, rect.x + rect.width));
        top = @min(top, @min(rect.y, rect.y + rect.height));
        bottom = @max(bottom, @max(rect.y, rect.y + rect.height));
    }
    if (!any) return list[0];
    return .{ .x = left, .y = top, .width = right - left, .height = bottom - top };
}
