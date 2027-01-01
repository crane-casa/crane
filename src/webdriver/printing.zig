//! Print Page (WebDriver 2 18.1; GitHub #717): the page on paper, a PDF file in base64.

const std = @import("std");
const browser_mod = @import("browser");
const remote_end = @import("remote_end.zig");
const page_print = browser_mod.page_print;
const Range = page_print.Request.Range;
const RemoteEnd = remote_end.RemoteEnd;
const Completion = remote_end.Completion;
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const Failure = remote_end.Failure;

const no_such_window: Failure = .{ .code = .no_such_window, .message = "the current browsing context is no longer open" };
const out_of_memory: Failure = .{ .code = .unknown_error, .message = "out of memory" };

/// Steps 1 and 23 to 27, of the page that the session's window shows, also where the session's current browsing context is a frame of it. What it shows on paper alone, or loads only where that comes near
/// the window, is loaded first, as for Page.printToPDF. (Chrome 160 does that for either; Firefox and Safari were not asked.)
pub fn print(remote: *RemoteEnd, parameters: Value, completion: Completion) void {
    // Step 1.
    const top = remote.openContextById(remote.top orelse return remote_end.failWith(completion, no_such_window)) orelse
        return remote_end.failWith(completion, no_such_window);
    const allocator = remote.allocator;
    const wait = allocator.create(Wait) catch return remote_end.failWith(completion, out_of_memory);
    wait.* = .{ .remote = remote, .completion = completion, .top = top.id, .request = .{}, .arena = .init(allocator) };
    var refused: []const u8 = "";
    wait.request = read(wait.arena.allocator(), parameters, &refused) catch |err| {
        wait.free();
        return remote_end.failWith(completion, switch (err) {
            error.OutOfMemory => out_of_memory,
            error.Refused => .{ .code = .invalid_argument, .message = refused },
        });
    };
    remote.print_waits.append(allocator, wait) catch {
        wait.free();
        return remote_end.failWith(completion, out_of_memory);
    };
    wait.ready = page_print.Ready.of(remote.browser, top.id, &wait.request, allocator, wait, Wait.over) catch null;
    if (wait.ready == null) Wait.over(wait);
}

/// A print that waits.
pub const Wait = struct {
    remote: *RemoteEnd,
    completion: Completion,
    top: u64,
    /// Its ranges are the arena's.
    request: page_print.Request,
    arena: std.heap.ArenaAllocator,
    ready: ?*page_print.Ready = null,

    fn over(context: *anyopaque) void {
        const self: *Wait = @ptrCast(@alignCast(context));
        self.leave();
        defer self.free();
        const remote, const completion = .{ self.remote, self.completion };
        const allocator = remote.allocator;
        if (remote.openContextById(self.top) == null) return remote_end.failWith(completion, no_such_window);
        const file = page_print.ofTraversable(remote.browser, self.top, allocator, self.request, null) catch |err| return remote_end.failWith(completion, switch (err) {
            error.OutOfMemory => out_of_memory,
            error.NoRoom => .{ .code = .invalid_argument, .message = "the margins leave nothing of the page" },
            error.NoSheet => .{ .code = .invalid_argument, .message = "pageRanges names no page that there is" },
            error.TooLarge => .{ .code = .unknown_error, .message = page_print.too_long },
            else => .{ .code = .unknown_error, .message = "the page cannot be printed" },
        });
        defer allocator.free(file);
        const encoder = std.base64.standard.Encoder;
        const text = allocator.alloc(u8, encoder.calcSize(file.len) + 2) catch return remote_end.failWith(completion, out_of_memory);
        defer allocator.free(text);
        text[0] = '"';
        text[text.len - 1] = '"';
        _ = encoder.encode(text[1 .. text.len - 1], file);
        remote_end.succeedWith(completion, text);
    }

    /// The remote end ends: the wait stops, answered.
    pub fn cancel(self: *Wait) void {
        const completion = self.completion;
        if (self.ready) |ready| ready.drop();
        self.leave();
        self.free();
        remote_end.failWith(completion, .{ .code = .unknown_error, .message = "the session ended" });
    }

    fn leave(self: *Wait) void {
        const waits = &self.remote.print_waits;
        _ = waits.swapRemove(std.mem.indexOfScalar(*Wait, waits.items, self).?);
    }

    fn free(self: *Wait) void {
        const allocator = self.remote.allocator;
        self.arena.deinit();
        allocator.destroy(self);
    }
};

