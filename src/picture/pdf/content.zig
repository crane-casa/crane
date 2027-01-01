//! One stream of drawing (7.8): a page's, a form's (a layer) or a tile's. It knows which colours are set, so that none is set twice, which clips are open, and what it uses, which its
//! dictionary of resources has to name.

const std = @import("std");
const files = @import("file.zig");
const shapes = @import("shapes.zig");
const Allocator = std.mem.Allocator;
const Text = files.Text;
const Ref = files.Ref;

pub const Rgb = [3]f32;

pub const Content = struct {
    allocator: Allocator,
    text: Text,
    uses: std.AutoArrayHashMapUnmanaged(Use, void) = .empty,
    /// From the numbers that are written in it to the space that it began with, which is where a pattern's matrix leads to (8.7.3.1).
    outer: shapes.Matrix = .identity,
    now: State = .{},
    saved: std.ArrayList(State) = .empty,
    /// The clips that are open, as they were written: for `takeSoFar`.
    clips: std.ArrayList(Clip) = .empty,
    /// Something in it is seen through a mask.
    has_mask: bool = false,

    /// What a stream may use; the letter is how its names begin.
    pub const Kind = enum(u8) {
        state = 'G',
        object = 'X',
        font = 'F',
        pattern = 'P',
        shading = 'S',

        fn entry(self: Kind) []const u8 {
            return switch (self) {
                .state => "ExtGState",
                .object => "XObject",
                .font => "Font",
                .pattern => "Pattern",
                .shading => "Shading",
            };
        }
    };

    pub const Use = struct { kind: Kind, ref: Ref };
    const Clip = struct { start: usize, end: usize };

    const State = struct {
        fill: Rgb = @splat(0),
        stroke: Rgb = @splat(0),
        /// The dictionary of graphics state that holds. 0: what a stream begins with.
        state: Ref = 0,
    };

    pub fn init(allocator: Allocator) Content {
        return .{ .allocator = allocator, .text = .init(allocator) };
    }

    pub fn deinit(self: *Content) void {
        self.text.deinit();
        self.uses.deinit(self.allocator);
        self.saved.deinit(self.allocator);
        self.clips.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn isEmpty(self: *const Content) bool {
        return self.text.bytes.items.len == 0;
    }

    pub fn save(self: *Content) Allocator.Error!void {
        try self.saved.append(self.allocator, self.now);
        try self.text.add("q\n");
    }

    pub fn restore(self: *Content) Allocator.Error!void {
        self.now = self.saved.pop().?;
        const text = &self.text.bytes;
        // (What was opened for nothing goes.)
        if (std.mem.endsWith(u8, text.items, "q\n") and (text.items.len == 2 or text.items[text.items.len - 3] == '\n')) text.items.len -= 2 else try self.text.add("Q\n");
    }

    /// Opens a clip: `path` is one, and `rule` what is inside of it.
    pub fn clip(self: *Content, path: []const u8, rule: Rule) Allocator.Error!void {
        try self.clips.ensureUnusedCapacity(self.allocator, 1);
        try self.save();
        const start = self.text.bytes.items.len;
        try self.text.add(path);
        try self.text.add(if (rule == .evenodd) "W* n\n" else "W n\n");
        self.clips.appendAssumeCapacity(.{ .start = start, .end = self.text.bytes.items.len });
    }

    pub fn unclip(self: *Content) Allocator.Error!void {
        const last = self.clips.pop().?;
        const text = &self.text.bytes;
        // (Nor does a clip with nothing in it stay.)
        if (text.items.len == last.end) {
            text.items.len = last.start - 2;
            self.now = self.saved.pop().?;
        } else try self.restore();
    }

    pub const Rule = enum { nonzero, evenodd };

    /// The dictionary of resources has to name it.
    pub fn use(self: *Content, kind: Kind, ref: Ref) Allocator.Error!void {
        try self.uses.put(self.allocator, .{ .kind = kind, .ref = ref }, {});
    }

    pub fn name(self: *Content, kind: Kind, ref: Ref) Allocator.Error!void {
        try self.use(kind, ref);
        try self.text.print("/{c}{d} ", .{ @backingInt(kind), ref });
    }

    pub fn fillColor(self: *Content, color: Rgb) Allocator.Error!void {
        if (std.meta.eql(self.now.fill, color)) return;
        self.now.fill = color;
        try self.setColor(color, "g\n", "rg\n");
    }

    pub fn strokeColor(self: *Content, color: Rgb) Allocator.Error!void {
        if (std.meta.eql(self.now.stroke, color)) return;
        self.now.stroke = color;
        try self.setColor(color, "G\n", "RG\n");
    }

    fn setColor(self: *Content, of: Rgb, grey: []const u8, rgb: []const u8) Allocator.Error!void {
        const is_grey = of[0] == of[1] and of[1] == of[2];
        for (of[0..if (is_grey) 1 else 3]) |part| try self.text.place(part);
        try self.text.add(if (is_grey) grey else rgb);
    }

    /// (After a pattern the colour is one no longer.)
    pub fn forgetFill(self: *Content) void {
        self.now.fill = @splat(std.math.nan(f32));
    }

    pub fn setState(self: *Content, ref: Ref) Allocator.Error!void {
        if (self.now.state == ref) return;
        self.now.state = ref;
        try self.name(.state, ref);
        try self.text.add("gs\n");
    }

    /// `/Resources` and what it uses.
    pub fn resources(self: *const Content, out: *Text) Allocator.Error!void {
        return resourcesOf(self.uses.keys(), out);
    }

    pub fn resourcesOf(uses: []const Use, out: *Text) Allocator.Error!void {
        try out.add("/Resources<<");
        for ([_]Kind{ .state, .object, .font, .pattern, .shading }) |kind| {
            var is_first = true;
            for (uses) |own| {
                if (own.kind != kind) continue;
                if (is_first) try out.print("/{s}<<", .{kind.entry()});
                is_first = false;
                try out.print("/{c}{d} {d} 0 R", .{ @backingInt(kind), own.ref, own.ref });
            }
            if (!is_first) try out.add(">>");
        }
        try out.add(">>");
    }

    /// What `own` has comes next.
    pub fn take(self: *Content, own: *const Content) Allocator.Error!void {
        try self.text.add(own.text.bytes.items);
        for (own.uses.keys()) |its| try self.uses.put(self.allocator, its, {});
        self.has_mask = self.has_mask or own.has_mask;
    }

    /// All that is there leaves, whole, as if every clip had ended, and the stream begins anew without its clips: `reopen` opens them.
    pub const SoFar = struct {
        content: Content,
        /// The clips that were open, each as a path and what makes a clip of it.
        clips: [][]u8,

        pub fn deinit(self: *SoFar) void {
            for (self.clips) |one| self.content.allocator.free(one);
            self.content.allocator.free(self.clips);
            self.content.deinit();
        }
    };

    pub fn takeSoFar(self: *Content) Allocator.Error!SoFar {
        const allocator = self.allocator;
        const clips = try allocator.alloc([]u8, self.clips.items.len);
        var n: usize = 0;
        errdefer {
            for (clips[0..n]) |one| allocator.free(one);
            allocator.free(clips);
        }
        for (self.clips.items, clips) |one, *to| {
            to.* = try allocator.dupe(u8, self.text.bytes.items[one.start..one.end]);
            n += 1;
        }
        for (clips) |_| try self.text.add("Q\n");
        const taken = self.*;
        self.* = .init(allocator);
        self.outer = taken.outer;
        return .{ .content = taken, .clips = clips };
    }

    pub fn reopen(self: *Content, clips: []const []const u8) Allocator.Error!void {
        for (clips) |one| {
            try self.clips.ensureUnusedCapacity(self.allocator, 1);
            try self.save();
            const start = self.text.bytes.items.len;
            try self.text.add(one);
            self.clips.appendAssumeCapacity(.{ .start = start, .end = self.text.bytes.items.len });
        }
    }
};

const testing = std.testing;

test "a colour is set once, and what draws nothing is not there" {
    var content: Content = .init(testing.allocator);
    defer content.deinit();
    try content.fillColor(.{ 1, 0, 0 });
    try content.fillColor(.{ 1, 0, 0 });
    try content.clip("0 0 1 1 re\n", .nonzero);
    try content.unclip();
    try content.save();
    try content.restore();
    try content.clip("0 0 5 5 re\n", .evenodd);
    try content.fillColor(.{ 0.5, 0.5, 0.5 });
    try content.text.add("0 0 1 1 re f\n");
    try content.unclip();
    try content.fillColor(.{ 1, 0, 0 });
    try testing.expectEqualStrings("1 0 0 rg\nq\n0 0 5 5 re\nW* n\n0.5 g\n0 0 1 1 re f\nQ\n", content.text.bytes.items);
}

test "what is there so far is taken with its clips closed" {
    var content: Content = .init(testing.allocator);
    defer content.deinit();
    try content.clip("0 0 5 5 re\n", .nonzero);
    try content.text.add("0 0 1 1 re f\n");
    var so_far = try content.takeSoFar();
    defer so_far.deinit();
    try testing.expectEqualStrings("q\n0 0 5 5 re\nW n\n0 0 1 1 re f\nQ\n", so_far.content.text.bytes.items);
    try content.reopen(so_far.clips);
    try content.text.add("2 2 1 1 re f\n");
    try content.unclip();
    try testing.expectEqualStrings("q\n0 0 5 5 re\nW n\n2 2 1 1 re f\nQ\n", content.text.bytes.items);
}
