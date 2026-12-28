//! In which colours a text has the letters of a font with palettes (CSS Fonts 4 9): `font-palette`, and the `@font-palette-values` rules that it names one of.

const std = @import("std");
const css = @import("css");
const platform = @import("platform");
const runtime = @import("runtime");
const box_picture = @import("box_picture");
const hooks = @import("style/hooks.zig");
const Rule = @import("style/rules.zig").Rule;

const Allocator = std.mem.Allocator;
const ComputedStyle = css.computed_style.ComputedStyle;
const Data = css.font_palette_descriptors.Data;
const Palette = platform.LayoutPalette;

/// What a text in `style` says of the fonts of `document`'s rules, by their families; empty for the font's own first palette. (TODO: `palette-mix()`.)
pub fn of(arena: Allocator, style: *const ComputedStyle, document: ?*runtime.Instance) Allocator.Error![]const Palette {
    switch (style.get(.font_palette)) {
        .keyword => |keyword| return switch (keyword) {
            .light => try arena.dupe(Palette, &.{.{ .base = .light }}),
            .dark => try arena.dupe(Palette, &.{.{ .base = .dark }}),
            else => &.{},
        },
        .text => |name| {
            var find: Find = .{ .arena = arena, .name = try css.tokenizer.decode(arena, name.bytes) };
            hooks.visitFeatureValues(document orelse return &.{}, &find, Find.visit) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else &.{};
            return if (find.failed) error.OutOfMemory else find.found.items;
        },
        else => return &.{},
    }
}

const Find = struct {
    arena: Allocator,
    name: []const u8,
    found: std.ArrayList(Palette) = .empty,
    layers: std.ArrayList(u16) = .empty,
    failed: bool = false,

    /// 9.2: "If there are multiple @font-palette-values rules with the same name for a family, the last one wins", of the strongest cascade layer.
    fn visit(context: *anyopaque, rule: *Rule, layer: u16) void {
        const self: *Find = @ptrCast(@alignCast(context));
        if (rule.data != .font_palette_values) return;
        const data = rule.data.font_palette_values;
        if (!std.mem.eql(u8, data.name, self.name)) return;
        self.take(data, layer) catch {
            self.failed = true;
        };
    }

    fn take(self: *Find, data: *const Data, layer: u16) Allocator.Error!void {
        // (A rule without `font-family` is for none.)
        const families = data.valuesOf(.font_family);
        if (families.len != 1 or families[0] != .font_family) return;
        var palette: Palette = .{};
        const base = data.valuesOf(.base_palette);
        if (base.len == 1) switch (base[0]) {
            .integer => |number| palette.number = std.math.lossyCast(u16, number),
            .keyword => |keyword| palette.base = if (keyword == .dark) .dark else .light,
            else => {},
        };
        const colours = data.valuesOf(.override_colors);
        const all = try self.arena.alloc(Palette.Colour, colours.len / 2);
        var count: usize = 0;
        for (0..all.len) |i| {
            const number = colours[2 * i];
            const colour = colours[2 * i + 1];
            if (number != .integer or colour != .color) continue;
            // ("override-colors ... only accepts absolute color values", 9.2.3: also one that is made of another.)
            const computed = try colour.color.resolveComputed(self.arena, .{});
            defer computed.release();
            all[count] = .{ .number = std.math.cast(u16, number.integer) orelse continue, .color = box_picture.color.of(computed.absolute() orelse continue) };
            count += 1;
        }
        palette.colours = all.ptr;
        palette.colour_count = @intCast(count);
        for (families[0].font_family.items) |family| {
            if (family != .named) continue;
            // (A rule is a script's to change.)
            palette.family = .from(try self.arena.dupe(u8, family.named.name));
            for (self.found.items, self.layers.items) |*other, *its| {
                if (!std.ascii.eqlIgnoreCase(other.family.slice(), family.named.name)) continue;
                if (layer >= its.*) {
                    other.* = palette;
                    its.* = layer;
                }
                break;
            } else {
                try self.found.append(self.arena, palette);
                try self.layers.append(self.arena, layer);
            }
        }
    }
};
