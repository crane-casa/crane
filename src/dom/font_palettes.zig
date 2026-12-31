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
const Color = @FieldType(Palette.Colour, "color");
const spaces = css.color_spaces;

/// What a text in `style` says of the fonts of `document`'s rules, by their families; empty for the font's own first palette.
pub fn of(arena: Allocator, style: *const ComputedStyle, document: ?*runtime.Instance) Allocator.Error![]const Palette {
    return said(arena, style.get(.font_palette), document);
}

fn said(arena: Allocator, value: css.style_values.Value, document: ?*runtime.Instance) Allocator.Error![]const Palette {
    switch (value) {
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
        .palette_mix => |mix| {
            const weights = try mix.weights(arena);
            const parts = try arena.alloc(Palette.Mix.Part, weights.len);
            var all: f64 = 0;
            for (parts, weights, mix.entries) |*part, weight, entry| {
                const its = try said(arena, entry.palette, document);
                part.* = .{ .palettes = its.ptr, .palette_count = @intCast(its.len), .weight = weight };
                all += weight;
            }
            const method = try arena.create(Method);
            method.* = mix.method;
            const made = try arena.create(Palette.Mix);
            // CSS Color 5 3.2: "If the sum of the percentages is less than 100% ... the alpha component is multiplied with it."
            made.* = .{ .parts = parts.ptr, .part_count = @intCast(parts.len), .alpha = @floatCast(@min(all, 100) / 100), .context = method, .blend = blend };
            return arena.dupe(Palette, &.{.{ .mix = made }});
        },
        else => return &.{},
    }
}

const Method = @FieldType(css.font_palette_values.Mix, "method");

/// Two colours of the same number, mixed as color-mix() does it (CSS Fonts 4 9.1).
fn blend(context: *const anyopaque, one: Color, other: Color, share: f64) callconv(.c) Color {
    const method: *const Method = @ptrCast(@alignCast(context));
    return shown(spaces.interpolate(parted(one), parted(other), method.space, method.hue, share));
}

fn parted(color: Color) spaces.Components {
    return .{ .space = .srgb, .channels = .{ color.red, color.green, color.blue }, .alpha = color.alpha };
}

fn shown(mixed: spaces.Components) Color {
    const channels = spaces.shownInSrgb(mixed);
    return .{ .red = @floatCast(channels[0]), .green = @floatCast(channels[1]), .blue = @floatCast(channels[2]), .alpha = @floatCast(mixed.channel(3)) };
}

/// `value`, an integer or how it is worked out. (A length in it is by the initial values, as in any rule that is on no element: CSS Values 4 6.1.1.)
fn integerOf(arena: Allocator, value: css.style_values.Value) Allocator.Error!?i64 {
    switch (value) {
        .integer => |number| return number,
        .calculation => |expression| {
            const known = try expression.compute(arena, .{});
            defer known.unref();
            return std.math.lossyCast(i64, (known.computedNumber() orelse return null).value);
        },
        else => return null,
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
            .integer, .calculation => if (try integerOf(self.arena, base[0])) |number| {
                palette.number = std.math.lossyCast(u16, number);
            },
            .keyword => |keyword| palette.base = if (keyword == .dark) .dark else .light,
            else => {},
        };
        const colours = data.valuesOf(.override_colors);
        const all = try self.arena.alloc(Palette.Colour, colours.len / 2);
        var count: usize = 0;
        for (0..all.len) |i| {
            const number = colours[2 * i];
            const colour = colours[2 * i + 1];
            if (colour != .color) continue;
            // ("override-colors ... only accepts absolute color values", 9.2.3: also one that is made of another.)
            const computed = try colour.color.resolveComputed(self.arena, .{});
            defer computed.release();
            all[count] = .{ .number = std.math.cast(u16, (try integerOf(self.arena, number)) orelse continue) orelse continue, .color = box_picture.color.of(computed.absolute() orelse continue) };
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
