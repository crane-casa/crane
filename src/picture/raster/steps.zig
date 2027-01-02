//! What a drawing's `filter` element makes of a sheet (Filter Effects 1 9): its primitives one after the other, each of what those before it made. All of them have a plane as large as what there is
//! of the filter and what is asked of it, so that a pixel has one place in every plane.
//!
//! The numbers are exact, and each primitive is done as its text has it: nothing here is fast. What a page has most, a blur and a shadow, comes as filters of their own (sheets.zig).

const std = @import("std");
const hot = @import("invariant").hot;
const dl = @import("display_list");
const geometry = @import("geometry.zig");
const pixels = @import("pixels.zig");
const sheets = @import("sheets.zig");
const modes = @import("modes.zig");
const blurs = @import("blur.zig");
const Plane = @import("sheets.zig").Plane;
const Allocator = std.mem.Allocator;
const Box = geometry.Box;
const Matrix = geometry.Matrix;
const Exact = pixels.Exact;
const Step = dl.FilterStep;

const none: Exact = @splat(0);

const Scales = struct { x: f64, y: f64 };

fn scalesOf(matrix: *const Matrix) Scales {
    const its = matrix.scales();
    return .{ .x = its.x, .y = its.y };
}

/// How many pixels around one of theirs the steps look at, all together; or -1 for those that look at all that there is.
fn reachOf(steps: []const Step, matrix: *const Matrix) i32 {
    const scales = scalesOf(matrix);
    const most = @max(scales.x, scales.y);
    var out: f64 = 0;
    for (steps) |*step| {
        const n = &step.numbers;
        out += switch (step.op) {
            .blur => @floatFromInt(@max(blurs.reachOf(sigmaOf(n[0], scales.x)), blurs.reachOf(sigmaOf(n[1], scales.y)))),
            .offset => (@abs(n[0]) + @abs(n[1])) * most + 1,
            .morphology => @max(n[0], n[1]) * most + 1,
            .displacement => @abs(n[0]) * most / 2 + 1,
            .convolve => @max(n[0], n[1]),
            .lighting => 1,
            // (One that is as large as where it is put again and again is there once, as it is.)
            .tile => if (n[0] <= step.region.x and n[1] <= step.region.y and n[0] + n[2] >= step.region.x + step.region.width and n[1] + n[3] >= step.region.y + step.region.height) 0 else return -1,
            else => 0,
        };
    }
    return geometry.whole(@min(out, 4096));
}

fn sigmaOf(number: f32, scale: f64) f64 {
    return @min(number * scale, blurs.widest);
}

/// Of what is under them, the steps of `filter` need that for what is in `out`.
pub fn neededFor(list: *const dl.List, filter: *const dl.Filter, matrix: *const Matrix, out: Box) Box {
    const reach = reachOf(dl.some(list.tables.steps, filter.steps), matrix);
    return areaOf(filter, matrix, reach, out);
}

/// Where the filter is, and what is `reach` around what is asked for. (A tile looks as far as its rectangle is.)
fn areaOf(filter: *const dl.Filter, matrix: *const Matrix, reach: i32, out: Box) Box {
    const n = &filter.numbers;
    const all = onPixels(&.{ .x = n[0], .y = n[1], .width = n[2], .height = n[3] }, matrix);
    return (if (reach < 0) all else all.within(out.wider(reach, reach))).near(out);
}

/// A rectangle of the list on whole pixels.
fn onPixels(rect: *const dl.Rect, matrix: *const Matrix) Box {
    const far: dl.Rect = .{ .x = std.math.clamp(rect.x, -1e6, 1e6), .y = std.math.clamp(rect.y, -1e6, 1e6), .width = @min(rect.width, 2e6), .height = @min(rect.height, 2e6) };
    var least = [2]f64{ std.math.inf(f64), std.math.inf(f64) };
    var last = [2]f64{ -std.math.inf(f64), -std.math.inf(f64) };
    for ([_][2]f64{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1 } }) |corner| {
        const at: geometry.P = .{ .x = far.x + corner[0] * far.width, .y = far.y + corner[1] * far.height };
        if (matrix.depthOf(at) < geometry.nearest) return .{ .left = -Box.most, .top = -Box.most, .right = Box.most, .bottom = Box.most };
        const p = matrix.apply(at);
        least = .{ @min(least[0], p.x), @min(least[1], p.y) };
        last = .{ @max(last[0], p.x), @max(last[1], p.y) };
    }
    const out: Box = .{ .left = geometry.whole(@round(least[0])), .top = geometry.whole(@round(least[1])), .right = geometry.whole(@round(last[0])), .bottom = geometry.whole(@round(last[1])) };
    return if (out.isEmpty()) .{} else out;
}

