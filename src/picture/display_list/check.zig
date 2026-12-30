//! Whether a list is a good one: whether every index is of something, every number is one, every name is known, and all that is opened is closed. Asked of every list
//! that comes from a file or from another process, once: who reads the list afterwards asks nothing of the kind.

const std = @import("std");
const root = @import("root.zig");
const List = root.List;
const Range = root.Range;

pub const Bad = error{BadList};

pub fn check(list: *const List) Bad!void {
    if (faultOf(list) != null) return error.BadList;
}

fn stepsFault(list: *const List, filter: *const root.Filter) ?[]const u8 {
    const t = &list.tables;
    if (!isIn(filter.steps, t.steps.len) or filter.steps.len == 0) return "a filter without its steps";
    for (root.some(t.steps, filter.steps), 0..) |*step, i| {
        for ([_]i32{ step.in, step.in2 }) |in| if (in < root.FilterStep.from_nothing or in >= @as(i64, @intCast(i))) return "a step of a filter that takes what is not there yet";
        if (!isRect(&step.region) or !isIn(step.more, t.numbers.len)) return "a step of a filter without its numbers";
        const n = &step.numbers;
        const more = root.some(t.numbers, step.more);
        switch (step.op) {
            .blur, .morphology => if (n[0] < 0 or n[1] < 0) return "a negative blur",
            .transfer => {
                var at: usize = 0;
                for (0..4) |_| {
                    if (at + 2 > more.len or !(more[at] >= 0 and more[at] <= 4) or !(more[at + 1] >= 0 and more[at + 1] <= 4096)) return "a transfer function that is none";
                    const count: usize = @intFromFloat(more[at + 1]);
                    const least: usize = switch (@as(u8, @intFromFloat(more[at]))) {
                        3 => 2,
                        4 => 3,
                        else => 0,
                    };
                    at += 2 + count;
                    if (at > more.len or count < least) return "a transfer function that is none";
                }
            },
            .turbulence => if (n[0] < 0 or n[1] < 0 or !(n[2] >= 0 and n[2] <= 64)) return "a noise that is none",
            .displacement => if (!isChannel(n[1]) or !isChannel(n[2])) return "a channel that is none",
            .convolve => {
                if (!(n[0] >= 1 and n[0] <= 1024 and n[1] >= 1 and n[1] <= 1024) or @floor(n[0]) != n[0] or @floor(n[1]) != n[1]) return "a kernel of no size";
                if (@as(usize, @intFromFloat(n[0])) * @as(usize, @intFromFloat(n[1])) != more.len or n[4] == 0) return "a kernel of another size";
                if (!(n[2] >= 0 and n[2] < n[0] and n[3] >= 0 and n[3] < n[1])) return "a kernel without a middle";
            },
            .image => if (!(n[0] >= 0 and n[0] < @as(f32, @floatFromInt(list.images.len))) or n[3] < 0 or n[4] < 0) return "a picture that is not there",
            .pattern => if (!(n[0] >= 0 and n[0] < @as(f32, @floatFromInt(t.patterns.len))) or @floor(n[0]) != n[0]) return "a pattern that is not there",
            .tile => if (n[2] < 0 or n[3] < 0) return "a tile that is none",
            else => {},
        }
    }
    return null;
}

fn isChannel(n: f32) bool {
    return n == 0 or n == 1 or n == 2 or n == 3;
}

