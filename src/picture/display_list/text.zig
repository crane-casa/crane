//! A display list as lines of text: one for each command, what is in a transform, a clip or a layer further in. For who looks at one, and for a test that says what a page's
//! list is. Nobody reads it back.
//!
//!     size 200 100
//!     transform 1 0 0 1 10 20
//!       fill_rect 0 0 50 20 #ff0000
//!       glyphs font 0 size 16 #000000 "AO" 1@10,30 2@22,30

const std = @import("std");
const root = @import("root.zig");
const List = root.List;
const Writer = std.Io.Writer;

pub fn write(list: *const List, out: *Writer) Writer.Error!void {
    try out.print("size {d} {d}\n", .{ list.size.x, list.size.y });
    if (list.title.len != 0) try out.print("title \"{s}\"\n", .{list.textOf(list.title)});
    if (list.language.len != 0) try out.print("language \"{s}\"\n", .{list.textOf(list.language)});
    for (list.tables.places) |*place| try out.print("place \"{s}\" {d} {d}\n", .{ list.textOf(place.name), place.at.x, place.at.y });
    for (list.images, 0..) |*image, i| try out.print("picture {d}: {d} x {d}{s}{s}\n", .{ i, image.width, image.height, if (image.is_opaque) " opaque" else "", if (image.encoding == .jpeg) " jpeg" else "" });
    for (list.fonts, 0..) |*font, i| {
        try out.print("font {d}: {d} bytes", .{ i, font.data.len });
        for (root.some(list.tables.axes, font.axes)) |*axis| try out.print(" {s} {d}", .{ &axis.tag, axis.value });
        try out.writeByte('\n');
    }
    for (list.tables.patterns, 0..) |*pattern, i| {
        try out.print("pattern {d}: tile", .{i});
        try numbers(out, pattern.tile);
        if (pattern.step.x != 0 or pattern.step.y != 0) {
            try out.writeAll(" step");
            try numbers(out, pattern.step);
        }
        try matrix(out, &pattern.matrix);
        try out.writeByte('\n');
        try commands(list, pattern.commands, 1, out);
    }
    for (list.tables.steps, 0..) |*step, i| {
        try out.print("step {d}: {s} of {d}, {d} {s}", .{ i, @tagName(step.op), step.in, step.in2, @tagName(step.mode) });
        try numbers(out, step.region);
        for (step.numbers) |n| try out.print(" {d}", .{n});
        for (root.some(list.tables.numbers, step.more)) |n| try out.print(" {d}", .{n});
        try out.writeByte('\n');
    }
    try commands(list, list.main, 0, out);
}

fn commands(list: *const List, range: root.Range, from: usize, out: *Writer) Writer.Error!void {
    var depth = from;
    for (list.commandsOf(range)) |command| {
        if (command.op == .pop) {
            depth -= 1;
            continue;
        }
        try out.splatByteAll(' ', 2 * depth);
        try out.writeAll(@tagName(command.op));
        try one(list, list.item(command), out);
        try out.writeByte('\n');
        if (command.op.holds()) depth += 1;
    }
}

