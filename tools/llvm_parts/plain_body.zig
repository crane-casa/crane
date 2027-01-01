//! What a function's body does, however many blocks it is written in.
//!
//! With debug information the compiler (Zig 0.17.1) writes more blocks, by all appearances one for each call that it
//! copies into its caller. One jump goes to such a block, and it begins with a value that is what comes from that jump.
//! A release for arm64 Linux had 2,097,057 jumps and 259,751 values that depend on one, and without debug information
//! 1,908,940 and 215,965; of everything else the numbers were the same within one in a hundred. Its functions are to have the same names, because a
//! counted profile is recorded of a program that has debug information: of 88,732 functions that ran 25,269 had
//! another one, and a quarter of the counts were lost (GitHub #2039).
//!
//! So a block that only one jump goes to, and always, is a piece of the one that ends with that jump. The blocks
//! are gone through as they are reached, the first of a jump's first, because the compiler numbers a block when it
//! comes to the call and not to what follows it. A value that is always one other is that other.

const std = @import("std");
const records = @import("records.zig");
const split = @import("split.zig");
const Splitter = split.Splitter;
const Error = split.Error;
const Allocator = std.mem.Allocator;
const code = records.body_code;

pub const Body = struct {
    memory: Allocator,
    /// The number of the body's first value: its first argument.
    first: u32 = 0,
    blocks: std.ArrayList(Block) = .empty,
    /// The blocks in the order in which they are reached.
    order: std.ArrayList(u32) = .empty,
    /// Of each value of the body what it is: `first` and its place among those that are something of their own,
    /// or the number of one of the module's.
    values: std.ArrayList(u32) = .empty,
    edges: std.ArrayList(u32) = .empty,
    open: std.ArrayList(u32) = .empty,

    pub const Block = struct {
        /// Where its first record is, and the number of the first value that it makes.
        at: usize = 0,
        next: u32 = 0,
        /// Where it goes to, as places in `edges`.
        from: u32 = 0,
        to: u32 = 0,
        /// How many jumps go to it, and from where the last one does.
        times: u32 = 0,
        by: u32 = 0,
        met: bool = false,
        /// Its number among those that are no piece of another one.
        number: u32 = 0,
    };

    /// Reads the body of function `function`.
    pub fn learn(self: *Body, s: *Splitter, function: usize) Error!void {
        const body = s.bodies.items[@intCast(s.named.items[function].of)];
        self.first = s.firstOfBody();
        self.blocks.clearRetainingCapacity();
        self.order.clearRetainingCapacity();
        self.values.clearRetainingCapacity();
        self.edges.clearRetainingCapacity();
        // What the value is itself, or which other one, as numbers of the file.
        for (0..(try s.typeOfFunction(function)).arguments) |i| try self.values.append(self.memory, self.first + @as(u32, @intCast(i)));
        var here: u32 = 0;
        var begins = true;
        s.reader.at = body.in.at;
        while (true) {
            if (s.reader.at >= body.in.end) return error.Malformed;
            const at = s.reader.at;
            const id = s.reader.bits(body.in.width);
            if (id == 0) break;
            if (id == 1) {
                s.reader.at = (try split.enter(&s.reader)).end;
                continue;
            }
            try s.of_bodies.read(&s.reader, id, s.arena, &s.fields);
            const fields = s.fields.items;
            if (records.isLocation(fields[0])) continue;
            if (fields[0] == code.blocks) {
                if (fields.len != 2 or self.blocks.items.len > 0 or fields[1] > body.in.end - body.in.at) return error.Malformed;
                try self.blocks.appendNTimes(self.memory, .{}, @intCast(fields[1]));
                continue;
            }
            if (here >= self.blocks.items.len) return error.Malformed;
            const next = self.first + @as(u32, @intCast(self.values.items.len));
            if (begins) {
                self.blocks.items[here].at = at;
                self.blocks.items[here].next = next;
                self.blocks.items[here].from = @intCast(self.edges.items.len);
            }
            begins = false;
            if (records.isEnd(fields[0])) {
                try records.goesTo(fields, self.memory, &self.edges);
                const block = &self.blocks.items[here];
                block.to = @intCast(self.edges.items.len);
                for (self.edges.items[block.from..block.to]) |to| {
                    if (to >= self.blocks.items.len) return error.Malformed;
                    self.blocks.items[to].times += 1;
                    self.blocks.items[to].by = here;
                }
                here += 1;
                begins = true;
            }
            if ((try s.madeBy(fields)).a_value) try self.values.append(self.memory, if (records.isAnother(fields)) try records.whichOther(fields, next) else next);
        }
        if (here != self.blocks.items.len) return error.Malformed;
        try self.arrange();
    }

    fn arrange(self: *Body) Error!void {
        const blocks = self.blocks.items;
        for (0..blocks.len) |begin| {
            // The first is where the function begins; what nothing goes to comes at the end.
            if (begin > 0 and self.order.items.len == blocks.len) break;
            try self.open.append(self.memory, @intCast(begin));
            while (self.open.pop()) |here| {
                if (blocks[here].met) continue;
                blocks[here].met = true;
                try self.order.append(self.memory, here);
                var i = blocks[here].to;
                while (i > blocks[here].from) {
                    i -= 1;
                    try self.open.append(self.memory, self.edges.items[i]);
                }
            }
        }
        var number: u32 = 0;
        for (self.order.items) |here| if (self.isPiece(here)) {
            // The one before it was reached before.
            blocks[here].number = blocks[blocks[here].by].number;
        } else {
            blocks[here].number = number;
            number += 1;
        };
        // The numbers of the values, in the same order.
        const values = self.values.items;
        const last = self.first + @as(u32, @intCast(values.len));
        const numbers = try self.memory.alloc(u32, values.len);
        defer self.memory.free(numbers);
        const arguments: u32 = if (blocks.len > 0) blocks[0].next - self.first else 0;
        for (numbers[0..arguments], 0..) |*n, i| n.* = self.first + @as(u32, @intCast(i));
        var count = arguments;
        for (self.order.items) |here| {
            const end = if (here + 1 < blocks.len) blocks[here + 1].next else last;
            for (blocks[here].next..end) |value| if (values[value - self.first] == value) {
                numbers[value - self.first] = self.first + count;
                count += 1;
            };
        }
        for (values, numbers, 0..) |value, *is, i| {
            var other = value;
            if (other == self.first + i) continue;
            // One may be one that is another one itself.
            for (values) |_| {
                if (other < self.first) break;
                if (other >= last) return error.Malformed;
                const more = values[other - self.first];
                if (more == other) {
                    other = numbers[other - self.first];
                    break;
                }
                other = more;
            }
            is.* = other;
        }
        @memcpy(values, numbers);
    }

    /// Whether a block is a piece of the one that goes to it: where the function begins is none.
    pub fn isPiece(self: *const Body, block: usize) bool {
        const b = self.blocks.items[block];
        if (block == 0 or b.times != 1) return false;
        const by = self.blocks.items[b.by];
        return by.to - by.from == 1 and b.by != block;
    }

    /// What a value of the body is, by its number in the file.
    pub fn valueOf(self: *const Body, id: u32) Error!u32 {
        return if (id - self.first < self.values.items.len) self.values.items[id - self.first] else error.Malformed;
    }

    pub fn numberOfBlock(self: *const Body, block: u64) Error!u64 {
        return if (block < self.blocks.items.len) self.blocks.items[@intCast(block)].number else error.Malformed;
    }
};