/// What the last of the steps of `filter` has in `out`, of what `source` is: the caller's.
///
/// There is a plane for each step that a later one looks at, and for as long as one does: a filter of a hundred steps takes no more memory than one of three.
pub fn run(allocator: Allocator, list: *const dl.List, filter: *const dl.Filter, matrix: *const Matrix, source: *const Plane, out: Box, drawer: ?sheets.Drawer) Allocator.Error!Plane {
    const steps = dl.some(list.tables.steps, filter.steps);
    const box = areaOf(filter, matrix, reachOf(steps, matrix), out);
    if (box.isEmpty()) return .{ .box = .{}, .data = &.{} };
    var arena: std.heap.ArenaAllocator = .init(allocator);
    defer arena.deinit();
    var it: Running = .{
        .arena = arena.allocator(),
        .list = list,
        .matrix = matrix,
        .back = matrix.inverse() orelse return .{ .box = .{}, .data = &.{} },
        .scales = scalesOf(matrix),
        .box = box,
        .width = box.width(),
        .height = box.height(),
        .made = try allocator.alloc([]Exact, steps.len),
        .source = &.{},
        .drawer = drawer,
    };
    @memset(it.made, &.{});
    defer {
        for (it.made) |plane| allocator.free(plane);
        allocator.free(it.made);
        allocator.free(it.source);
    }
    it.source = try it.empty(allocator);
    const there = box.within(source.box);
    var y = there.top;
    while (y < there.bottom) : (y += 1) {
        const from = source.data[@as(usize, @intCast(y - source.box.top)) * source.box.width() + @as(usize, @intCast(there.left - source.box.left)) ..][0..there.width()];
        @memcpy(it.source[@as(usize, @intCast(y - box.top)) * it.width + @as(usize, @intCast(there.left - box.left)) ..][0..from.len], from);
    }
    // The last step that looks at each.
    const last = try allocator.alloc(usize, steps.len);
    defer allocator.free(last);
    @memset(last, 0);
    for (steps, 0..) |*step, i| for ([_]i32{ step.in, step.in2 }) |in| if (in >= 0) {
        last[@intCast(in)] = i;
    };
    for (steps, 0..) |*step, i| {
        it.made[i] = try it.empty(allocator);
        try it.one(step, it.made[i]);
        _ = arena.reset(.free_all);
        if (i + 1 != steps.len) for (it.made[0 .. i + 1], last[0 .. i + 1]) |*plane, until| if (until <= i) {
            allocator.free(plane.*);
            plane.* = &.{};
        };
    }
    defer it.made[steps.len - 1] = &.{};
    return .{ .box = box, .data = it.made[steps.len - 1] };
}

