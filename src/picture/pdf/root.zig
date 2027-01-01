//! A document of display lists (GitHub #717): PDF as ISO 32000-2 has it, written from its first byte to its last without going back.
//!
//! What the others count on is in this file: `write`, what a page is (`Page`, `Part`), and what may be said besides (`Options`).
//!
//! | File | What |
//! |---|---|
//! | file.zig | objects, streams, cross references, numbers and texts as a PDF has them |
//! | content.zig | one stream of drawing: colours, clips, and what it uses |
//! | player.zig | a display list as such streams |
//! | shapes.zig | rectangles, round corners and paths; what is on whole pixels |
//! | gradients.zig, tiles.zig | what a shape is filled with |
//! | pictures.zig, jpeg.zig | pictures, and files of them that go in as they are |
//! | sheets.zig | layers, masks, shadows, and what only a picture can show |
//! | letters.zig | texts: which letters of which font, where, and what they say |
//! | truetype.zig | a font file with the used letters alone, made of their outlines |
//! | lines.zig | in which order the texts of a line are written |
//! | document.zig | links, places, headings, title, language |
//!
//! WHAT A FONT IS THERE. A font of the page is a stranger's file. None of its bytes go into the document: the used letters are read as outlines (`glyphs`), and a new
//! small font is made of those, of one kind for all. So a damaged font makes no damaged document, a variable
//! one is there as it stands on its axes, and what is made bolder is so in every reader. What goes is the font's hinting, which a page on paper does not need.
//!
//! WHERE THE NUMBERS ARE. All that is drawn is written in CSS pixels of the paper, y down, with every matrix of the list done already: one matrix at the start of each page makes
//! PDF's points of that, a form (a layer) has the page's own numbers, and what is on whole pixels in the list has short ones.

const std = @import("std");
const dl = @import("display_list");
const Allocator = std.mem.Allocator;

/// A sheet of paper and what is on it.
pub const Page = struct {
    /// In CSS pixels, 96 to the inch: Letter is 816 by 1056.
    width: f32,
    height: f32,
    /// One after the other, the later over the earlier: the page's part of the document, and what is around it.
    parts: []const Part,
    /// By how many degrees it is shown turned, clockwise: 0, 90, 180 or 270.
    turn: u16 = 0,

    pub const max_size = 14400.0 / 0.75;
};

/// Some of a list, somewhere on the paper. Nothing of it is seen outside of there.
pub const Part = struct {
    list: *const dl.List,
    /// What of the list, in its own pixels. Null: all of it.
    area: ?dl.Rect = null,
    /// Where the corner of that is on the paper, and how much larger it is there.
    x: f32 = 0,
    y: f32 = 0,
    scale: f32 = 1,
};

/// What draws the parts that PDF has no way to say (a projection, a blur) as pixels: `raster.draw` with a few lines around it.
pub const Drawing = struct {
    /// The corner of the picture in the list, in its pixels.
    x: f64,
    y: f64,
    /// In the picture's own pixels.
    width: u32,
    height: u32,
    /// How many of those a pixel of the list has.
    scale: f64,
};
/// `width * height * 4` bytes, red, green, blue and alpha, not multiplied with it, with nothing under what the list has. The writer frees them.
pub const Draw = *const fn (Allocator, *const dl.List, Drawing) Allocator.Error![]u8;

/// A page that another process has: the list of the `frame` command with this id.
pub const Framed = struct { id: [2]u32, list: *const dl.List };

/// A line of the document's table of contents, which a reader shows beside it.
pub const Heading = struct {
    text: []const u8,
    /// 1 to 6. One that is deeper than the one before is under it.
    level: u32,
    /// Which page, from 0, and how far down that, in its pixels.
    page: u32,
    y: f32,
};

pub const Options = struct {
    /// Null: what the first list says that has one.
    title: ?[]const u8 = null,
    language: ?[]const u8 = null,
    /// When it was made: seconds since 1970, UTC. Null: the file does not say, and the same lists are the same bytes always.
    created: ?i64 = null,
    /// Null: what PDF cannot say is left out.
    draw: ?Draw = null,
    /// How many pixels a CSS pixel has in the pictures that `draw` makes.
    density: f32 = 2,
    /// How many pixels all pictures that `draw` makes have together, but for a thousand of each. Each has a small part of what is left at most: those of a document of a few hundred pages are all as fine as `density`
    /// says, and those of one with ten thousand sheets become coarser, for a file and a time that somebody has.
    pixels: f64 = 1 << 30,
    /// How many pixels a CSS pixel has where a list puts something on whole ones (`Edges.snapped`, a line of text). A paper has none; this is as near as nobody sees, and keeps
    /// boxes that touch touching.
    grid: f32 = 4,
    /// How large the file may be: more is error.TooLarge.
    most_bytes: u64 = std.math.maxInt(u64),
    /// True from the moment on that nobody waits for the file any more: error.GivenUp is the answer then.
    given_up: ?*const std.atomic.Value(bool) = null,
    frames: []const Framed = &.{},
    /// Of a `Maker`: its sheets may have something below the page or above it.
    has_levels: bool = false,
    headings: []const Heading = &.{},
};

pub const Error = @import("file.zig").Error;

/// A document that is made sheet by sheet.
pub const Maker = @import("document.zig").Maker;

/// Writes the document that has `pages`, each list of which is a good one (`dl.check`), to `out`.
pub fn write(allocator: Allocator, out: *std.Io.Writer, pages: []const Page, options: Options) Error!void {
    return @import("document.zig").write(allocator, out, pages, options);
}

/// A page for each list, as large as the list is.
pub fn writeLists(allocator: Allocator, out: *std.Io.Writer, lists: []const dl.List, options: Options) Error!void {
    const pages = try allocator.alloc(Page, lists.len);
    defer allocator.free(pages);
    const parts = try allocator.alloc(Part, lists.len);
    defer allocator.free(parts);
    for (lists, pages, parts) |*list, *page, *part| {
        part.* = .{ .list = list };
        page.* = .{ .width = list.size.x, .height = list.size.y, .parts = part[0..1] };
    }
    return write(allocator, out, pages, options);
}

test {
    _ = @import("file.zig");
    _ = @import("content.zig");
    _ = @import("shapes.zig");
    _ = @import("tiles.zig");
    _ = @import("pictures.zig");
    _ = @import("jpeg.zig");
    _ = @import("truetype.zig");
    _ = @import("pdf_test.zig");
}
