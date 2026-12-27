//! What is to be seen of a box, from its style: its shadows, backgrounds, borders and outline, and what is in it as a group is seen through - written into a display list
//! (GitHub #717). (CSS Backgrounds 3, Borders 4, Images 4, UI 4, Filter Effects 1, Compositing 1.)
//!
//! It knows computed styles (src/css) and where a box is, and no document: whose style it is, which element has the background of the page and what picture is behind an
//! address is the caller's to know (src/dom/box_paint.zig; `Pictures`). So it compiles and is tested in seconds, as the other parts of a picture are.
//!
//! All of it is asked for when a picture is made, and nothing is kept.

const std = @import("std");
const css = @import("css");
const dl = @import("display_list");
const shapes = @import("shapes.zig");
const borders = @import("borders.zig");
const backgrounds = @import("backgrounds.zig");
const images = @import("images.zig");
const effects = @import("effects.zig");
const shadows = @import("shadows.zig");

const Allocator = std.mem.Allocator;
const ComputedStyle = css.computed_style.ComputedStyle;

pub const Error = error{ OutOfMemory, TooLarge };
pub const Box = shapes.Box;
pub const Sides = shapes.Sides;
pub const Pictures = images.Pictures;
pub const Picture = images.Picture;
pub const color = @import("colors.zig");
pub const lengths = @import("lengths.zig");
/// The strokes of borders, outlines and lines under a text.
pub const lines = @import("lines.zig");

/// Who asks: for one box, or a piece of it.
pub const Asked = struct {
    style: *const ComputedStyle,
    box: Box,
    to: *dl.Builder,
    /// What the answer needs, and nobody frees by itself.
    scratch: Allocator,
    pictures: Pictures = .none,

    /// Outer shadows, backgrounds, inner shadows, borders (CSS Backgrounds 3 7.1, CSS 2.2 E.2). With `background` where it is not painted elsewhere (`canvas`).
    pub fn decorations(self: *const Asked, background: bool) Error!void {
        const is_cut = try self.box.cut(self.to);
        const own = try shapes.Shapes.of(self);
        try shadows.outer(self, &own);
        if (background) try backgrounds.box(self, &own);
        try shadows.inner(self, &own);
        try borders.box(self, &own);
        if (is_cut) try self.to.pop();
    }

    /// The background of the page, on all of `canvas`, placed by the root's box (CSS Backgrounds 3 2.11.1), which `box` is.
    pub fn canvas(self: *const Asked, all: dl.Rect) Error!void {
        return backgrounds.canvas(self, all);
    }

    pub fn outline(self: *const Asked) Error!void {
        return borders.outline(self);
    }

    /// What all that is in the box's stacking context is seen through: how many commands it opened. A clip path is the caller's.
    pub fn group(self: *const Asked) Error!u32 {
        return effects.open(self);
    }
};

test {
    _ = @import("box_test.zig");
}