const Running = struct {
    /// For as long as one step takes.
    arena: Allocator,
    list: *const dl.List,
    matrix: *const Matrix,
    back: Matrix,
    scales: Scales,
    box: Box,
    width: usize,
    height: usize,
    /// What each step made.
    made: [][]Exact,
    source: []Exact,
    drawer: ?sheets.Drawer = null,

    fn empty(self: *const Running, allocator: Allocator) Allocator.Error![]Exact {
        const out = try allocator.alloc(Exact, self.width * self.height);
        @memset(out, none);
        return out;
    }

    /// What `in` names, in the light that the step counts with: a copy where that is another one.
    fn input(self: *const Running, in: i32, step: *const Step) Allocator.Error![]const Exact {
        const its: []const Exact = switch (in) {
            Step.from_source => self.source,
            Step.from_alpha => dark: {
                const out = try self.empty(self.arena);
                for (out, self.source) |*to, color| to.* = .{ 0, 0, 0, color[3] };
                break :dark out;
            },
            Step.from_nothing => return self.empty(self.arena),
            else => self.made[@intCast(in)],
        };
        if (step.light != .linear or in == Step.from_alpha) return its;
        const out = try self.arena.alloc(Exact, its.len);
        lit(out, its, &to_linear);
        return out;
    }

    /// What `step` makes, in `out`, which is empty.
    fn one(self: *const Running, step: *const Step, out: []Exact) Allocator.Error!void {
        const n = &step.numbers;
        const width = self.width;
        switch (step.op) {
            .blur => {
                @memcpy(out, try self.input(step.in, step));
                try blurs.blur(Exact, self.arena, out, width, self.height, sigmaOf(n[0], self.scales.x), sigmaOf(n[1], self.scales.y));
            },
            .offset => {
                const m = &self.matrix.m;
                const by = [2]i64{ @intFromFloat(@round(std.math.clamp(m[0] * n[0] + m[1] * n[1], -1e6, 1e6))), @intFromFloat(@round(std.math.clamp(m[3] * n[0] + m[4] * n[1], -1e6, 1e6))) };
                const in = try self.input(step.in, step);
                for (out, 0..) |*to, i| to.* = self.at(in, self.xOf(i) - by[0], self.yOf(i) - by[1]);
            },
            .color_matrix => for (out, try self.input(step.in, step)) |*to, color| {
                to.* = colored(n, color);
            },
            .flood => {
                // (A colour is one of sRGB in either light.)
                @memset(out, pixels.multiplied(.{ .red = n[0], .green = n[1], .blue = n[2], .alpha = n[3] }));
                return self.cut(out, step);
            },
            .blend => {
                const over = try self.input(step.in, step);
                const under = try self.input(step.in2, step);
                switch (step.mode) {
                    inline else => |mode| for (out, over, under) |*to, s, b| {
                        to.* = modes.one(mode, b, s);
                    },
                    _ => @memcpy(out, over),
                }
            },
            .arithmetic => for (out, try self.input(step.in, step), try self.input(step.in2, step)) |*to, a, b| {
                const k = [4]Exact{ @splat(n[0]), @splat(n[1]), @splat(n[2]), @splat(n[3]) };
                const sum = clamped(k[0] * a * b + k[1] * a + k[2] * b + k[3]);
                to.* = @min(sum, @as(Exact, @splat(sum[3])));
            },
            .transfer => {
                var functions: [4][]const f32 = undefined;
                const more = dl.some(self.list.tables.numbers, step.more);
                var from: usize = 0;
                for (&functions) |*function| {
                    const count: usize = @intFromFloat(more[from + 1]);
                    function.* = more[from..][0 .. 2 + count];
                    from += 2 + count;
                }
                for (out, try self.input(step.in, step)) |*to, color| {
                    var own: [4]f32 = divided(color);
                    for (&own, functions) |*part, function| part.* = transferred(function, part.*);
                    to.* = @as(Exact, own) * Exact{ own[3], own[3], own[3], 1 };
                }
            },
            .morphology => try self.thicken(out, try self.input(step.in, step), n),
            .tile => {
                const rect: dl.Rect = .{ .x = n[0], .y = n[1], .width = n[2], .height = n[3] };
                const tile = onPixels(&rect, self.matrix);
                if (tile.isEmpty()) return;
                const in = try self.input(step.in, step);
                const wide: i64 = @intCast(tile.width());
                const high: i64 = @intCast(tile.height());
                for (out, 0..) |*to, i| {
                    const x = @mod(self.xOf(i) + self.box.left - tile.left, wide) + tile.left - self.box.left;
                    const y = @mod(self.yOf(i) + self.box.top - tile.top, high) + tile.top - self.box.top;
                    to.* = self.at(in, x, y);
                }
            },
            .turbulence => {
                const noise = try self.arena.create(Noise);
                noise.init(n[3]);
                for (out, 0..) |*to, i| {
                    const p = self.pointOf(i);
                    var own: [4]f64 = undefined;
                    for (&own, 0..) |*part, channel| part.* = noise.turbulence(channel, p, n, &step.region);
                    const plain: [4]f32 = .{ @floatCast(own[0]), @floatCast(own[1]), @floatCast(own[2]), @floatCast(own[3]) };
                    to.* = @as(Exact, plain) * Exact{ plain[3], plain[3], plain[3], 1 };
                }
            },
            .displacement => {
                const in = try self.input(step.in, &.{ .op = .displacement, .region = step.region });
                const map = try self.input(step.in2, step);
                const across: usize = @intFromFloat(n[1]);
                const down: usize = @intFromFloat(n[2]);
                for (out, map, 0..) |*to, color, i| {
                    const own: [4]f32 = divided(color);
                    const x = @as(f64, @floatFromInt(self.xOf(i))) + n[0] * self.scales.x * (own[across] - 0.5);
                    const y = @as(f64, @floatFromInt(self.yOf(i))) + n[0] * self.scales.y * (own[down] - 0.5);
                    to.* = self.at(in, @intFromFloat(@round(std.math.clamp(x, -1e6, 1e6))), @intFromFloat(@round(std.math.clamp(y, -1e6, 1e6))));
                }
                // (What is moved has the light that it had.)
                return self.cut(out, step);
            },
            .convolve => self.convolve(out, try self.input(step.in, step), step),
            .lighting => self.light(out, try self.input(step.in, step), step),
            .image => {
                self.image(out, n);
                return self.cut(out, step);
            },
            .pattern => {
                const drawer = self.drawer orelse return;
                const own = try drawer.draw(drawer.context, @intFromFloat(n[0]), self.matrix, self.box);
                defer drawer.allocator.free(own);
                for (out, own) |*to, pixel| to.* = pixels.exact(pixel);
                return self.cut(out, step);
            },
            _ => {},
        }
        if (step.light == .linear) lit(out, out, &from_linear);
        return self.cut(out, step);
    }

    /// Nothing of `out` outside of the step's rectangle.
    fn cut(self: *const Running, out: []Exact, step: *const Step) void {
        const seen = onPixels(&step.region, self.matrix).within(self.box);
        if (seen.isEmpty()) return @memset(out, none);
        for (0..self.height) |y| {
            const row = out[y * self.width ..][0..self.width];
            const from_top = self.box.top + @as(i32, @intCast(y));
            if (from_top < seen.top or from_top >= seen.bottom) {
                @memset(row, none);
                continue;
            }
            @memset(row[0..@intCast(seen.left - self.box.left)], none);
            @memset(row[@intCast(seen.right - self.box.left)..], none);
        }
    }

    fn xOf(self: *const Running, i: usize) i64 {
        return @intCast(i % self.width);
    }

    fn yOf(self: *const Running, i: usize) i64 {
        return @intCast(i / self.width);
    }

    fn at(self: *const Running, in: []const Exact, x: i64, y: i64) Exact {
        if (x < 0 or y < 0 or x >= self.width or y >= self.height) return none;
        return in[@as(usize, @intCast(y)) * self.width + @as(usize, @intCast(x))];
    }

    /// Where the middle of pixel `i` is in the coordinates of the list.
    fn pointOf(self: *const Running, i: usize) [2]f64 {
        const p = self.back.apply(.{ .x = @floatFromInt(self.xOf(i) + self.box.left), .y = @floatFromInt(self.yOf(i) + self.box.top) });
        return .{ p.x, p.y };
    }

    /// 9.17: each part by itself, across and then down.
    fn thicken(self: *const Running, out: []Exact, in: []const Exact, n: *const [20]f32) Allocator.Error!void {
        const across: usize = @intFromFloat(@round(@min(4096, n[0] * self.scales.x)));
        const down: usize = @intFromFloat(@round(@min(4096, n[1] * self.scales.y)));
        // "A negative or zero value disables the effect of the given filter primitive (i.e., the result is the filter input image)."
        if (n[0] <= 0 and n[1] <= 0) return @memcpy(out, in);
        const between = try self.arena.alloc(Exact, in.len);
        const longest = @max(self.width + 2 * across, self.height + 2 * down);
        const room = [2][]Lanes{ try self.arena.alloc(Lanes, longest), try self.arena.alloc(Lanes, longest) };
        switch (n[2] != 0) {
            inline else => |grows| {
                for (0..self.height) |y| spread(grows, 1, between[y * self.width ..], in[y * self.width ..], self.width, 1, across, room);
                var x: usize = 0;
                while (x + lanes <= self.width) : (x += lanes) spread(grows, lanes, out[x..], between[x..], self.height, self.width, down, room);
                while (x < self.width) : (x += 1) spread(grows, 1, out[x..], between[x..], self.height, self.width, down, room);
            },
        }
    }

    const lanes = 4;
    const Lanes = [lanes]Exact;

    /// Of `many` lines beside one another, `count` colours each and `stride` from one to the next: each is the most of those that are up to `reach` before it and behind it, or the least. Beyond the ends
    /// there is nothing.
    ///
    /// However wide that is, it takes three looks at each: a line is cut into pieces as long as what is looked at, so that any such stretch is the end of one piece and the beginning of the next, and of
    /// each piece all beginnings and all ends are known (van Herk, "A fast algorithm for local minimum and maximum filters on rectangular and octagonal kernels", 1992; Gil and Werman, "Computing 2-D
    /// min, median, and max filters", 1993).
    fn spread(comptime grows: bool, comptime many: usize, out: []Exact, in: []const Exact, count: usize, stride: usize, reach: usize, room: [2][]Lanes) void {
        const begun, const ended = room;
        const long = 2 * reach + 1;
        const all = count + 2 * reach;
        const own = struct {
            fn read(from: []const Exact, i: usize, k: usize, r: usize, n: usize, by: usize) callconv(hot) Exact {
                return if (i < r or i >= r + n) none else from[(i - r) * by + k];
            }
            fn of(a: Exact, b: Exact) callconv(hot) Exact {
                return if (grows) @max(a, b) else @min(a, b);
            }
        };
        for (0..all) |i| inline for (0..many) |k| {
            const color = own.read(in, i, k, reach, count, stride);
            begun[i][k] = if (i % long == 0) color else own.of(begun[i - 1][k], color);
        };
        var i = all;
        while (i != 0) {
            i -= 1;
            inline for (0..many) |k| {
                const color = own.read(in, i, k, reach, count, stride);
                ended[i][k] = if ((i + 1) % long == 0 or i + 1 == all) color else own.of(ended[i + 1][k], color);
            }
        }
        for (0..count) |n| inline for (0..many) |k| {
            out[n * stride + k] = own.of(ended[n][k], begun[n + 2 * reach][k]);
        };
    }

    /// 9.9.
    fn convolve(self: *const Running, out: []Exact, in: []const Exact, step: *const Step) void {
        const n = &step.numbers;
        const kernel = dl.some(self.list.tables.numbers, step.more);
        const columns: usize = @intFromFloat(n[0]);
        const rows: usize = @intFromFloat(n[1]);
        const keeps = n[6] != 0;
        const wide: i64 = @intCast(self.width);
        const high: i64 = @intCast(self.height);
        for (out, in, 0..) |*to, own, i| {
            var sum: Exact = none;
            for (0..rows) |row| for (0..columns) |column| {
                var x = self.xOf(i) - @as(i64, @intFromFloat(n[2])) + @as(i64, @intCast(column));
                var y = self.yOf(i) - @as(i64, @intFromFloat(n[3])) + @as(i64, @intCast(row));
                if (n[7] == 0) {
                    x = std.math.clamp(x, 0, wide - 1);
                    y = std.math.clamp(y, 0, high - 1);
                } else if (n[7] == 1) {
                    x = @mod(x, wide);
                    y = @mod(y, high);
                }
                const color = self.at(in, x, y);
                const weight: Exact = @splat(kernel[kernel.len - 1 - (row * columns + column)]);
                sum += weight * (if (keeps) @as(Exact, divided(color)) else color);
            };
            sum = sum / @as(Exact, @splat(n[4]));
            if (keeps) {
                const plain = clamped(sum + @as(Exact, @splat(n[5])));
                to.* = .{ plain[0] * own[3], plain[1] * own[3], plain[2] * own[3], own[3] };
            } else {
                const alpha = std.math.clamp(sum[3] + n[5], 0, 1);
                to.* = @min(clamped(sum + @as(Exact, @splat(n[5] * alpha))), @as(Exact, @splat(alpha)));
                to.*[3] = alpha;
            }
        }
    }

    /// 9.12 and 9.21: how the surface that the alpha of `in` is looks in the light.
    fn light(self: *const Running, out: []Exact, in: []const Exact, step: *const Step) void {
        const n = &step.numbers;
        const is_specular = n[0] != 0;
        const height: f64 = n[1];
        const kind = n[4];
        const color: [3]f64 = if (step.light == .linear) .{ linear(n[13]), linear(n[14]), linear(n[15]) } else .{ n[13], n[14], n[15] };
        const wide: i64 = @intCast(self.width);
        const high: i64 = @intCast(self.height);
        for (out, 0..) |*to, i| {
            const x = self.xOf(i);
            const y = self.yOf(i);
            var around: [3][3]f64 = undefined;
            for (&around, 0..) |*row, down| for (row, 0..) |*a, across| {
                const nx = std.math.clamp(x + @as(i64, @intCast(across)) - 1, 0, wide - 1);
                const ny = std.math.clamp(y + @as(i64, @intCast(down)) - 1, 0, high - 1);
                a.* = in[@as(usize, @intCast(ny)) * self.width + @as(usize, @intCast(nx))][3];
            };
            const normal = unit(.{
                -height * self.scales.x * ((around[0][2] + 2 * around[1][2] + around[2][2]) - (around[0][0] + 2 * around[1][0] + around[2][0])) / 4,
                -height * self.scales.y * ((around[2][0] + 2 * around[2][1] + around[2][2]) - (around[0][0] + 2 * around[0][1] + around[0][2])) / 4,
                1,
            });
            const p = self.pointOf(i);
            const to_light = if (kind == 0) unit(.{ n[5], n[6], n[7] }) else unit(.{ n[5] - p[0], n[6] - p[1], n[7] - height * around[1][1] });
            var strength: f64 = 1;
            if (kind == 2) {
                const axis = unit(.{ n[8] - n[5], n[9] - n[6], n[10] - n[7] });
                const along = -dot(to_light, axis);
                strength = if (along <= 0 or along < n[12]) 0 else std.math.pow(f64, along, n[11]);
            }
            const amount = if (is_specular) amount: {
                const half = unit(.{ to_light[0], to_light[1], to_light[2] + 1 });
                break :amount n[2] * std.math.pow(f64, @max(0, dot(normal, half)), n[3]);
            } else n[2] * @max(0, dot(normal, to_light));
            var own: [4]f32 = undefined;
            for (own[0..3], color) |*part, c| part.* = @floatCast(std.math.clamp(amount * strength * c, 0, 1));
            own[3] = if (is_specular) @max(own[0], own[1], own[2]) else 1;
            to.* = own;
        }
    }

    fn image(self: *const Running, out: []Exact, n: *const [20]f32) void {
        const its = &self.list.images[@intFromFloat(n[0])];
        const wide: f64 = @floatFromInt(its.width);
        const high: f64 = @floatFromInt(its.height);
        if (!(n[3] > 0 and n[4] > 0) or its.width == 0 or its.height == 0) return;
        for (out, 0..) |*to, i| {
            const p = self.pointOf(i);
            const x = (p[0] + 0.5 / self.scales.x - n[1]) / n[3] * wide - 0.5;
            const y = (p[1] + 0.5 / self.scales.y - n[2]) / n[4] * high - 0.5;
            if (!(x > -0.5 and y > -0.5 and x < wide - 0.5 and y < high - 0.5)) continue;
            const left = @floor(x);
            const top = @floor(y);
            var sum: Exact = none;
            for ([_][2]f64{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1 } }) |corner| {
                const cx: usize = @intFromFloat(std.math.clamp(left + corner[0], 0, wide - 1));
                const cy: usize = @intFromFloat(std.math.clamp(top + corner[1], 0, high - 1));
                const from = (cy * its.width + cx) * 4;
                if (from + 4 > its.pixels.len) continue;
                const b = its.pixels[from..][0..4];
                const alpha = @as(f32, @floatFromInt(b[3])) / 255;
                const weight = (1 - @abs(x - left - corner[0])) * (1 - @abs(y - top - corner[1]));
                sum += @as(Exact, @splat(@floatCast(weight))) * Exact{ @as(f32, @floatFromInt(b[0])) / 255 * alpha, @as(f32, @floatFromInt(b[1])) / 255 * alpha, @as(f32, @floatFromInt(b[2])) / 255 * alpha, alpha };
            }
            to.* = sum;
        }
    }
};

