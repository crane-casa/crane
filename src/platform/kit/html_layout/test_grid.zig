//! The grid properties of a test page's `style` attributes (test_page.zig), as the
//! source of a real page has them (dom/layout_source.zig): what a container says of its
//! tracks, and an item of its place.

const std = @import("std");
const platform = @import("platform");
const test_page = @import("test_page.zig");

const Allocator = std.mem.Allocator;
const LayoutStyle = platform.LayoutStyle;
const LayoutTrack = platform.LayoutTrack;
const LayoutTracks = platform.LayoutTracks;
const Line = platform.LayoutPlacement.Line;

/// Whether `name` is one of them, which `out` has then.
pub fn declare(allocator: Allocator, out: *LayoutStyle, name: []const u8, value: []const u8) !bool {
    const eql = std.mem.eql;
    if (eql(u8, name, "grid-template-columns")) {
        try template(allocator, &(try gridOf(allocator, out)).columns, value);
    } else if (eql(u8, name, "grid-template-rows")) {
        try template(allocator, &(try gridOf(allocator, out)).rows, value);
    } else if (eql(u8, name, "grid-template")) {
        const grid = try gridOf(allocator, out);
        const slash = std.mem.indexOfScalar(u8, value, '/') orelse return error.UnknownValue;
        try template(allocator, &grid.rows, trim(value[0..slash]));
        try template(allocator, &grid.columns, trim(value[slash + 1 ..]));
    } else if (eql(u8, name, "grid-auto-columns")) {
        try automatic(allocator, &(try gridOf(allocator, out)).columns, value);
    } else if (eql(u8, name, "grid-auto-rows")) {
        try automatic(allocator, &(try gridOf(allocator, out)).rows, value);
    } else if (eql(u8, name, "grid-auto-flow")) {
        const grid = try gridOf(allocator, out);
        var words = std.mem.tokenizeScalar(u8, value, ' ');
        while (words.next()) |word| {
            if (eql(u8, word, "column")) grid.by_columns = true else if (eql(u8, word, "dense")) grid.dense = true else if (!eql(u8, word, "row")) return error.UnknownValue;
        }
    } else if (eql(u8, name, "grid-lanes")) {
        // (`display: grid-lanes` and `grid-lanes-direction` in one.)
        const grid = try gridOf(allocator, out);
        if (grid.lanes == .none) grid.tolerance = .fixed(0);
        var words = std.mem.tokenizeScalar(u8, value, ' ');
        while (words.next()) |word| {
            if (eql(u8, word, "column")) grid.lanes = .columns else if (eql(u8, word, "row")) grid.lanes = .rows else if (eql(u8, word, "fill-reverse")) grid.fill_reverse = true else if (eql(u8, word, "track-reverse")) grid.track_reverse = true else if (eql(u8, word, "dense")) grid.packs = true else return error.UnknownValue;
        }
    } else if (eql(u8, name, "fit-tolerance")) {
        (try gridOf(allocator, out)).tolerance = if (eql(u8, value, "infinite")) .{ .kind = .none } else .fixed(try std.fmt.parseFloat(f64, std.mem.trimEnd(u8, value, "px")));
    } else if (eql(u8, name, "grid-template-areas")) {
        try areas(allocator, try gridOf(allocator, out), value);
    } else if (eql(u8, name, "grid-row-start")) {
        (try placeOf(allocator, out)).row_start = try line(value, "-start");
    } else if (eql(u8, name, "grid-row-end")) {
        (try placeOf(allocator, out)).row_end = try line(value, "-end");
    } else if (eql(u8, name, "grid-column-start")) {
        (try placeOf(allocator, out)).column_start = try line(value, "-start");
    } else if (eql(u8, name, "grid-column-end")) {
        (try placeOf(allocator, out)).column_end = try line(value, "-end");
    } else if (eql(u8, name, "grid-row") or eql(u8, name, "grid-column")) {
        const place = try placeOf(allocator, out);
        var ends: [2][]const u8 = undefined;
        split(value, &ends);
        const lines: [2]Line = .{ try line(ends[0], "-start"), try line(ends[1], "-end") };
        if (eql(u8, name, "grid-row")) {
            place.row_start, place.row_end = lines;
        } else place.column_start, place.column_end = lines;
    } else if (eql(u8, name, "grid-area")) {
        const place = try placeOf(allocator, out);
        // `<row-start> / <column-start> / <row-end> / <column-end>`, of which one that is left
        // out is the one on its other side where that is a name (8.4).
        var given: [4]?[]const u8 = @splat(null);
        var each = std.mem.splitScalar(u8, value, '/');
        var count: usize = 0;
        while (each.next()) |part| : (count += 1) given[count] = trim(part);
        const first = given[0].?;
        const second = given[1] orelse named(first);
        place.row_start = try line(first, "-start");
        place.column_start = try line(second, "-start");
        place.row_end = try line(given[2] orelse named(first), "-end");
        place.column_end = try line(given[3] orelse named(second), "-end");
    } else return false;
    return true;
}

