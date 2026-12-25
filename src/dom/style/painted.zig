//! The properties that change how a box is painted and no box: what a rule for a state may
//! set without a layout hearing of the state (invalidation.zig `Moving`).
//!
//! Most rules for :hover, :active, :focus and :target set a colour, a shadow, an outline or a
//! cursor. The user agent's own sheet has such a rule for :focus-visible, so that every
//! focus() would make the layout read two styles again, only to find that no box is another
//! one (GitHub #1020). Blink, Gecko and WebKit each decide the same once the new style is
//! made, by comparing it with the old one (ComputedStyle::VisualInvalidationDiff,
//! nsStyleOutline::CalcDifference, RenderStyle::diff); a style is made here only when somebody
//! reads it, so the declarations are asked.
//!
//! A list of what is known to paint alone: a property that is not in it counts as one that a
//! layout reads, and so does a custom property, which may stand in any other.

const std = @import("std");
const css = @import("css");
const invariant = @import("invariant");
const layout_source = @import("../layout_source.zig");

const Longhand = css.properties.Longhand;

const longhands = [_]Longhand{
    .color,                  .background_color,        .background_image,           .background_position_x,      .background_position_y,
    .background_size,        .background_repeat,       .background_attachment,      .background_origin,          .background_clip,
    .background_blend_mode,  .border_top_color,        .border_right_color,         .border_bottom_color,        .border_left_color,
    .border_top_left_radius, .border_top_right_radius, .border_bottom_right_radius, .border_bottom_left_radius,  .outline_color,
    .outline_offset,         .outline_style,           .outline_width,              .box_shadow,                 .text_shadow,
    .text_decoration_line,   .text_decoration_style,   .text_decoration_color,      .text_decoration_thickness,  .text_decoration_skip_ink,
    .text_underline_offset,  .text_underline_position, .cursor,                     .caret_color,                .accent_color,
    .scrollbar_color,        .fill,                    .stroke,                     .stroke_opacity,             .fill_opacity,
    .user_select,            .transition_property,     .transition_duration,        .transition_timing_function, .transition_delay,
    .transition_behavior,
};

const Set = std.EnumSet(Longhand);

const set: Set = blk: {
    @setEvalBranchQuota(100_000);
    var out: Set = .empty;
    for (longhands) |l| {
        for (layout_source.layout_longhands ++ layout_source.effect_longhands ++ layout_source.transform_longhands) |read| if (read == l) @compileError("a layout reads " ++ @tagName(l) ++ ": it does not paint alone");
        out.insert(l);
    }
    break :blk out;
};

/// Whether every declaration of `block` sets a property that is painted alone.
pub fn isAllOf(block: *const css.declarations.DeclarationBlock) bool {
    // (Read before: sheet.zig RuleData.declarations.)
    invariant.assert(!block.kind.unread, @src());
    if (block.custom_count != 0) return false;
    for (block.entries.items) |*entry| switch (entry.*) {
        .typed => |*declaration| if (!set.contains(declaration.longhand)) return false,
        .custom => return false,
        // One that Crane does not know has no effect.
        .unparsed => {},
    };
    return true;
}

test "a rule that sets colours, a shadow and an outline paints alone; one length more, or a custom property, and it does not" {
    const allocator = std.testing.allocator;
    for ([_]struct { []const u8, bool }{
        .{ "", true },
        .{ "color: red; background: linear-gradient(red, blue) no-repeat; border-color: red; box-shadow: 0 0 1px red", true },
        .{ "outline: auto 1px -webkit-focus-ring-color; text-decoration: underline; cursor: pointer; transition: color 1s", true },
        .{ "color: var(--c); not-a-property: 1", true },
        // Where a box is seen, and what it holds (GitHub #513).
        .{ "color: red; transform: translateY(-2px)", false },
        .{ "filter: brightness(1.1)", false },
        .{ "will-change: transform", false },
        .{ "color: red; width: 1px", false },
        .{ "width: 1px; color: red", false },
        .{ "color: red; display: block", false },
        .{ "border: 1px solid red", false },
        .{ "margin-inline-start: 1px", false },
        .{ "opacity: 0.5", false },
        .{ "font-weight: bold", false },
        .{ "--c: red", false },
        .{ "all: unset", false },
    }) |case| {
        var block: css.declarations.DeclarationBlock = .init(allocator);
        defer block.deinit();
        try block.setCssText(.{ .allocator = allocator }, case[0]);
        std.testing.expectEqual(case[1], isAllOf(&block)) catch |err| {
            std.debug.print("{s}\n", .{case[0]});
            return err;
        };
    }
}