fn unit(v: [3]f64) [3]f64 {
    const long = @sqrt(dot(v, v));
    return if (long > 0) .{ v[0] / long, v[1] / long, v[2] / long } else .{ 0, 0, 1 };
}

fn dot(a: [3]f64, b: [3]f64) f64 {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
}

fn clamped(color: Exact) Exact {
    return @min(@max(color, none), @as(Exact, @splat(1)));
}

/// Not multiplied with its alpha.
fn divided(color: Exact) Exact {
    const alpha = color[3];
    return if (alpha > 0) color / Exact{ alpha, alpha, alpha, 1 } else none;
}

fn colored(numbers: *const [20]f32, color: Exact) Exact {
    const plain = divided(color);
    var out: Exact = undefined;
    inline for (0..4) |row| {
        const own: Exact = numbers[5 * row ..][0..4].*;
        out[row] = @reduce(.Add, own * plain) + numbers[5 * row + 4];
    }
    out = clamped(out);
    return out * Exact{ out[3], out[3], out[3], 1 };
}

/// The colours of `from` with each of their three parts as `curve` has it, in `to`, which may be the same.
fn lit(to: []Exact, from: []const Exact, curve: *const Curve) void {
    // (What is next to one another is mostly of one colour.)
    var last: Exact = none;
    var made: Exact = none;
    for (to, from) |*own, color| {
        if (!@reduce(.And, color == last)) {
            last = color;
            made = curve.of(color);
        }
        own.* = made;
    }
}