/// What is wrong with `list`, if anything is.
pub fn faultOf(list: *const List) ?[]const u8 {
    const t = &list.tables;
    if (!(isGood(list.size) and list.size.x > 0 and list.size.y > 0)) return "a picture of no size";
    // Each entry by itself: every number finite, every name one that there is.
    inline for (@typeInfo(root.Tables).@"struct".field_names) |name| {
        const Of = std.meta.Elem(@FieldType(root.Tables, name));
        if (Of != root.Command and Of != u8 and Of != u16 and Of != u32) for (@field(t, name)) |*entry| if (!isGood(entry.*)) return "a number or a name that is none in " ++ name;
    }
    if (!std.unicode.utf8ValidateSlice(t.text)) return "a text that is no UTF-8";
    if (!isText(list, list.title) or !isText(list, list.language)) return "a title or a language that is not there";
    // What an entry names.
    for (t.paths) |*path| if (pathFault(list, path)) |fault| return fault;
    for (t.gradients) |*gradient| {
        if (!isIn(gradient.stops, t.stops.len) or gradient.stops.len == 0) return "a gradient without stops";
        var last: f32 = 0;
        for (root.some(t.stops, gradient.stops)) |stop| {
            if (stop.offset < last or stop.offset > 1) return "stops out of order";
            last = stop.offset;
        }
        if (gradient.from_radius < 0 or gradient.to_radius < 0) return "a negative radius";
    }
    for (t.clip_rect) |*clip| if (!isShape(&clip.shape)) return "a clip that is no rectangle";
    for (t.clip_path) |*clip| if (clip.path >= t.paths.len) return "a clip without a path";
    for (t.layer) |*layer| {
        if (!isRect(&layer.bounds) or layer.opacity < 0 or layer.opacity > 1) return "a layer of no size, or an opacity that is none";
        if (!isShape(&layer.behind)) return "a layer before no rectangle";
        if (!isIn(layer.filters, t.filters.len) or !isIn(layer.backdrop_filters, t.filters.len)) return "a layer without its filters";
    }
    for (t.filters) |*filter| switch (filter.kind) {
        .blur => if (filter.numbers[0] < 0 or filter.numbers[1] < 0) return "a negative blur",
        .drop_shadow => if (filter.numbers[2] < 0) return "a negative blur",
        .steps => if (stepsFault(list, filter)) |fault| return fault,
        else => {},
    };
    for (t.fill_rect) |*fill| if (!isRect(&fill.rect) or !isPaint(list, &fill.paint)) return "a rectangle, or its paint, that is none";
    for (t.fill_round_rect) |*fill| if (!isShape(&fill.shape) or !isPaint(list, &fill.paint)) return "a round rectangle, or its paint, that is none";
    for (t.fill_ring) |*fill| if (!isShape(&fill.outer) or !isShape(&fill.inner) or !isPaint(list, &fill.paint)) return "a ring, or its paint, that is none";
    for (t.fill_path) |*fill| if (fill.path >= t.paths.len or !isPaint(list, &fill.paint)) return "a path, or its paint, that is none";
    for (t.stroke_path) |*stroke| {
        if (stroke.path >= t.paths.len or !isPaint(list, &stroke.paint)) return "a path, or its paint, that is none";
        if (stroke.width < 0 or stroke.miter_limit < 0) return "a negative width";
        if (!isIn(stroke.dashes, t.numbers.len) or stroke.dashes.len % 2 != 0) return "dashes that are not there";
        var sum: f32 = 0;
        for (root.some(t.numbers, stroke.dashes)) |dash| {
            if (dash < 0) return "a negative dash";
            sum += dash;
        }
        if (stroke.dashes.len != 0 and !(sum > 0 and std.math.isFinite(sum))) return "dashes of no length";
    }
    for (t.image) |*image| if (image.image >= list.images.len or !isRect(&image.source) or !isRect(&image.target) or image.opacity < 0 or image.opacity > 1) return "a picture that is not there";
    for (t.glyphs) |*run| {
        if (run.font >= list.fonts.len or !isPaint(list, &run.paint)) return "letters without a font";
        if (run.size < 0 or run.outline < 0) return "letters of a negative size";
        if (!isIn(run.glyphs, t.glyph_ids.len) or !isIn(run.glyphs, t.glyph_places.len) or !isIn(run.glyphs, t.glyph_text.len)) return "letters that are not there";
        if (!isText(list, run.text)) return "letters of a text that is not there";
        for (root.some(t.glyph_text, run.glyphs)) |at| if (at > run.text.len or (at < run.text.len and isInside(t.text[run.text.start + at]))) return "a letter that shows no character";
    }
    for (t.shadow) |*shadow| if (!isShape(&shadow.shape) or !isShape(&shadow.box) or shadow.sigma < 0) return "a shadow that is none";
    for (t.link) |*link| if (!isRect(&link.rect) or !isText(list, link.target)) return "a link to nowhere";
    for (t.frame) |*frame| if (!isRect(&frame.rect)) return "a frame of no size";
    for (t.places) |*place| if (!isText(list, place.name)) return "a place without its name";
    for (list.images) |*image| {
        if (image.width == 0 or image.height == 0 or @as(u128, image.width) * image.height * 4 != image.pixels.len) return "a picture without its pixels";
        if (std.enums.tagName(root.Encoding, image.encoding) == null or (image.encoding == .none) != (image.encoded.len == 0)) return "a picture without its file";
    }
    for (list.fonts) |*font| if (font.data.len == 0 or !isIn(font.axes, t.axes.len)) return "a font without its file";
    // The commands, those of each pattern and the picture's: with none in two of them, no list is longer to read than it is.
    var end: u32 = 0;
    for (t.patterns, 0..) |*pattern, i| {
        if (!isRect(&pattern.tile) or pattern.step.x < 0 or pattern.step.y < 0) return "a tile of no size";
        if (pattern.level == 0 or pattern.level > root.max_pattern_level) return "patterns too deep in one another";
        if (pattern.commands.start != end or !isIn(pattern.commands, t.commands.len)) return "a pattern without its commands";
        end += pattern.commands.len;
        if (commandsFault(list, pattern.commands, i, pattern.level)) |fault| return fault;
    }
    if (list.main.start != end or !isIn(list.main, t.commands.len) or end + list.main.len != t.commands.len) return "a list without its commands";
    return commandsFault(list, list.main, t.patterns.len, root.max_pattern_level + 1);
}