const Error = error{ OutOfMemory, Refused };

/// Steps 3 to 22, whose lengths are in centimetres.
fn read(arena: Allocator, parameters: Value, refused: *[]const u8) Error!page_print.Request {
    var out: page_print.Request = .{};
    const orientation = member(parameters, "orientation") orelse Value{ .string = "portrait" };
    const is_landscape = orientation == .string and std.mem.eql(u8, orientation.string, "landscape");
    if (!is_landscape and (orientation != .string or !std.mem.eql(u8, orientation.string, "portrait"))) return refuse(refused, "orientation is neither portrait nor landscape");
    out.scale = try number(parameters, "scale", 1, 0.1, 2, refused);
    out.has_backgrounds = try truth(parameters, "background", false, refused);
    const page = try object(parameters, "page", refused);
    const inch = 2.54;
    const point = inch / 72.0;
    out.width = try number(page, "width", 21.59, point, 1e6, refused) / inch;
    out.height = try number(page, "height", 27.94, point, 1e6, refused) / inch;
    if (is_landscape) std.mem.swap(f64, &out.width, &out.height);
    const margin = try object(parameters, "margin", refused);
    for (&out.margins, [_][]const u8{ "top", "right", "bottom", "left" }) |*own, name| own.* = try number(margin, name, 1, 0, 1e6, refused) / inch;
    out.shrinks = try truth(parameters, "shrinkToFit", true, refused);
    if (member(parameters, "pageRanges")) |ranges| {
        if (ranges != .array) return refuse(refused, "pageRanges is no array");
        var all: std.ArrayList(Range) = .empty;
        for (ranges.array.items) |*range| try all.append(arena, try rangeOf(range, refused));
        out.ranges = all.items;
    }
    return out;
}

/// 18, "parse a page range" steps 2.1 to 2.2, of one of them.
fn rangeOf(range: *const Value, refused: *[]const u8) Error!Range {
    const wrong = "a page range is no number and no two with a dash between them";
    switch (range.*) {
        .integer => |n| {
            const page = std.math.cast(u32, n) orelse return refuse(refused, wrong);
            return .{ .from = page, .to = page };
        },
        .string => |text| {
            const dash = std.mem.indexOfScalar(u8, text, '-') orelse {
                const page = try integer(text, refused);
                return .{ .from = page, .to = page };
            };
            const first = std.mem.trim(u8, text[0..dash], &std.ascii.whitespace);
            const last = std.mem.trim(u8, text[dash + 1 ..], &std.ascii.whitespace);
            const out: Range = .{ .from = if (first.len == 0) 1 else try integer(first, refused), .to = if (last.len == 0) std.math.maxInt(u32) else try integer(last, refused) };
            return if (out.from > out.to) refuse(refused, "a page range ends before it begins") else out;
        },
        else => return refuse(refused, wrong),
    }
}

/// "Parse as an integer".
fn integer(text: []const u8, refused: *[]const u8) Error!u32 {
    const digits = std.mem.trim(u8, text, &std.ascii.whitespace);
    for (digits) |c| if (!std.ascii.isDigit(c)) return refuse(refused, "a page is no number");
    return std.fmt.parseInt(u32, digits, 10) catch refuse(refused, "a page is no number");
}

fn refuse(refused: *[]const u8, why: []const u8) error{Refused} {
    refused.* = why;
    return error.Refused;
}