/// A function of 0 to 1 by its values at places as far from one another as the next, and straight between two: nowhere a 10,000th off, where a byte is a 255th. (Every pixel of a filter in linear light
/// goes there and back, three parts of it, and a power is some hundred instructions.)
const Curve = struct {
    values: [steps + 2]f32,

    const steps = 4096;

    /// All places at once: the compiler makes both curves for every program, and took a quarter of a millisecond for each power by itself (two seconds, GitHub #2611). In f64, so each value
    /// is the nearest that an f32 has.
    const All = @Vector(steps + 2, f64);
    const places: All = places: {
        @setEvalBranchQuota(10_000);
        var out: [steps + 2]f64 = undefined;
        for (&out, 0..) |*place, i| place.* = @as(f64, @floatFromInt(@min(i, steps))) / steps;
        break :places out;
    };

    /// `low` up to `end`, and `high` from there on.
    fn init(comptime end: f64, comptime low: All, comptime high: All) Curve {
        return .{ .values = @as(@Vector(steps + 2, f32), @floatCast(@select(f64, places <= all(end), low, high))) };
    }

    fn all(comptime number: f64) All {
        return @splat(number);
    }

    fn power(comptime of_all: All, comptime exponent: f64) All {
        return @exp(@log(of_all) * all(exponent));
    }

    fn of(self: *const Curve, color: Exact) Exact {
        const alpha = color[3];
        if (!(alpha > 0)) return none;
        const whole: Exact = .{ alpha, alpha, alpha, 1 };
        const at = clamped(color / whole) * @as(Exact, @splat(steps));
        const below = @floor(at);
        const place: @Vector(4, u32) = @intFromFloat(below);
        const v = &self.values;
        const first: Exact = .{ v[place[0]], v[place[1]], v[place[2]], 1 };
        const second: Exact = .{ v[place[0] + 1], v[place[1] + 1], v[place[2] + 1], 1 };
        var out = (first + (at - below) * (second - first)) * whole;
        out[3] = alpha;
        return out;
    }
};