fn trim(text: []const u8) []const u8 {
    return std.mem.trim(u8, text, " ");
}

fn split(value: []const u8, out: *[2][]const u8) void {
    const slash = std.mem.indexOfScalar(u8, value, '/') orelse {
        out.* = .{ value, named(value) };
        return;
    };
    out.* = .{ trim(value[0..slash]), trim(value[slash + 1 ..]) };
}

/// What a line that is left out is: the other one where that is a name alone.
fn named(value: []const u8) []const u8 {
    if (std.mem.indexOfScalar(u8, value, ' ') != null or std.mem.eql(u8, value, "auto")) return "auto";
    if (std.fmt.parseInt(i32, value, 10)) |_| return "auto" else |_| return value;
}

fn gridOf(allocator: Allocator, out: *LayoutStyle) !*platform.LayoutGrid {
    if (out.grid) |grid| return @constCast(grid);
    const grid = try allocator.create(platform.LayoutGrid);
    grid.* = .{};
    out.grid = grid;
    return grid;
}

fn placeOf(allocator: Allocator, out: *LayoutStyle) !*platform.LayoutPlacement {
    if (out.placement) |placement| return @constCast(placement);
    const placement = try allocator.create(platform.LayoutPlacement);
    placement.* = .{};
    out.placement = placement;
    return placement;
}

fn hash(name: []const u8, edge: []const u8) u64 {
    var hasher = std.hash.Wyhash.init(0);
    hasher.update(name);
    hasher.update(edge);
    return @max(1, hasher.final());
}

fn line(value: []const u8, edge: []const u8) !Line {
    if (std.mem.eql(u8, value, "auto")) return .{};
    var out: Line = .{ .kind = .line };
    var words = std.mem.tokenizeScalar(u8, value, ' ');
    while (words.next()) |word| {
        if (std.mem.eql(u8, word, "span")) out.kind = .span else if (std.fmt.parseInt(i32, word, 10)) |number| {
            out.count = number;
        } else |_| {
            out.name = hash(word, "");
            out.edge = hash(word, edge);
        }
    }
    if (out.kind == .span) out.edge = 0;
    return out;
}

const Lists = struct {
    tracks: std.ArrayList(LayoutTrack) = .empty,
    names: std.ArrayList(platform.LayoutLineName) = .empty,
};

fn template(allocator: Allocator, out: *LayoutTracks, value: []const u8) !void {
    if (std.mem.eql(u8, value, "none")) return;
    if (std.mem.startsWith(u8, value, "subgrid")) {
        out.subgrid = true;
        var names: std.ArrayList(platform.LayoutLineName) = .empty;
        var rest = value["subgrid".len..];
        while (std.mem.indexOfAny(u8, rest, "[(")) |at| {
            if (rest[at] == '(') {
                out.repeat_first = out.subgrid_lines;
                rest = rest[at + 1 ..];
                continue;
            }
            const end = std.mem.indexOfScalar(u8, rest, ']').?;
            const fills = std.mem.indexOfScalar(u8, rest[end..], ')') != null;
            var words = std.mem.tokenizeScalar(u8, rest[at + 1 .. end], ' ');
            while (words.next()) |word| try names.append(allocator, .{ .name = hash(word, ""), .line = out.subgrid_lines + out.repeat_count, .repeated = fills });
            if (fills) out.repeat_count += 1 else out.subgrid_lines += 1;
            rest = rest[end + 1 ..];
        }
        if (names.items.len != 0) out.names = names.items.ptr;
        out.name_count = @intCast(names.items.len);
        return;
    }
    var lists: Lists = .{};
    try list(allocator, out, &lists, value, false);
    out.tracks = lists.tracks.items.ptr;
    out.track_count = @intCast(lists.tracks.items.len);
    out.names = lists.names.items.ptr;
    out.name_count = @intCast(lists.names.items.len);
}