/// "Getting the property with default": undefined is what is not there; null is a value.
fn member(of: Value, name: []const u8) ?Value {
    return if (of == .object) of.object.get(name) else null;
}

fn object(of: Value, name: []const u8, refused: *[]const u8) Error!Value {
    const found = member(of, name) orelse return .null;
    return if (found == .object) found else refuse(refused, "page or margin is no object");
}

fn truth(of: Value, name: []const u8, default: bool, refused: *[]const u8) Error!bool {
    const found = member(of, name) orelse return default;
    return if (found == .bool) found.bool else refuse(refused, "background or shrinkToFit is no boolean");
}

fn number(of: Value, name: []const u8, default: f64, least: f64, most: f64, refused: *[]const u8) Error!f64 {
    const found = member(of, name) orelse return default;
    const n: f64 = switch (found) {
        .integer => |n| @floatFromInt(n),
        .float => |n| n,
        .number_string => |text| std.fmt.parseFloat(f64, text) catch return refuse(refused, "a length or the scale is no number"),
        else => return refuse(refused, "a length or the scale is no number"),
    };
    return if (n >= least and n <= most) n else refuse(refused, "a length or the scale is less or more than it may be");
}

test "what a page is printed on, from the numbers of a client" {
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var why: []const u8 = "";
    const Case = struct { []const u8, ?page_print.Request };
    const letter: page_print.Request = .{};
    for ([_]Case{
        .{ "{}", letter },
        .{ "{\"orientation\":\"landscape\",\"background\":true,\"shrinkToFit\":false}", .{ .width = 11, .height = 8.5, .has_backgrounds = true, .shrinks = false } },
        .{ "{\"page\":{\"width\":2.54,\"height\":5.08},\"margin\":{\"top\":0,\"left\":0,\"right\":0,\"bottom\":0.254},\"scale\":2}", .{ .width = 1, .height = 2, .margins = .{ 0, 0, 0.1, 0 }, .scale = 2 } },
        .{ "{\"orientation\":\"up\"}", null },
        .{ "{\"scale\":3}", null },
        .{ "{\"scale\":\"1\"}", null },
        .{ "{\"page\":{\"width\":0}}", null },
        .{ "{\"margin\":{\"top\":-1}}", null },
        .{ "{\"page\":null}", null },
        .{ "{\"background\":1}", null },
        .{ "{\"pageRanges\":\"1\"}", null },
        .{ "{\"pageRanges\":[\"3-2\"]}", null },
        .{ "{\"pageRanges\":[\"a\"]}", null },
        .{ "{\"pageRanges\":[-1]}", null },
        .{ "{\"pageRanges\":[1.5]}", null },
    }) |case| {
        const text, const wanted = case;
        errdefer std.debug.print("{s}\n", .{text});
        const value = try std.json.parseFromSliceLeaky(Value, arena, text, .{});
        const own = wanted orelse {
            try testing.expectError(error.Refused, read(arena, value, &why));
            continue;
        };
        const got = try read(arena, value, &why);
        for ([_]f64{ own.width, own.height, own.scale } ++ own.margins, [_]f64{ got.width, got.height, got.scale } ++ got.margins) |want, is| try testing.expectApproxEqAbs(want, is, 1e-9);
        try testing.expectEqual([2]bool{ own.has_backgrounds, own.shrinks }, [2]bool{ got.has_backgrounds, got.shrinks });
    }
    const ranges = (try read(arena, try std.json.parseFromSliceLeaky(Value, arena, "{\"pageRanges\":[2,\"3\",\" 4 - 6\",\"-2\",\"8-\"]}", .{}), &why)).ranges;
    const all = [_]Range{ .{ .from = 2, .to = 2 }, .{ .from = 3, .to = 3 }, .{ .from = 4, .to = 6 }, .{ .from = 1, .to = 2 }, .{ .from = 8, .to = std.math.maxInt(u32) } };
    try testing.expectEqualSlices(Range, &all, ranges);
}