const to_linear: Curve = .init(0.04045, Curve.places / Curve.all(12.92), Curve.power((Curve.places + Curve.all(0.055)) / Curve.all(1.055), 2.4));
const from_linear: Curve = .init(0.0031308, Curve.places * Curve.all(12.92), Curve.all(1.055) * Curve.power(Curve.places, 1.0 / 2.4) - Curve.all(0.055));

test "the curves of the light are what their powers say" {
    const testing = std.testing;
    var prng: std.Random.DefaultPrng = .init(testing.random_seed);
    const random = prng.random();
    for (0..20_000) |i| {
        const alpha = if (i % 3 == 0) 1 else random.float(f32);
        const plain: [3]f32 = if (i < 256) @splat(@as(f32, @floatFromInt(i)) / 255) else .{ random.float(f32), random.float(f32), random.float(f32) };
        const color: Exact = .{ plain[0] * alpha, plain[1] * alpha, plain[2] * alpha, alpha };
        const light: [4]f32 = to_linear.of(color);
        const back: [4]f32 = from_linear.of(color);
        for (plain, light[0..3], back[0..3]) |c, one, other| {
            try testing.expectApproxEqAbs(linear(c) * alpha, one, 1e-6);
            try testing.expectApproxEqAbs(bent(c) * alpha, other, 1e-4);
        }
        try testing.expect(light[3] == alpha and back[3] == alpha);
    }
    // Nothing is nothing, more than all of it is all, and what is no number ends nothing.
    try testing.expectEqual(@as([4]f32, none), @as([4]f32, to_linear.of(none)));
    const all: [4]f32 = from_linear.of(.{ 1, 0.5, 9, 0.5 });
    for (all) |part| try testing.expectApproxEqAbs(0.5, part, 1e-6);
    _ = from_linear.of(.{ std.math.nan(f32), std.math.inf(f32), 0, 1 });
}

/// What the curves are made of, one number at a time: the test's.
fn linear(c: f32) f32 {
    return if (c <= 0.04045) c / 12.92 else std.math.pow(f32, (c + 0.055) / 1.055, 2.4);
}

fn bent(c: f32) f32 {
    return if (c <= 0.0031308) c * 12.92 else 1.055 * std.math.pow(f32, c, 1.0 / 2.4) - 0.055;
}

/// 9.8, "component transfer": a kind, how many numbers, and those.
fn transferred(function: []const f32, c: f32) f32 {
    const v = function[2..];
    const out = switch (@as(u8, @intFromFloat(function[0]))) {
        1 => table: {
            if (v.len == 0) return c;
            if (v.len == 1) break :table v[0];
            const last: f32 = @floatFromInt(v.len - 1);
            const k: usize = @intFromFloat(@min(last - 1, @floor(c * last)));
            break :table v[k] + (c * last - @as(f32, @floatFromInt(k))) * (v[k + 1] - v[k]);
        },
        2 => if (v.len == 0) return c else v[@intFromFloat(@min(@as(f32, @floatFromInt(v.len - 1)), @floor(c * @as(f32, @floatFromInt(v.len)))))],
        3 => v[0] * c + v[1],
        4 => v[0] * std.math.pow(f32, c, v[1]) + v[2],
        else => return c,
    };
    return std.math.clamp(if (std.math.isNan(out)) 0 else out, 0, 1);
}