/// `patterns` are those that may be used there, of a level under `level`.
fn commandsFault(list: *const List, range: Range, patterns: usize, level: u32) ?[]const u8 {
    const t = &list.tables;
    var depth: u32 = 0;
    for (root.some(t.commands, range)) |command| {
        switch (command.op) {
            .pop => {
                if (depth == 0 or command.index != 0) return "a pop of nothing";
                depth -= 1;
            },
            _ => return "an unknown command",
            inline else => |op| {
                const table = @field(t, @tagName(op));
                if (command.index >= table.len) return "a command without its entry";
                if (op.holds()) depth += 1;
                if (depth > root.max_depth) return "too deep";
                if (@hasField(std.meta.Elem(@TypeOf(table)), "paint")) {
                    const paint = &table[command.index].paint;
                    if (paint.kind == .pattern and (paint.index >= patterns or t.patterns[paint.index].level >= level)) return "a pattern that uses itself";
                }
                // (So may the filters that something is seen through.)
                if (comptime op == .layer) for ([_]Range{ table[command.index].filters, table[command.index].backdrop_filters }) |filters| {
                    for (root.some(t.filters, filters)) |*filter| if (filter.kind == .steps) for (root.some(t.steps, filter.steps)) |*step| {
                        if (step.op != .pattern) continue;
                        const index: u32 = @intFromFloat(step.numbers[0]);
                        if (index >= patterns or t.patterns[index].level >= level) return "a pattern that uses itself";
                    };
                };
            },
        }
    }
    return if (depth != 0) "something stays open" else null;
}

fn pathFault(list: *const List, path: *const root.Path) ?[]const u8 {
    const t = &list.tables;
    if (!isIn(path.verbs, t.verbs.len) or !isIn(path.points, t.points.len)) return "a path that is not there";
    var points: u64 = 0;
    var last: root.Verb = .close;
    for (root.some(t.verbs, path.verbs)) |verb| {
        if (last == .close and verb != .move) return "a path that begins nowhere";
        points += verb.points();
        last = verb;
    }
    return if (points != path.points.len) "a path without its points" else null;
}

fn isIn(range: Range, len: usize) bool {
    return @as(u64, range.start) + range.len <= len;
}

/// Whether `byte` is one of a character that began before it.
fn isInside(byte: u8) bool {
    return byte & 0xC0 == 0x80;
}

/// Whether `range` is of whole characters of the text.
fn isText(list: *const List, range: Range) bool {
    const text = list.tables.text;
    if (!isIn(range, text.len)) return false;
    const end = range.start + range.len;
    return (range.start == text.len or !isInside(text[range.start])) and (end == text.len or !isInside(text[end]));
}

fn isRect(rect: *const root.Rect) bool {
    return rect.width >= 0 and rect.height >= 0;
}

fn isShape(shape: *const root.RoundRect) bool {
    for (shape.radii) |r| if (r.x < 0 or r.y < 0) return false;
    return isRect(&shape.rect);
}

fn isPaint(list: *const List, paint: *const root.Paint) bool {
    return switch (paint.kind) {
        .color => true,
        .gradient => paint.index < list.tables.gradients.len,
        .pattern => paint.index < list.tables.patterns.len,
        _ => false,
    };
}