fn one(list: *const List, item: root.Item, out: *Writer) Writer.Error!void {
    const t = &list.tables;
    switch (item) {
        .transform => |m| try numbers(out, m.*),
        .projection => |p| try numbers(out, p.*),
        .clip_rect => |clip| {
            try shape(out, &clip.shape);
            try edges(out, clip.edges);
        },
        .clip_path => |clip| {
            try path(list, clip.path, out);
            if (clip.rule == .evenodd) try out.writeAll(" evenodd");
        },
        .layer => |layer| {
            try numbers(out, layer.bounds);
            if (layer.opacity != 1) try out.print(" opacity {d}", .{layer.opacity});
            if (layer.mode != .normal) try out.print(" {s}", .{@tagName(layer.mode)});
            for (root.some(t.filters, layer.filters)) |*filter| try filterOf(out, filter);
            if (layer.root != .is) try out.print(" {s}", .{@tagName(layer.root)});
            if (layer.backdrop_filters.len != 0) {
                try out.writeAll(" backdrop");
                try shape(out, &layer.behind);
            }
            for (root.some(t.filters, layer.backdrop_filters)) |*filter| try filterOf(out, filter);
        },
        .pop => {},
        .fill_rect => |fill| {
            try numbers(out, fill.rect);
            try paint(list, &fill.paint, out);
            try edges(out, fill.edges);
        },
        .fill_round_rect => |fill| {
            try shape(out, &fill.shape);
            try paint(list, &fill.paint, out);
        },
        .fill_ring => |fill| {
            try shape(out, &fill.outer);
            try out.writeAll(" but");
            try shape(out, &fill.inner);
            try paint(list, &fill.paint, out);
        },
        .fill_path => |fill| {
            try path(list, fill.path, out);
            try paint(list, &fill.paint, out);
            if (fill.rule == .evenodd) try out.writeAll(" evenodd");
        },
        .stroke_path => |stroke| {
            try path(list, stroke.path, out);
            try paint(list, &stroke.paint, out);
            try out.print(" width {d}", .{stroke.width});
            if (stroke.cap != .butt) try out.print(" cap {s}", .{@tagName(stroke.cap)});
            if (stroke.join != .miter) try out.print(" join {s}", .{@tagName(stroke.join)}) else if (stroke.miter_limit != 10) try out.print(" miter {d}", .{stroke.miter_limit});
            if (stroke.dashes.len != 0) {
                try out.writeAll(" dashes");
                for (root.some(t.numbers, stroke.dashes)) |dash| try out.print(" {d}", .{dash});
                if (stroke.dash_offset != 0) try out.print(" from {d}", .{stroke.dash_offset});
            }
        },
        .image => |image| {
            try out.print(" {d}", .{image.image});
            const whole = &list.images[image.image];
            if (!std.meta.eql(image.source, root.Rect{ .width = @floatFromInt(whole.width), .height = @floatFromInt(whole.height) })) {
                try out.writeAll(" of");
                try numbers(out, image.source);
            }
            try out.writeAll(" at");
            try numbers(out, image.target);
            if (image.sampling == .nearest) try out.writeAll(" nearest");
            try edges(out, image.edges);
            if (image.opacity != 1) try out.print(" opacity {d}", .{image.opacity});
        },
        .glyphs => |run| {
            try out.print(" font {d} size {d}", .{ run.font, run.size });
            try paint(list, &run.paint, out);
            if (run.embolden != 0) try out.print(" bolder {d}", .{run.embolden});
            if (run.slant != 0) try out.print(" slant {d}", .{run.slant});
            if (run.outline != 0) try out.print(" outline {d}", .{run.outline});
            if (run.text.len != 0) try out.print(" \"{s}\"", .{list.textOf(run.text)});
            for (root.some(t.glyph_ids, run.glyphs), root.some(t.glyph_places, run.glyphs)) |id, at| try out.print(" {d}@{d},{d}", .{ id, at.x, at.y });
        },
        .shadow => |shadow| {
            try shape(out, &shadow.shape);
            try out.writeAll(if (shadow.inset == .yes) " inset in" else " around");
            try shape(out, &shadow.box);
            try color(out, shadow.color);
            try out.print(" sigma {d}", .{shadow.sigma});
        },
        .link => |link| {
            try numbers(out, link.rect);
            try out.print(" \"{s}\"", .{list.textOf(link.target)});
        },
        .frame => |frame| {
            try numbers(out, frame.rect);
            try out.print(" page {d} {d}", .{ frame.id[0], frame.id[1] });
        },
    }
}

/// All numbers of an entry that has nothing else, one after the other.
fn numbers(out: *Writer, value: anytype) Writer.Error!void {
    switch (@typeInfo(@TypeOf(value))) {
        .float => try out.print(" {d}", .{value}),
        .array => for (value) |n| try numbers(out, n),
        .@"struct" => |info| inline for (info.field_names) |name| try numbers(out, @field(value, name)),
        else => comptime unreachable,
    }
}

fn matrix(out: *Writer, m: *const root.Matrix) Writer.Error!void {
    if (std.meta.eql(m.*, root.Matrix.identity)) return;
    try out.writeAll(" matrix");
    try numbers(out, m.*);
}

fn edges(out: *Writer, how: root.Edges) Writer.Error!void {
    if (how == .exact) try out.writeAll(" exact");
}

fn shape(out: *Writer, of: *const root.RoundRect) Writer.Error!void {
    try numbers(out, of.rect);
    if (!of.isRound()) return;
    try out.writeAll(" round");
    for (of.radii) |r| if (r.x == r.y) try out.print(" {d}", .{r.x}) else try out.print(" {d}/{d}", .{ r.x, r.y });
}

fn path(list: *const List, index: u32, out: *Writer) Writer.Error!void {
    const of = &list.tables.paths[index];
    var points = root.some(list.tables.points, of.points);
    for (root.some(list.tables.verbs, of.verbs)) |verb| {
        try out.writeAll(switch (verb) {
            .move => " M",
            .line => " L",
            .quad => " Q",
            .cubic => " C",
            .close => " Z",
            _ => " ?",
        });
        for (points[0..verb.points()]) |p| try numbers(out, p);
        points = points[verb.points()..];
    }
}