/// 9.20: Perlin's noise with the numbers that the specification gives in C, so that every browser's is the same.
const Noise = struct {
    lattice: [size + size + 2]usize,
    gradient: [4][size + size + 2][2]f64,

    const size = 256;
    const origin = 4096;

    /// "Produces results in the range [1, 2**31 - 2]."
    fn next(seed: i64) i64 {
        const m = 2147483647;
        const q = 127773;
        const r = 2836;
        const out = 16807 * @rem(seed, q) - r * @divTrunc(seed, q);
        return if (out <= 0) out + m else out;
    }

    fn init(self: *Noise, given: f32) void {
        var seed: i64 = @intFromFloat(@trunc(std.math.clamp(@as(f64, given), -2147483648, 2147483647)));
        if (seed <= 0) seed = @rem(-seed, 2147483646) + 1;
        if (seed > 2147483646) seed = 2147483646;
        for (0..4) |k| for (0..size) |i| {
            self.lattice[i] = i;
            for (0..2) |j| {
                seed = next(seed);
                self.gradient[k][i][j] = @as(f64, @floatFromInt(@rem(seed, size + size) - size)) / size;
            }
            const g = &self.gradient[k][i];
            const long = geometry.long(g[0], g[1]);
            if (long > 0) g.* = .{ g[0] / long, g[1] / long };
        };
        var i: usize = size - 1;
        while (i > 0) : (i -= 1) {
            seed = next(seed);
            std.mem.swap(usize, &self.lattice[i], &self.lattice[@intCast(@rem(seed, size))]);
        }
        for (0..size + 2) |j| {
            self.lattice[size + j] = self.lattice[j];
            for (0..4) |k| self.gradient[k][size + j] = self.gradient[k][j];
        }
    }

    const Stitch = struct { width: i64, height: i64, wrap_x: i64, wrap_y: i64 };

    fn noise(self: *const Noise, channel: usize, x: f64, y: f64, stitch: ?*const Stitch) f64 {
        const tx = x + origin;
        const ty = y + origin;
        var bx0: i64 = @intFromFloat(@trunc(tx));
        var bx1 = bx0 + 1;
        const rx0 = tx - @trunc(tx);
        const rx1 = rx0 - 1;
        var by0: i64 = @intFromFloat(@trunc(ty));
        var by1 = by0 + 1;
        const ry0 = ty - @trunc(ty);
        const ry1 = ry0 - 1;
        if (stitch) |s| {
            if (bx0 >= s.wrap_x) bx0 -= s.width;
            if (bx1 >= s.wrap_x) bx1 -= s.width;
            if (by0 >= s.wrap_y) by0 -= s.height;
            if (by1 >= s.wrap_y) by1 -= s.height;
        }
        const x0: usize = @intCast(bx0 & 0xFF);
        const x1: usize = @intCast(bx1 & 0xFF);
        const y0: usize = @intCast(by0 & 0xFF);
        const y1: usize = @intCast(by1 & 0xFF);
        const i = self.lattice[x0];
        const j = self.lattice[x1];
        const g = &self.gradient[channel];
        const sx = rx0 * rx0 * (3 - 2 * rx0);
        const sy = ry0 * ry0 * (3 - 2 * ry0);
        const a = mixed(sx, along(&g[self.lattice[i + y0]], rx0, ry0), along(&g[self.lattice[j + y0]], rx1, ry0));
        const b = mixed(sx, along(&g[self.lattice[i + y1]], rx0, ry1), along(&g[self.lattice[j + y1]], rx1, ry1));
        return mixed(sy, a, b);
    }

    fn along(g: *const [2]f64, x: f64, y: f64) f64 {
        return x * g[0] + y * g[1];
    }

    fn mixed(t: f64, a: f64, b: f64) f64 {
        return a + t * (b - a);
    }

    fn turbulence(self: *const Noise, channel: usize, point: [2]f64, n: *const [20]f32, tile: *const dl.Rect) f64 {
        var fx: f64 = n[0];
        var fy: f64 = n[1];
        const octaves: usize = @intFromFloat(n[2]);
        const is_fractal = n[4] != 0;
        var stitch: Stitch = undefined;
        const stitches = n[5] != 0;
        if (stitches) {
            if (fx != 0) fx = fitted(fx, tile.width);
            if (fy != 0) fy = fitted(fy, tile.height);
            stitch.width = @intFromFloat(@min(1e9, tile.width * fx + 0.5));
            stitch.height = @intFromFloat(@min(1e9, tile.height * fy + 0.5));
            stitch.wrap_x = @as(i64, @intFromFloat(std.math.clamp(tile.x * fx + origin, -1e12, 1e12))) + stitch.width;
            stitch.wrap_y = @as(i64, @intFromFloat(std.math.clamp(tile.y * fy + origin, -1e12, 1e12))) + stitch.height;
        }
        var sum: f64 = 0;
        var x = point[0] * fx;
        var y = point[1] * fy;
        var ratio: f64 = 1;
        for (0..octaves) |_| {
            if (!(@abs(x) < 1e12 and @abs(y) < 1e12)) break;
            const own = self.noise(channel, x, y, if (stitches) &stitch else null);
            sum += (if (is_fractal) own else @abs(own)) / ratio;
            x *= 2;
            y *= 2;
            ratio *= 2;
            if (stitches) {
                stitch.width *= 2;
                stitch.wrap_x = 2 * stitch.wrap_x - origin;
                stitch.height *= 2;
                stitch.wrap_y = 2 * stitch.wrap_y - origin;
            }
        }
        return std.math.clamp(if (is_fractal) (sum + 1) / 2 else sum, 0, 1);
    }

    /// "When stitching tiled turbulence, the frequencies must be adjusted so that the tile borders will be continuous."
    fn fitted(frequency: f64, long: f64) f64 {
        if (!(long > 0)) return frequency;
        const low = @floor(long * frequency) / long;
        const high = @ceil(long * frequency) / long;
        return if (low > 0 and frequency / low < high / frequency) low else high;
    }
};

