//! How large the pictures are that a style sheet puts into a page, for its layout: an <image> among the `content` of a pseudo-element, and the
//! `list-style-image` of a list item as its marker (CSS Content 3 2, CSS Lists 3 3.3; GitHub #1708).
//!
//! The rendering step asks for them, as for every picture that a style names (resource_loading.zig), and keeps how large each is when it comes. A layout has
//! none before that, as in the browsers, and is told of the pseudo-elements that it found without theirs.

const std = @import("std");
const css = @import("css");
const invariant = @import("invariant");
const platform = @import("platform");
const runtime = @import("runtime");
const available_images = @import("available_images.zig");
const hooks = @import("hooks.zig");
const element_data = @import("../element_data.zig");
const image_sources = @import("../image_sources.zig");
const resource_loading = @import("resource_loading.zig");

const Allocator = std.mem.Allocator;
const hot = invariant.hot;
const Instance = runtime.Instance;
const Value = css.style_values.Value;
const Item = std.meta.Elem(@FieldType(css.style_values.Content, "items"));

const Found = union(enum) {
    picture: image_sources.Picture,
    /// A gradient or a color, which has no dimensions of its own (CSS Images 3 5.1).
    generated,
};

/// The natural size of `item`, an <image> in the computed `content` of the pseudo-element of `document` whose number is `reader` (dom.layout_source.idOf). Null for
/// one that "generat[es] nothing" (CSS Content 3 2): it did not come, or has not yet, as in Chrome 160 and Firefox 162, where Safari 27.3 keeps the place of a broken one.
///
/// So it is with a gradient, as in Firefox: by the text it would be 300 by 150 px, in Chrome it is as wide as its line and has nearly no height, and in Safari as wide
/// as that and held to its default ratio. (Every one of the three has it fill a pseudo-element of a size, which moves nothing.)
pub fn ofContent(document: *Instance, item: *const Item, reader: u64) Allocator.Error!?platform.NaturalSize {
    const found = found: {
        if (item.image) |image| break :found try find(document, image, 1, reader);
        for (item.resource_urls) |occurrence| {
            if (resource_loading.isSimpleImageOccurrence(item.text, occurrence.range)) break :found try fetched(document, occurrence, 1, reader);
        }
        return null;
    };
    return switch (found orelse return null) {
        .picture => |picture| picture.natural(),
        .generated => null,
    };
}

/// CSS Content 3 1.1: what an element of the computed style `computed` shows whose `content` is one picture, "a replaced element"; null for any other. Its alternative text is no part of it.
pub fn alone(computed: *const css.computed_style.ComputedStyle) callconv(hot) ?*const Item {
    const value = computed.at(.content);
    // (Asked of every style that a layout reads, of which nearly none says any.)
    return if (value.* == .content) aloneIn(value.content) else null;
}

noinline fn aloneIn(content: @FieldType(Value, "content")) ?*const Item {
    const items = if (content.alternate) |alternate| content.items[0..alternate] else content.items;
    return if (items.len == 1 and items[0].kind == .image) &items[0] else null;
}

/// Whether `element` shows the picture that is its `content`. A field to write in, a drawing or a frame shows what it shows without it, in Chrome 160, Firefox 162 and Safari 27.3; what one of the
/// three replaces is as the text has it, which speaks of every element: a button (Firefox), a box to tick (Chrome), a date (Chrome, Safari), a film (Chrome), an embed (Firefox).
pub fn isTakenBy(element: *Instance) bool {
    const data = element_data.of(element) orelse return true;
    return switch (data.name.namespace) {
        .svg => false,
        .html => !keeps_its_own.has(data.name.local_name) and (!std.mem.eql(u8, data.name.local_name, "input") or isTakenByInput(data)),
        else => true,
    };
}

const keeps_its_own = std.StaticStringMap(void).initComptime(.{ .{"canvas"}, .{"audio"}, .{"iframe"}, .{"textarea"}, .{"select"}, .{"fieldset"}, .{"meter"}, .{"progress"} });