fn paint(list: *const List, with: *const root.Paint, out: *Writer) Writer.Error!void {
    switch (with.kind) {
        .color => return color(out, with.color),
        .pattern => try out.print(" pattern {d}", .{with.index}),
        .gradient => {
            const g = &list.tables.gradients[with.index];
            try out.print(" {s}", .{@tagName(g.kind)});
            switch (g.kind) {
                .linear => {
                    try numbers(out, g.from);
                    try numbers(out, g.to);
                },
                .radial => {
                    try numbers(out, .{ .from = g.from, .r = g.from_radius });
                    try numbers(out, .{ .to = g.to, .r = g.to_radius });
                },
                .conic => {
                    try numbers(out, g.from);
                    try out.print(" from {d}", .{g.angle});
                },
                _ => {},
            }
            if (g.spread != .pad) try out.print(" {s}", .{@tagName(g.spread)});
            if (g.premultiplied == .no) try out.writeAll(" plain");
            try matrix(out, &g.matrix);
            try out.writeAll(" (");
            for (root.some(list.tables.stops, g.stops), 0..) |stop, i| {
                if (i != 0) try out.writeByte(',');
                try color(out, stop.color);
                try out.print(" {d}", .{stop.offset});
            }
            try out.writeAll(" )");
        },
        _ => {},
    }
    if (with.color.alpha != 1) try out.print(" opacity {d}", .{with.color.alpha});
}

fn color(out: *Writer, c: root.Color) Writer.Error!void {
    var bytes: [3]u8 = undefined;
    const plain = for ([_]f32{ c.red, c.green, c.blue }, &bytes) |part, *byte| {
        const n = @round(part * 255);
        if (!(n >= 0 and n <= 255) or @abs(n / 255 - part) > 1e-6) break false;
        byte.* = @intFromFloat(n);
    } else true;
    if (plain) try out.print(" #{x:0>2}{x:0>2}{x:0>2}", .{ bytes[0], bytes[1], bytes[2] }) else try out.print(" srgb {d} {d} {d}", .{ c.red, c.green, c.blue });
    if (c.alpha != 1) try out.print("/{d}", .{c.alpha});
}

fn filterOf(out: *Writer, filter: *const root.Filter) Writer.Error!void {
    if (filter.kind == .steps) return out.print(" steps {d} from {d}", .{ filter.steps.len, filter.steps.start });
    try out.print(" {s}", .{@tagName(filter.kind)});
    const used: usize = switch (filter.kind) {
        .blur => 2,
        .drop_shadow => 8,
        else => 20,
    };
    for (filter.numbers[0..used]) |n| try out.print(" {d}", .{n});
}

test "a list is said in lines" {
    const testing = std.testing;
    var b: root.Builder = .init(testing.allocator);
    defer b.deinit();
    b.title = try b.textOf("A title");
    try b.add(.transform, .translation(10, 20));
    try b.add(.fill_rect, .{ .rect = .of(0, 0, 50.5, 20), .paint = .of(.hex(0xFF8000)) });
    try b.add(.clip_rect, .{ .shape = .{ .rect = .of(1, 2, 3, 4), .radii = .{ .{ .x = 1, .y = 1 }, .{}, .{ .x = 1, .y = 2 }, .{} } } });
    const paint_with = try b.gradient(.{ .kind = .linear, .to = .{ .x = 50 }, .spread = .repeat }, &.{ .{ .offset = 0, .color = .black }, .{ .offset = 1, .color = .withAlpha(.white, 0.5) } }, 0.25);
    try b.beginPath();
    try b.moveTo(0, 0);
    try b.quadTo(.{ .x = 1, .y = 2 }, .{ .x = 3, .y = 4 });
    try b.close();
    try b.add(.fill_path, .{ .path = try b.endPath(), .paint = paint_with, .rule = .evenodd });
    try b.pop();
    try b.pop();
    try b.add(.link, .{ .rect = .of(1, 1, 2, 2), .target = try b.textOf("https://example.com/") });
    var owned = try b.finish(.{ .x = 200, .y = 100 });
    defer owned.deinit();
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try write(&owned.list, &out.writer);
    try testing.expectEqualStrings(
        \\size 200 100
        \\title "A title"
        \\transform 1 0 0 1 10 20
        \\  fill_rect 0 0 50.5 20 #ff8000
        \\  clip_rect 1 2 3 4 round 1 0 1/2 0
        \\    fill_path M 0 0 Q 1 2 3 4 Z linear 0 0 50 0 repeat ( #000000 0, #ffffff/0.5 1 ) opacity 0.25 evenodd
        \\link 1 1 2 2 "https://example.com/"
        \\
    , out.written());
}