test "each step of a filter does what its text says" {
    const testing = std.testing;
    var b: dl.Builder = .init(testing.allocator);
    defer b.deinit();
    const everywhere: dl.Rect = .of(0, 0, 4, 1);
    const table = try b.numbersOf(&.{ 1, 2, 1, 0, 0, 0, 0, 0, 0, 0 });
    const kernel = try b.numbersOf(&.{ 1, 0, 0 });
    // Of a red pixel among nothing.
    const Row = struct { dl.FilterStep, [4][4]u8 };
    const nothing = [4]u8{ 0, 0, 0, 0 };
    const red = [4]u8{ 255, 0, 0, 255 };
    const rows = [_]Row{
        .{ .{ .op = .offset, .region = everywhere, .numbers = @as([2]f32, .{ 1, 0 }) ++ @as([18]f32, @splat(0)) }, .{ nothing, nothing, red, nothing } },
        .{ .{ .op = .offset, .region = .of(0, 0, 2, 1), .numbers = @as([2]f32, .{ 1, 0 }) ++ @as([18]f32, @splat(0)) }, .{ nothing, nothing, nothing, nothing } },
        .{ .{ .op = .flood, .region = .of(2, 0, 1, 1), .numbers = @as([4]f32, .{ 0, 0, 1, 1 }) ++ @as([16]f32, @splat(0)) }, .{ nothing, nothing, .{ 0, 0, 255, 255 }, nothing } },
        .{ .{ .op = .blend, .in = dl.FilterStep.from_alpha, .region = everywhere }, .{ nothing, .{ 0, 0, 0, 255 }, nothing, nothing } },
        .{ .{ .op = .arithmetic, .region = everywhere, .numbers = @as([4]f32, .{ 0, 0.5, 0, 0 }) ++ @as([16]f32, @splat(0)) }, .{ nothing, .{ 128, 0, 0, 128 }, nothing, nothing } },
        .{ .{ .op = .transfer, .region = everywhere, .more = table }, .{ nothing, .{ 0, 0, 0, 255 }, nothing, nothing } },
        .{ .{ .op = .morphology, .region = everywhere, .numbers = @as([3]f32, .{ 1, 0, 1 }) ++ @as([17]f32, @splat(0)) }, .{ red, red, red, nothing } },
        .{ .{ .op = .morphology, .region = everywhere, .numbers = @as([3]f32, .{ 1, 0, 0 }) ++ @as([17]f32, @splat(0)) }, .{ nothing, nothing, nothing, nothing } },
        .{ .{ .op = .tile, .region = everywhere, .numbers = @as([4]f32, .{ 0, 0, 2, 1 }) ++ @as([16]f32, @splat(0)) }, .{ nothing, red, nothing, red } },
        .{ .{ .op = .convolve, .region = everywhere, .numbers = @as([8]f32, .{ 3, 1, 1, 0, 1, 0, 0, 2 }) ++ @as([12]f32, @splat(0)), .more = kernel }, .{ red, nothing, nothing, nothing } },
        .{ .{ .op = .offset, .region = everywhere, .light = .linear }, .{ nothing, red, nothing, nothing } },
    };
    var ranges: [rows.len]dl.Range = undefined;
    for (rows, &ranges) |row, *range| range.* = try b.stepsOf(&.{row[0]});
    var owned = try b.finish(.{ .x = 4, .y = 1 });
    defer owned.deinit();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var source = [_]Exact{ none, .{ 1, 0, 0, 1 }, none, none };
    const box: Box = .{ .right = 4, .bottom = 1 };
    for (rows, ranges, 0..) |row, range, i| {
        const made = try run(arena.allocator(), &owned.list, &.{ .kind = .steps, .numbers = @as([4]f32, .{ 0, 0, 4, 1 }) ++ @as([16]f32, @splat(0)), .steps = range }, &.identity, &.{ .box = box, .data = &source }, box, null);
        try testing.expectEqual(box, made.box);
        for (made.data, row[1], 0..) |color, want, x| {
            const got: [4]u8 = @bitCast(pixels.rounded(color));
            testing.expectEqual(want, got) catch |err| {
                std.debug.print("row {d} ({s}), pixel {d}\n", .{ i, @tagName(row[0].op), x });
                return err;
            };
        }
    }
}

test "the noise is the specification's" {
    const noise = try std.testing.allocator.create(Noise);
    defer std.testing.allocator.destroy(noise);
    noise.init(0);
    // "seed ... 1: after 10,000 calls 1043618065" (the reference code's own check).
    var seed: i64 = 1;
    for (0..10_000) |_| seed = Noise.next(seed);
    try std.testing.expectEqual(1043618065, seed);
    var seen: [Noise.size]bool = @splat(false);
    for (noise.lattice[0..Noise.size]) |i| seen[i] = true;
    for (seen) |is_there| try std.testing.expect(is_there);
}