fn automatic(allocator: Allocator, out: *LayoutTracks, value: []const u8) !void {
    var lists: Lists = .{};
    var unused: LayoutTracks = .{};
    try list(allocator, &unused, &lists, value, false);
    out.automatic = lists.tracks.items.ptr;
    out.automatic_count = @intCast(lists.tracks.items.len);
}

fn list(allocator: Allocator, out: *LayoutTracks, lists: *Lists, value: []const u8, repeated: bool) !void {
    var at: usize = 0;
    while (at < value.len) {
        if (value[at] == ' ') {
            at += 1;
            continue;
        }
        if (value[at] == '[') {
            const end = std.mem.indexOfScalarPos(u8, value, at, ']') orelse return error.UnknownValue;
            var words = std.mem.tokenizeScalar(u8, value[at + 1 .. end], ' ');
            while (words.next()) |word| try lists.names.append(allocator, .{ .name = hash(word, ""), .line = @intCast(lists.tracks.items.len), .repeated = repeated });
            at = end + 1;
            continue;
        }
        var depth: usize = 0;
        const first = at;
        while (at < value.len and (depth != 0 or value[at] != ' ')) : (at += 1) switch (value[at]) {
            '(' => depth += 1,
            ')' => depth -= 1,
            else => {},
        };
        const word = value[first..at];
        const inside = arguments(word, "repeat(") orelse {
            try lists.tracks.append(allocator, try track(word));
            continue;
        };
        const comma = std.mem.indexOfScalar(u8, inside, ',') orelse return error.UnknownValue;
        const count = trim(inside[0..comma]);
        const own = trim(inside[comma + 1 ..]);
        if (std.fmt.parseInt(usize, count, 10)) |times| {
            for (0..times) |_| try list(allocator, out, lists, own, false);
        } else |_| {
            out.fits = std.mem.eql(u8, count, "auto-fit");
            out.repeat_first = @intCast(lists.tracks.items.len);
            try list(allocator, out, lists, own, true);
            out.repeat_count = @as(u32, @intCast(lists.tracks.items.len)) - out.repeat_first;
        }
    }
}

fn arguments(word: []const u8, function: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, word, function)) return null;
    return word[function.len .. word.len - 1];
}

fn track(word: []const u8) !LayoutTrack {
    if (arguments(word, "minmax(")) |inside| {
        const comma = std.mem.indexOfScalar(u8, inside, ',') orelse return error.UnknownValue;
        const min = try test_page.Style.length(trim(inside[0..comma]));
        const max = trim(inside[comma + 1 ..]);
        if (std.mem.endsWith(u8, max, "fr")) return .{ .min = min, .max = .{ .kind = .none }, .flex = try std.fmt.parseFloat(f64, max[0 .. max.len - 2]), .kind = .flexible };
        return .{ .min = min, .max = try test_page.Style.length(max) };
    }
    if (arguments(word, "fit-content(")) |inside| return .{ .max = try test_page.Style.length(inside), .kind = .fit_content };
    if (std.mem.endsWith(u8, word, "fr")) return .{ .max = .{ .kind = .none }, .flex = try std.fmt.parseFloat(f64, word[0 .. word.len - 2]), .kind = .flexible };
    const size = try test_page.Style.length(word);
    return .{ .min = size, .max = size };
}

fn areas(allocator: Allocator, out: *platform.LayoutGrid, value: []const u8) !void {
    var found: std.ArrayList(platform.LayoutGrid.Area) = .empty;
    var rows = std.mem.tokenizeScalar(u8, value, '\'');
    var y: u32 = 0;
    while (rows.next()) |row| {
        if (trim(row).len == 0) continue;
        var cells = std.mem.tokenizeScalar(u8, row, ' ');
        var x: u32 = 0;
        while (cells.next()) |cell| : (x += 1) {
            if (cell[0] == '.') continue;
            const start = hash(cell, "-start");
            const area = for (found.items) |*known| {
                if (known.start_name == start) break known;
            } else new: {
                const new = try found.addOne(allocator);
                new.* = .{ .start_name = start, .end_name = hash(cell, "-end"), .first_column = x, .last_column = x + 1, .first_row = y, .last_row = y + 1 };
                break :new new;
            };
            area.last_column = @max(area.last_column, x + 1);
            area.last_row = @max(area.last_row, y + 1);
        }
        out.area_columns = @max(out.area_columns, x);
        y += 1;
    }
    out.area_rows = y;
    out.areas = found.items.ptr;
    out.area_count = @intCast(found.items.len);
}