/// Whether every number in `value` is finite and every name in it is one.
fn isGood(value: anytype) bool {
    const T = @TypeOf(value);
    switch (@typeInfo(T)) {
        .float => return std.math.isFinite(value),
        .int => return true,
        .@"enum" => return std.enums.tagName(T, value) != null,
        .array => {
            for (value) |one| if (!isGood(one)) return false;
            return true;
        },
        .@"struct" => {
            inline for (@typeInfo(T).@"struct".field_names) |name| if (!isGood(@field(value, name))) return false;
            return true;
        },
        else => @compileError("no entry of a table has a " ++ @typeName(T)),
    }
}

const testing = std.testing;

test "every list made by hand is a good one" {
    for (root.samples.all) |sample| {
        var owned = try sample.make(testing.allocator);
        defer owned.deinit();
        if (faultOf(&owned.list)) |fault| {
            std.debug.print("{s}: {s}\n", .{ sample.name, fault });
            return error.TestUnexpectedResult;
        }
    }
}

test "a list with one thing wrong is a bad one" {
    const allocator = testing.allocator;
    const Wrong = struct { []const u8, *const fn (*root.List) void };
    const wrongs = [_]Wrong{
        .{ "a picture of no size", struct {
            fn f(l: *root.List) void {
                l.size.x = 0;
            }
        }.f },
        .{ "a list without its commands", struct {
            fn f(l: *root.List) void {
                l.main.len += 1;
            }
        }.f },
        .{ "something stays open", struct {
            fn f(l: *root.List) void {
                entryAt(l.tables.commands, l.tables.commands.len - 1).* = .{ .op = .transform };
            }
        }.f },
        .{ "a pop of nothing", struct {
            fn f(l: *root.List) void {
                entryAt(l.tables.commands, l.main.start).* = .{ .op = .pop };
            }
        }.f },
        .{ "an unknown command", struct {
            fn f(l: *root.List) void {
                entryAt(l.tables.commands, l.main.start).op = @fromBackingInt(@intCast(200));
            }
        }.f },
        .{ "a command without its entry", struct {
            fn f(l: *root.List) void {
                entryAt(l.tables.commands, l.main.start).index = 77;
            }
        }.f },
        .{ "a pattern that uses itself", struct {
            fn f(l: *root.List) void {
                entryAt(l.tables.fill_rect, 0).paint = .{ .kind = .pattern };
            }
        }.f },
        .{ "a number or a name that is none in fill_rect", struct {
            fn f(l: *root.List) void {
                entryAt(l.tables.fill_rect, 1).rect.x = std.math.nan(f32);
            }
        }.f },
        .{ "a number or a name that is none in fill_rect", struct {
            fn f(l: *root.List) void {
                entryAt(l.tables.fill_rect, 1).edges = @fromBackingInt(@intCast(9));
            }
        }.f },
        .{ "a rectangle, or its paint, that is none", struct {
            fn f(l: *root.List) void {
                entryAt(l.tables.fill_rect, 1).rect.width = -1;
            }
        }.f },
        .{ "a path that begins nowhere", struct {
            fn f(l: *root.List) void {
                entryAt(l.tables.verbs, 0).* = .line;
            }
        }.f },
        .{ "a path without its points", struct {
            fn f(l: *root.List) void {
                entryAt(l.tables.verbs, 1).* = .cubic;
            }
        }.f },
    };
    for (wrongs) |wrong| {
        var b: root.Builder = .init(allocator);
        defer b.deinit();
        try b.beginPattern();
        try b.add(.fill_rect, .{ .rect = .of(0, 0, 1, 1), .paint = .of(.black) });
        const paint = try b.endPattern(.{ .tile = .of(0, 0, 2, 2) }, 1);
        try b.beginPath();
        try b.moveTo(1, 1);
        try b.lineTo(5, 1);
        try b.close();
        const path = try b.endPath();
        try b.add(.transform, .translation(1, 1));
        try b.add(.fill_rect, .{ .rect = .of(0, 0, 9, 9), .paint = paint });
        try b.add(.fill_path, .{ .path = path, .paint = .of(.black) });
        try b.pop();
        var owned = try b.finish(.{ .x = 10, .y = 10 });
        defer owned.deinit();
        try testing.expectEqual(null, faultOf(&owned.list));
        wrong[1](&owned.list);
        try testing.expectEqualStrings(wrong[0], faultOf(&owned.list) orelse "nothing");
    }
}

/// (The tables are the test's own, which may write in them.)
fn entryAt(table: anytype, index: usize) *std.meta.Elem(@TypeOf(table)) {
    return @constCast(&table[index]);
}