fn isTakenByInput(data: element_data.View) bool {
    const its_type = data.findAttribute(null, "type") orelse return false;
    return for ([_][]const u8{ "image", "checkbox", "radio", "date", "month", "week", "time", "datetime-local" }) |one| {
        if (std.ascii.eqlIgnoreCase(its_type.value, one)) break true;
    } else false;
}

/// Whether the picture is there that is the shape of a float of `document`; `reader` hears of it when it comes.
pub fn isThere(document: *Instance, occurrence: css.style_values.ResourceUrl, reader: u64) Allocator.Error!bool {
    const engine = hooks.engineOf(document) orelse return false;
    return try resource_loading.sizeOfShape(engine.resourceState() orelse return false, occurrence, reader) != null;
}

/// The size of the marker that is `image`, the computed `list-style-image` of a list item, in letters of `em` px: "sized using the default sizing algorithm with no specified
/// size and a default object size of 1em square" (CSS Lists 3 3.3). Null where it is none, did not come or has not yet: the marker is as `list-style-type` says then.
///
/// (Only a drawing without a size shows that square, or a gradient. Chrome 160 and Firefox 162 have it half as large, and Safari 27.3 at 300 by 150 px.
/// APPROXIMATION: one that says its width or its height alone, and has no ratio, has the other as an img has it.)
pub fn ofMarker(document: *Instance, image: Value, em: f64, reader: u64) Allocator.Error!?platform.NaturalSize {
    const picture = switch ((try find(document, image, 1, reader)) orelse return null) {
        .picture => |picture| picture,
        .generated => image_sources.Picture{ .width = em, .height = em, .sizeless = true },
    };
    if (!picture.sizeless) return picture.natural();
    // CSS Images 3 5.3: a "contain constraint" against that square.
    const ratio = if (picture.ratio > 0) picture.ratio else 1;
    return .{ .has_width = true, .has_height = true, .width = em * @min(1, ratio), .height = em / @max(1, ratio) };
}

/// `resolution`: how many of the image's own pixels are in one px.
fn find(document: *Instance, image: Value, resolution: f64, reader: u64) Allocator.Error!?Found {
    return switch (css.image_values.view(image) orelse return null) {
        .url => |occurrence| fetched(document, occurrence, resolution, reader),
        .image_set => |set| {
            const chosen = resource_loading.chosenOf(document, set) orelse return null;
            return find(document, chosen.image, chosen.resolutionDppx() orelse 1, reader);
        },
        .gradient, .solid_color => .generated,
        // A computed light-dark() is what it chose. (APPROXIMATION: cross-fade() is no picture, whose own are not asked for either.)
        .none, .light_dark, .cross_fade, .standard_cross_fade, .other => null,
    };
}

/// CSS Images 4 2.4: "If the image reference is for a raster image, it also specifies the image's natural resolution". A drawing keeps its size then, as in Chrome 160 and
/// Safari 27.3 (Firefox 162 divides that too).
fn fetched(document: *Instance, occurrence: css.style_values.ResourceUrl, resolution: f64, reader: u64) Allocator.Error!?Found {
    const engine = hooks.engineOf(document) orelse return null;
    // (What is around a page on paper has the pictures that the page asked for, or none: resource_loading.askForPaper.)
    const is_printed = if (@import("engine.zig").placeOf(document)) |place| place.is_printed else false;
    const size = if (is_printed) (resource_loading.pictureOf(document, occurrence) orelse return null).size else (try resource_loading.sizeOfPicture(engine.resourceState() orelse return null, occurrence, reader)) orelse return null;
    var picture: image_sources.Picture = .ofSize(&size);
    if (!size.vector and resolution > 0) {
        picture.width /= resolution;
        picture.height /= resolution;
    }
    return .{ .picture = picture };
}
