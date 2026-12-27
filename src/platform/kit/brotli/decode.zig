//! A Brotli decoder (RFC 7932): the "br" content coding, Compression Streams' "brotli", and the tables of a WOFF2 font.
//!
//! Its input comes in pieces of any size and its output goes into rooms of any size, as Google's decoder has it (`BrotliDecoderDecompressStream`), and it
//! says the same of every input: what comes out, where the stream ends, that more is needed, and that it is no Brotli (compare_test.zig
//! holds the two together, on streams that Google's encoder made and on damaged ones). None of Google's code is here; the words of the dictionary, which the RFC
//! has too, are the library's.
//!
//! Two ways through a meta-block give the same bytes. `Decoder.step` goes a symbol at a time, and stops anywhere: where the input ends inside a symbol, what is
//! there of it waits in `bits`, and the symbol is read again from its beginning. `Decoder.quickly` reads whole commands where neither the input nor the room for what they
//! give ends soon, which is nearly always. Whatever it does not see through - a new block of literals, the end of the room, a word that is not there - it leaves
//! to the other.
//!
//! What comes out stays in `window` for as long as a later command may copy it, and is copied from there into the caller's room: a window is one piece of
//! memory, no ring, and what it holds is moved to its front when it is full.

const std = @import("std");
const invariant = @import("invariant");
const hot = invariant.hot;
const tables = @import("tables.zig");
const Allocator = std.mem.Allocator;

pub const Status = enum { finished, need_input, need_output };
pub const Progress = struct { consumed: usize, produced: usize, status: Status };
pub const Error = error{ OutOfMemory, InvalidData };

/// Beyond the last place of a window that a command may begin to write at: the longest word of the dictionary with its transform (24 bytes, a prefix of 5 and a
/// suffix of 8), and what a copy writes beyond its end.
const slack = 64;

const longest_code = 15;
const root_bits = 8;
const root_mask = (1 << root_bits) - 1;

/// The most entries that the two levels of a table take, for the alphabets of literals (256), commands (704) and distances (at most 520), and for the codes of
/// block types and context maps (at most 272): zlib's examples/enough.c counts them, 632, 1,080, 896 and 646.
const literal_room = 640;
const command_room = 1088;
const distance_room = 896;
const small_room = 648;

/// The tables of a prefix code. Each has 256 places, for the next eight bits, and after those what longer codes need: a place of the first 256 says where, and
/// how many bits after the eight are the index there. A place says how many bits its symbol takes, all of them.
///
/// The symbols of literals, block types and the like, by themselves: the symbol above the lowest four bits, which are its length.
const Plain = struct {
    const Place = u16;
    const is_second = 0x8000;

    fn of(_: void, symbol: u16, length: u32) Place {
        return symbol << 4 | @as(u16, @intCast(length));
    }

    fn second(at: usize, bits: u32) Place {
        return @intCast(is_second | at << 4 | bits);
    }

    /// The symbol whose code the lowest of `bits` are.
    fn look(table: []const Place, bits: u64) callconv(hot) Found {
        var place: u32 = table[@as(u8, @truncate(bits))];
        if (place & is_second != 0) place = table[(place >> 4 & 0x3ff) + @as(usize, @truncate(bits >> root_bits & mask(place & 15)))];
        return .{ .symbol = place >> 4, .taken = place & 15 };
    }
};

const Found = struct { symbol: u32, taken: u32 };

/// The symbols of commands (5), with all that they say.
const Whole = packed struct(u64) {
    /// The bits of its code with what is added to both lengths, 63 at most; those of its code; and those that are added to the literals' number.
    all: u6,
    _0: u2 = 0,
    code: u6,
    _1: u2 = 0,
    insert_extra: u6,
    _2: u2 = 0,
    /// 7.2: which of the four contexts its distance has.
    context: u2 = 0,
    /// Its distance is the last one, and no symbol for it follows.
    same_distance: bool = false,
    /// It has no literals.
    is_copy: bool = false,
    /// It is none that `quickly` reads: a place of the second level is elsewhere, or it has more bits than `In.bits`.
    is_other: bool = false,
    is_second: bool = false,
    _3: u2 = 0,
    insert_base: u16,
    copy_base: u16 = 0,

    const Place = Whole;

    fn of(_: void, symbol: u16, length: u32) Whole {
        const command = &tables.commands[symbol];
        const all = length + command.insert_extra + command.copy_extra;
        return .{
            .all = @intCast(all),
            .code = @intCast(length),
            .insert_extra = command.insert_extra,
            .insert_base = command.insert_base,
            .copy_base = command.copy_base,
            .context = command.context,
            .same_distance = command.same_distance,
            .is_copy = command.insert_base == 0,
            .is_other = all > In.least,
        };
    }

    fn second(at: usize, bits: u32) Whole {
        return .{ .code = @intCast(bits), .insert_extra = 0, .all = 0, .insert_base = @intCast(at), .is_other = true, .is_second = true };
    }

    fn look(table: *align(4) const [command_room]Whole, bits: u64) callconv(hot) Whole {
        const place = table[@as(u8, @truncate(bits))];
        if (!place.is_second) return place;
        return place.follow(table, bits);
    }

    fn follow(place: Whole, table: *align(4) const [command_room]Whole, bits: u64) callconv(hot) Whole {
        return table[place.insert_base + @as(usize, @truncate(bits >> root_bits & mask(place.code)))];
    }
};

/// The symbols of distances (4), with what they say in this meta-block.
const Reach = packed struct(u64) {
    /// The bits of its code and of what is added; those of its code.
    all: u6,
    _0: u2 = 0,
    code: u6,
    _1: u2 = 0,
    /// One of the first 16, or a place of the second level is elsewhere.
    is_other: bool,
    is_second: bool = false,
    _2: u14 = 0,
    /// The least distance; of one of the first 16, which it is.
    base: u32,

    const Place = Reach;

    fn of(distance: *align(4) const [1024]u64, symbol: u16, length: u32) Reach {
        if (symbol < 16) return .{ .code = @intCast(length), .all = @intCast(length), .base = symbol, .is_other = true };
        const what = distance[symbol];
        return .{ .code = @intCast(length), .all = @intCast(length + (what & 31)), .base = @intCast(what >> 5), .is_other = false };
    }

    fn second(at: usize, bits: u32) Reach {
        return .{ .code = @intCast(bits), .all = 0, .base = @intCast(at), .is_other = true, .is_second = true };
    }

    fn look(table: *align(4) const [distance_room]Reach, bits: u64) callconv(hot) Reach {
        const place = table[@as(u8, @truncate(bits))];
        if (!place.is_second) return place;
        return place.follow(table, bits);
    }

    fn follow(place: Reach, table: *align(4) const [distance_room]Reach, bits: u64) callconv(hot) Reach {
        return table[place.base + @as(usize, @truncate(bits >> root_bits & mask(place.code)))];
    }
};

/// The codes of a prefix code's symbols, those of each length in their order (3.2). `sorted` has the symbols by length, then by themselves; `many` how many there
/// are of each. The code is complete: who calls has seen to it. The table's room is that of its alphabet.
fn build(comptime Kind: type, what: anytype, table: []align(@min(4, @alignOf(Kind.Place))) Kind.Place, sorted: []const u16, many: *const [longest_code + 1]u16) void {
    // One symbol takes no bits.
    if (sorted.len == 1) return @memset(table[0 .. 1 << root_bits], Kind.of(what, sorted[0], 0));
    var at: usize = 0;
    var code: u16 = 0;
    // A table of codes of up to n bits is two of n - 1, and the codes of n.
    for (1..root_bits + 1) |length_| {
        const length: u4 = @intCast(length_);
        const half = @as(usize, 1) << (length - 1);
        @memcpy(table[half..][0..half], table[0..half]);
        code <<= 1;
        for (sorted[at..][0..many[length]]) |symbol| {
            table[reversed(code, length)] = Kind.of(what, symbol, length);
            code += 1;
        }
        at += many[length];
    }
    // The longer ones: those that begin alike have a table of their own, one after the other.
    var next: usize = 1 << root_bits;
    var first: usize = 1 << root_bits;
    var bits: u4 = 0;
    for (root_bits + 1..longest_code + 1) |length_| {
        const length: u4 = @intCast(length_);
        const below = length - root_bits;
        code <<= 1;
        for (sorted[at..][0..many[length]], 0..) |symbol, i| {
            const place = reversed(code, length);
            code += 1;
            if (place & root_mask != first) {
                first = place & root_mask;
                // As large as the codes that begin so need: until those of a length fill it.
                bits = below;
                var left = (@as(i32, 1) << bits) - @as(i32, @intCast(many[length] - i));
                while (left > 0 and root_bits + @as(u32, bits) < longest_code) {
                    bits += 1;
                    left = (left << 1) - many[root_bits + @as(usize, bits)];
                }
                table[first] = Kind.second(next, bits);
                next += @as(usize, 1) << bits;
            }
            const second = table[next - (@as(usize, 1) << bits) ..][0 .. @as(usize, 1) << bits];
            var index = place >> root_bits;
            while (index < second.len) : (index += @as(usize, 1) << below) second[index] = Kind.of(what, symbol, length);
        }
        at += many[length];
    }
}

/// `code`, of `length` bits, as the input has it: its first bit lowest.
fn reversed(code: u16, length: u4) usize {
    return @bitReverse(code) >> @intCast(@as(u5, 16) - length);
}

/// A prefix code as the stream describes it (3.4, 3.5), a piece at a time.
const Codes = struct {
    step: enum { kind, order, lengths } = .kind,
    /// `order`: which of the lengths' own codes comes next; `lengths`: which symbol.
    next: u32 = 0,
    /// What is left of the code space, in 32nds and then in 32768ths.
    space: i32 = 0,
    /// The last length that was not 0; the length that was repeated last, and how often. (`order`: how many lengths are not 0.)
    before: u8 = 0,
    repeated: u8 = 0,
    times: u32 = 0,
    /// By the next five bits: a length, or what repeats one, and in the lowest three bits how many of the five it takes.
    order: [32]u8 = undefined,
    order_lengths: [18]u8 = undefined,
    many: [longest_code + 1]u16 = undefined,
    lengths: [tables.command_symbols]u8 = undefined,
};

const Step = enum {
    window_size,
    meta_block,
    skipped,
    uncompressed,
    block_types,
    block_type_code,
    block_length_code,
    first_block_length,
    distance_parameters,
    context_modes,
    map_trees,
    map_runs,
    map_code,
    map,
    map_order,
    trees,
    command,
    copy_length,
    literals_begin,
    literals,
    distance,
    copy,
    meta_block_end,
    ended,
};

/// The three kinds of symbols that a meta-block's data has; each has blocks and trees of its own.
const literals = 0;
const commands = 1;
const distances = 2;

const Blocks = struct {
    /// How many types there are; that of this block, and of the one before (6).
    types: u32 = 1,
    type: u32 = 0,
    before: u32 = 1,
    /// How many symbols are left of the block.
    left: u32 = 1 << 24,
};

/// What a stream says of itself, but for its trees. (Aligned to 4, as the trees are: the Browser's heap keeps bytes that a page decides about apart from
/// objects, which have pointers, by the alignment that is asked for.)
const Tables = struct {
    codes: Codes,
    /// By kind: the codes of its blocks' types and lengths (6).
    type_codes: [3][small_room]Plain.Place,
    length_codes: [3][small_room]Plain.Place,
    /// By distance symbol: the least distance, and in the lowest five bits how many bits are read for more.
    distances: [1024]u64 align(4),
    /// By literals' block type.
    modes: [256]u2,
    map_code: [small_room]Plain.Place,
    /// By the byte before a literal, with the class of the one before that above it: where the literal's tree begins, above the lowest eleven bits, and in bits
    /// 8 to 10 the class of the byte before, for the literal after.
    contexts: [8 * 256]u32,
};

pub const Decoder = struct {
    allocator: Allocator,
    tables: *align(4) Tables,
    step: Step = .window_size,

    /// The input of this call, and how much of it is in `bits` or used.
    input: []const u8 = &.{},
    at: usize = 0,
    /// The next `count` bits of the stream, the lowest first; above them it is all 0.
    bits: u64 = 0,
    count: u32 = 0,

    /// The output, with `slack` beyond `end`.
    window: []u8 = &.{},
    /// Where the next byte goes: up to `end`, or further by one word.
    pos: usize = 0,
    end: usize = 0,
    /// What the caller has had of it.
    handed: usize = 0,
    /// How far back a command can copy from (9.1), and whether as much has come out.
    reach: u32 = 0,
    is_full: bool = false,

    /// How many bytes come out of the meta-block still, and whether it is the last one.
    left: u32 = 0,
    is_last: bool = false,

    /// Which kind's description comes next in the header, which of its trees, and the code that is being read.
    kind: u32 = 0,
    tree: u32 = 0,

    blocks: [3]Blocks = .{ .{}, .{}, .{} },
    postfix_bits: u5 = 0,
    distance_symbols: u32 = 0,
    /// 7.3: which tree, by block type and context: 64 of literals, 4 of distances (`map` 0 and 1).
    maps: [2]std.ArrayList(u8) = .{ .empty, .empty },
    map: u32 = 0,
    map_at: usize = 0,
    /// What repeats the tree 0 for a while: this many symbols of the map's code.
    runs: u32 = 0,
    /// How many trees each kind has, and all of them, each with its kind's room.
    many_trees: [3]u32 = .{ 1, 1, 1 },
    literal_trees: std.ArrayList(Plain.Place) = .empty,
    command_trees: std.array_list.Aligned(Whole, .@"4") = .empty,
    distance_trees: std.array_list.Aligned(Reach, .@"4") = .empty,

    /// Of the literals' block: whether all have one tree, and that tree (else `Tables.contexts`).
    is_plain: bool = true,
    plain_tree: u32 = 0,

    /// The command under way: its literals, and what it copies.
    inserted: u32 = 0,
    copied: u32 = 0,
    copied_extra: u5 = 0,
    context: u2 = 0,
    same_distance: bool = false,
    distance: u32 = 0,
    /// 4: the last four distances, the last one at `last_at`.
    last: [4]u32 = .{ 16, 15, 11, 4 },
    last_at: u32 = 3,

    pub fn init(allocator: Allocator) error{OutOfMemory}!Decoder {
        // (`create` fills what it gives, in a release with safety too: each of the tables is written before it is read.)
        const room = allocator.rawAlloc(@sizeOf(Tables), .@"4", @returnAddress()) orelse return error.OutOfMemory;
        const self: Decoder = .{ .allocator = allocator, .tables = @ptrCast(@alignCast(room)) };
        self.tables.codes = .{};
        return self;
    }

    pub fn deinit(self: *Decoder) void {
        self.allocator.rawFree(std.mem.asBytes(self.tables), .@"4", @returnAddress());
        self.freeWindow();
        for (&self.maps) |*map| map.deinit(self.allocator);
        self.literal_trees.deinit(self.allocator);
        self.command_trees.deinit(self.allocator);
        self.distance_trees.deinit(self.allocator);
    }

    /// Reads from `input` and writes into `output` as far as both go. What of `input` it has not consumed belongs to whoever comes after the stream, or is given
    /// again. With `need_input` all of it is consumed.
    pub fn decompress(self: *Decoder, input: []const u8, output: []u8) Error!Progress {
        self.input = input;
        self.at = 0;
        var produced: usize = 0;
        var needs_input = false;
        const status: Status = while (true) {
            const ready = @min(self.pos - self.handed, output.len - produced);
            @memcpy(output[produced..][0..ready], self.window[self.handed..][0..ready]);
            self.handed += ready;
            produced += ready;
            if (self.handed != self.pos) break .need_output;
            if (self.step == .ended) break .finished;
            if (needs_input) break .need_input;
            if (self.pos >= self.end) self.makeRoom();
            self.run() catch |err| switch (err) {
                error.NeedInput => needs_input = true,
                error.Full => {},
                error.InvalidData => return error.InvalidData,
                error.OutOfMemory => return error.OutOfMemory,
            };
        };
        if (!needs_input) {
            // Whole bytes that nobody has looked at are given back.
            const unused = @min(self.count / 8, self.at);
            self.at -= unused;
            self.count -= @intCast(unused * 8);
            self.bits &= mask(self.count);
        }
        const consumed = self.at;
        self.input = &.{};
        self.at = 0;
        return .{ .consumed = consumed, .produced = produced, .status = status };
    }

    /// Why `run` ends: `Full` where the window has no room until what it holds is handed on.
    const Stop = error{ NeedInput, Full } || Error;

    // The input.

    /// As many bits as there are, and as `bits` can have: 56 at least where the input has them.
    fn fill(self: *Decoder) void {
        while (self.count < 56 and self.at < self.input.len) {
            self.bits |= @as(u64, self.input[self.at]) << @intCast(self.count);
            self.at += 1;
            self.count += 8;
        }
    }

    /// `many` bits are there, 56 at most; else nothing has been taken.
    fn need(self: *Decoder, many: u32) error{NeedInput}!void {
        if (self.count >= many) return;
        self.fill();
        if (self.count < many) return error.NeedInput;
    }

    fn drop(self: *Decoder, many: u32) void {
        self.bits >>= @intCast(many);
        self.count -= many;
    }

    /// The bits from the `from`th on, which are there.
    fn peek(self: *const Decoder, from: u32, many: u32) u32 {
        return @intCast(self.bits >> @intCast(from) & mask(many));
    }

    fn take(self: *Decoder, many: u32) u32 {
        const value = self.peek(0, many);
        self.drop(many);
        return value;
    }

    /// 9.2: what stands to the end of a byte is 0.
    fn alignToByte(self: *Decoder) error{InvalidData}!void {
        if (self.take(self.count % 8) != 0) return error.InvalidData;
    }

    // The window.

    fn freeWindow(self: *Decoder) void {
        if (self.window.len != 0) self.allocator.rawFree(self.window, .@"1", @returnAddress());
    }

    /// Room for `more` bytes, or as much as a window ever has: what commands reach, and a quarter of that before it is moved.
    fn reserve(self: *Decoder, more: u32) error{OutOfMemory}!void {
        const most = self.reach + @max(self.reach / 4, 1 << 14);
        const wanted = @min(self.pos + more, most);
        if (wanted <= self.end) return;
        // Half as much again at least: a stream may be of many small meta-blocks.
        const end = @min(@max(wanted, self.end + self.end / 2), most);
        // (`alloc` fills what it gives, in a release with safety too.)
        const window = (self.allocator.rawAlloc(end + slack, .@"1", @returnAddress()) orelse return error.OutOfMemory)[0 .. end + slack];
        @memcpy(window[0..self.pos], self.window[0..self.pos]);
        self.freeWindow();
        self.window = window;
        self.end = end;
    }

    /// All that the window holds is handed on: what a command can still reach goes to its front.
    fn makeRoom(self: *Decoder) void {
        if (self.pos <= self.reach) return;
        std.mem.copyForwards(u8, self.window[0..self.reach], self.window[self.pos - self.reach ..][0..self.reach]);
        self.pos = self.reach;
        self.handed = self.reach;
        self.is_full = true;
    }

    // The stream, by its steps.

    fn run(self: *Decoder) Stop!void {
        while (true) switch (self.step) {
            .window_size => try self.windowSize(),
            .meta_block => try self.metaBlock(),
            .skipped => {
                while (self.left != 0) {
                    if (self.count >= 8) {
                        self.drop(8);
                        self.left -= 1;
                    } else if (self.at < self.input.len) {
                        const many: u32 = @intCast(@min(self.left, self.input.len - self.at));
                        self.at += many;
                        self.left -= many;
                    } else return error.NeedInput;
                }
                self.step = .meta_block_end;
            },
            .uncompressed => {
                while (self.left != 0) {
                    if (self.pos >= self.end) return error.Full;
                    if (self.count >= 8) {
                        self.window[self.pos] = @intCast(self.take(8));
                        self.pos += 1;
                        self.left -= 1;
                    } else if (self.at < self.input.len) {
                        const many = @min(self.left, self.input.len - self.at, self.end - self.pos);
                        @memcpy(self.window[self.pos..][0..many], self.input[self.at..][0..many]);
                        self.at += many;
                        self.pos += many;
                        self.left -= @intCast(many);
                    } else return error.NeedInput;
                }
                self.step = .meta_block_end;
            },
            .block_types => {
                const blocks = &self.blocks[self.kind];
                blocks.types = try self.upTo256();
                blocks.type = 0;
                blocks.before = 1;
                blocks.left = 1 << 24;
                if (blocks.types > 1) self.step = .block_type_code else self.nextKind();
            },
            .block_type_code => {
                const blocks = &self.blocks[self.kind];
                try self.prefixCode(Plain, {}, blocks.types + 2, &self.tables.type_codes[self.kind]);
                self.step = .block_length_code;
            },
            .block_length_code => {
                try self.prefixCode(Plain, {}, tables.block_lengths.len, &self.tables.length_codes[self.kind]);
                self.step = .first_block_length;
            },
            .first_block_length => {
                const blocks = &self.blocks[self.kind];
                self.fill();
                const length = Plain.look(&self.tables.length_codes[self.kind], self.bits);
                blocks.left = try self.blockLength(length.symbol, length.taken);
                self.nextKind();
            },
            .distance_parameters => {
                try self.need(6);
                self.setDistances(@intCast(self.take(2)), self.take(4));
                self.tree = 0;
                self.step = .context_modes;
            },
            .context_modes => {
                while (self.tree < self.blocks[literals].types) : (self.tree += 1) {
                    try self.need(2);
                    self.tables.modes[self.tree] = @intCast(self.take(2));
                }
                self.map = 0;
                self.step = .map_trees;
            },
            .map_trees => {
                const many = try self.upTo256();
                const kind: u32 = if (self.map == 0) literals else distances;
                self.many_trees[kind] = many;
                const map = &self.maps[self.map];
                try map.resize(self.allocator, self.blocks[kind].types * @as(u32, if (self.map == 0) 64 else 4));
                self.map_at = 0;
                if (many == 1) {
                    @memset(map.items, 0);
                    try self.nextMap();
                } else self.step = .map_runs;
            },
            .map_runs => {
                try self.need(1);
                if (self.peek(0, 1) == 0) {
                    self.drop(1);
                    self.runs = 0;
                } else {
                    try self.need(5);
                    self.runs = (self.take(5) >> 1) + 1;
                }
                self.step = .map_code;
            },
            .map_code => {
                try self.prefixCode(Plain, {}, self.many_trees[if (self.map == 0) literals else distances] + self.runs, &self.tables.map_code);
                self.step = .map;
            },
            .map => {
                const map = self.maps[self.map].items;
                while (self.map_at < map.len) {
                    self.fill();
                    const found = Plain.look(&self.tables.map_code, self.bits);
                    if (found.symbol == 0 or found.symbol > self.runs) {
                        if (found.taken > self.count) return error.NeedInput;
                        self.drop(found.taken);
                        map[self.map_at] = @intCast(if (found.symbol == 0) 0 else found.symbol - self.runs);
                        self.map_at += 1;
                    } else {
                        // 15 + 16 bits.
                        if (found.taken + found.symbol > self.count) return error.NeedInput;
                        self.drop(found.taken);
                        const many = (@as(u32, 1) << @intCast(found.symbol)) + self.take(found.symbol);
                        if (many > map.len - self.map_at) return error.InvalidData;
                        @memset(map[self.map_at..][0..many], 0);
                        self.map_at += many;
                    }
                }
                self.step = .map_order;
            },
            .map_order => {
                try self.need(1);
                if (self.take(1) != 0) fromFront(self.maps[self.map].items);
                try self.nextMap();
            },
            .trees => {
                while (self.kind < 3) : (self.kind += 1) {
                    while (self.tree < self.many_trees[self.kind]) : (self.tree += 1) {
                        const tree: usize = self.tree;
                        switch (self.kind) {
                            literals => try self.prefixCode(Plain, {}, 256, self.literal_trees.items[tree * literal_room ..][0..literal_room]),
                            commands => try self.prefixCode(Whole, {}, tables.command_symbols, self.command_trees.items[tree * command_room ..][0..command_room]),
                            else => try self.prefixCode(Reach, &self.tables.distances, self.distance_symbols, self.distance_trees.items[tree * distance_room ..][0..distance_room]),
                        }
                    }
                    self.tree = 0;
                }
                self.beginLiterals();
                self.step = .command;
            },
            .command => {
                if (self.input.len -| self.at >= 64) try (if (self.is_plain) self.quickly(true) else self.quickly(false));
                if (self.step == .command) try self.command();
            },
            .copy_length => {
                try self.need(self.copied_extra);
                self.copied += self.take(self.copied_extra);
                self.step = .literals_begin;
            },
            .literals_begin => {
                if (self.inserted > self.left) return error.InvalidData;
                self.left -= self.inserted;
                self.step = .literals;
            },
            .literals => {
                try self.insert();
                self.step = if (self.left == 0) .meta_block_end else .distance;
            },
            .distance => try self.refer(),
            .copy => {
                while (self.copied != 0) {
                    if (self.pos >= self.end) return error.Full;
                    const many: u32 = @intCast(@min(self.copied, self.end - self.pos));
                    for (self.window[self.pos..][0..many], self.window[self.pos - self.distance ..][0..many]) |*to, from| to.* = from;
                    self.pos += many;
                    self.copied -= many;
                }
                self.step = if (self.left == 0) .meta_block_end else .command;
            },
            .meta_block_end => {
                self.step = .meta_block;
                if (self.is_last) {
                    try self.alignToByte();
                    self.step = .ended;
                }
            },
            .ended => return,
        };
    }

    /// 9.1, WBITS.
    fn windowSize(self: *Decoder) Stop!void {
        try self.need(1);
        var bits: u5 = 16;
        if (self.peek(0, 1) == 0) self.drop(1) else {
            try self.need(4);
            const first = self.peek(1, 3);
            if (first != 0) {
                self.drop(4);
                bits = @intCast(17 + first);
            } else {
                try self.need(7);
                const second = self.peek(4, 3);
                self.drop(7);
                // (1: windows beyond this RFC.)
                if (second == 1) return error.InvalidData;
                bits = @intCast(if (second == 0) 17 else 8 + second);
            }
        }
        self.reach = (@as(u32, 1) << bits) - 16;
        self.step = .meta_block;
    }

    /// 9.2, as far as what kind of a meta-block it is: 31 bits at most.
    fn metaBlock(self: *Decoder) Stop!void {
        try self.need(1);
        const is_last = self.peek(0, 1) == 1;
        self.is_last = is_last;
        var at: u32 = 1;
        if (is_last) {
            try self.need(2);
            if (self.peek(1, 1) == 1) {
                self.drop(2);
                self.step = .meta_block_end;
                return;
            }
            at = 2;
        }
        try self.need(at + 2);
        const nibbles = self.peek(at, 2) + 4;
        at += 2;
        if (nibbles == 7) {
            try self.need(at + 1);
            if (self.peek(at, 1) != 0) return error.InvalidData;
            try self.need(at + 3);
            const bytes = self.peek(at + 1, 2);
            at += 3;
            try self.need(at + 8 * bytes);
            const length = self.peek(at, 8 * bytes);
            // It is written with no more bytes than it needs.
            if (bytes > 1 and length >> @intCast(8 * (bytes - 1)) == 0) return error.InvalidData;
            self.drop(at + 8 * bytes);
            self.left = if (bytes == 0) 0 else length + 1;
            try self.alignToByte();
            self.step = .skipped;
            return;
        }
        try self.need(at + 4 * nibbles + @intFromBool(!is_last));
        const length = self.peek(at, 4 * nibbles);
        if (nibbles > 4 and length >> @intCast(4 * (nibbles - 1)) == 0) return error.InvalidData;
        self.drop(at + 4 * nibbles);
        const is_uncompressed = !is_last and self.take(1) == 1;
        self.left = length + 1;
        if (is_uncompressed) {
            try self.alignToByte();
            self.step = .uncompressed;
        } else {
            self.kind = 0;
            self.step = .block_types;
        }
        try self.reserve(self.left);
    }

    /// 9.2's code for a number of 1 to 256.
    fn upTo256(self: *Decoder) error{NeedInput}!u32 {
        try self.need(1);
        if (self.peek(0, 1) == 0) {
            self.drop(1);
            return 1;
        }
        try self.need(4);
        const bits = self.peek(1, 3);
        try self.need(4 + bits);
        self.drop(4);
        return (@as(u32, 1) << @intCast(bits)) + self.take(bits) + 1;
    }

    fn nextKind(self: *Decoder) void {
        self.kind += 1;
        self.step = if (self.kind < 3) .block_types else .distance_parameters;
    }

    fn nextMap(self: *Decoder) error{OutOfMemory}!void {
        self.map += 1;
        self.step = .map_trees;
        if (self.map < 2) return;
        self.many_trees[commands] = self.blocks[commands].types;
        try self.literal_trees.resize(self.allocator, self.many_trees[literals] * literal_room);
        try self.command_trees.resize(self.allocator, self.many_trees[commands] * command_room);
        try self.distance_trees.resize(self.allocator, self.many_trees[distances] * distance_room);
        self.kind = 0;
        self.tree = 0;
        self.step = .trees;
    }

    /// 4: what each distance symbol of the meta-block says.
    fn setDistances(self: *Decoder, postfix_bits: u5, direct_: u32) void {
        const direct = direct_ << postfix_bits;
        self.postfix_bits = postfix_bits;
        self.distance_symbols = 16 + direct + (@as(u32, 48) << postfix_bits);
        for (self.tables.distances[16..][0..direct], 1..) |*symbol, distance| symbol.* = distance << 5;
        for (self.tables.distances[16 + direct .. self.distance_symbols], 0..) |*symbol, code| {
            const half = code >> postfix_bits;
            const extra: u5 = @intCast(1 + (half >> 1));
            const base = (((2 + (half & 1)) << extra) - 4 << postfix_bits) + (code & mask(postfix_bits)) + direct + 1;
            symbol.* = @as(u64, base) << 5 | extra;
        }
    }

    /// 7.3: each number is the place of its tree in a list, which then comes to the list's front.
    fn fromFront(map: []u8) void {
        var list: [256]u8 = undefined;
        for (&list, 0..) |*tree, i| tree.* = @intCast(i);
        for (map) |*number| {
            const place = number.*;
            const tree = list[place];
            number.* = tree;
            std.mem.copyBackwards(u8, list[1..][0..place], list[0..place]);
            list[0] = tree;
        }
    }

    // Prefix codes.

    /// 3.4 and 3.5: the next prefix code, of an alphabet of `symbols`, into `table`. Where the input ends in it, it goes on there the next time.
    fn prefixCode(self: *Decoder, comptime Kind: type, what: anytype, symbols: u32, table: []align(@min(4, @alignOf(Kind.Place))) Kind.Place) Stop!void {
        const codes = &self.tables.codes;
        if (codes.step == .kind) {
            try self.need(2);
            const kind = self.peek(0, 2);
            if (kind == 1) return self.simpleCode(Kind, what, symbols, table);
            self.drop(2);
            codes.step = .order;
            codes.next = kind;
            codes.space = 32;
            codes.times = 0;
            codes.order_lengths = @splat(0);
        }
        if (codes.step == .order) {
            while (codes.next < 18 and codes.space > 0) : (codes.next += 1) {
                self.fill();
                const four = self.peek(0, 4);
                const taken = tables.code_length_bits[four];
                if (taken > self.count) return error.NeedInput;
                self.drop(taken);
                const length = tables.code_length_value[four];
                codes.order_lengths[tables.code_length_order[codes.next]] = length;
                if (length == 0) continue;
                codes.space -= @as(i32, 32) >> @intCast(length);
                codes.times += 1;
            }
            // One length for all symbols takes no bits.
            if (codes.times != 1 and codes.space != 0) return error.InvalidData;
            buildOrder(&codes.order, &codes.order_lengths, codes.times == 1);
            codes.step = .lengths;
            codes.next = 0;
            codes.space = 1 << longest_code;
            codes.before = 8;
            codes.repeated = 0;
            codes.times = 0;
            codes.many = @splat(0);
        }
        while (codes.next < symbols and codes.space != 0) {
            self.fill();
            const found = codes.order[self.peek(0, 5)];
            const taken = found & 7;
            const length = found >> 3;
            if (length < 16) {
                if (taken > self.count) return error.NeedInput;
                self.drop(taken);
                codes.lengths[codes.next] = length;
                codes.next += 1;
                codes.times = 0;
                if (length == 0) continue;
                codes.before = length;
                codes.many[length] += 1;
                codes.space -= @as(i32, 1 << longest_code) >> @intCast(length);
                continue;
            }
            // 16: the last length that was not 0 again, 3 to 6 times; 17: 0, 3 to 10 times. One after another of the same kind multiply.
            const extra: u5 = @intCast(length - 14);
            if (taken + extra > self.count) return error.NeedInput;
            self.drop(taken);
            const repeated = if (length == 16) codes.before else 0;
            if (codes.repeated != repeated) codes.times = 0;
            codes.repeated = repeated;
            const before = codes.times;
            if (before != 0) codes.times = (before - 2) << extra;
            codes.times += self.take(extra) + 3;
            const many = codes.times - before;
            if (many > symbols - codes.next) return error.InvalidData;
            @memset(codes.lengths[codes.next..][0..many], repeated);
            codes.next += many;
            if (repeated == 0) continue;
            codes.many[repeated] += @intCast(many);
            codes.space -= @intCast(many << @intCast(longest_code - repeated));
        }
        if (codes.space != 0) return error.InvalidData;
        codes.step = .kind;
        var places: [longest_code + 2]u16 = undefined;
        places[1] = 0;
        for (codes.many[1..], places[1..][0..longest_code], places[2..]) |many, place, *next| next.* = place + many;
        const used = places[longest_code + 1];
        var sorted: [tables.command_symbols]u16 = undefined;
        for (codes.lengths[0..codes.next], 0..) |length, symbol| {
            if (length == 0) continue;
            sorted[places[length]] = @intCast(symbol);
            places[length] += 1;
        }
        build(Kind, what, table, sorted[0..used], &codes.many);
    }

    /// 3.4: up to four symbols, by themselves: 45 bits at most.
    fn simpleCode(self: *Decoder, comptime Kind: type, what: anytype, symbols: u32, table: []align(@min(4, @alignOf(Kind.Place))) Kind.Place) Stop!void {
        try self.need(4);
        const many = self.peek(2, 2) + 1;
        const width = 32 - @clz(symbols - 1);
        try self.need(4 + many * width + @intFromBool(many == 4));
        self.drop(4);
        var used: [4]u16 = undefined;
        for (used[0..many], 0..) |*symbol, i| {
            symbol.* = @intCast(self.take(width));
            if (symbol.* >= symbols) return error.InvalidData;
            for (used[0..i]) |other| if (other == symbol.*) return error.InvalidData;
        }
        // The lengths: none; 1 and 1; 1, 2 and 2; 2 four times or 1, 2, 3 and 3. Those of one length are in the alphabet's order.
        var lengths: [longest_code + 1]u16 = @splat(0);
        switch (many) {
            1 => {},
            2 => {
                lengths[1] = 2;
                inOrder(used[0..2]);
            },
            3 => {
                lengths[1] = 1;
                lengths[2] = 2;
                inOrder(used[1..3]);
            },
            else => if (self.take(1) == 0) {
                lengths[2] = 4;
                inOrder(used[0..4]);
            } else {
                lengths[1] = 1;
                lengths[2] = 1;
                lengths[3] = 2;
                inOrder(used[2..4]);
            },
        }
        build(Kind, what, table, used[0..many], &lengths);
    }

    fn inOrder(symbols: []u16) void {
        for (1..symbols.len) |end| {
            var at = end;
            while (at > 0 and symbols[at] < symbols[at - 1]) : (at -= 1) std.mem.swap(u16, &symbols[at], &symbols[at - 1]);
        }
    }

    fn buildOrder(order: *[32]u8, lengths: *const [18]u8, is_one: bool) void {
        var code: u16 = 0;
        for (1..6) |length_| {
            const length: u4 = @intCast(length_);
            code <<= 1;
            for (lengths, 0..) |of, symbol| {
                if (of != length) continue;
                if (is_one) return @memset(order, @as(u8, @intCast(symbol)) << 3);
                var place = reversed(code, length);
                while (place < 32) : (place += @as(usize, 1) << length) order[place] = @as(u8, @intCast(symbol)) << 3 | length;
                code += 1;
            }
        }
    }

    // Blocks.

    /// The length of a block whose symbol has been found, and takes `taken` bits with what comes before it: those are taken with it.
    fn blockLength(self: *Decoder, symbol: u32, taken: u32) error{NeedInput}!u32 {
        const range = tables.block_lengths[symbol];
        if (taken + range.extra > self.count) return error.NeedInput;
        self.drop(taken);
        return range.base + self.take(range.extra);
    }

    /// 6: another block of `kind` begins: 15 + 15 + 24 bits at most.
    fn nextBlock(self: *Decoder, kind: u32) Stop!void {
        const blocks = &self.blocks[kind];
        // (One type has 2^24 symbols, which no meta-block has more of.)
        if (blocks.types == 1) return error.InvalidData;
        self.fill();
        const type_ = Plain.look(&self.tables.type_codes[kind], self.bits);
        const length = Plain.look(&self.tables.length_codes[kind], self.bits >> @intCast(type_.taken));
        blocks.left = try self.blockLength(length.symbol, type_.taken + length.taken);
        var next = switch (type_.symbol) {
            0 => blocks.before,
            1 => blocks.type + 1,
            else => type_.symbol - 2,
        };
        if (next >= blocks.types) next -= blocks.types;
        blocks.before = blocks.type;
        blocks.type = next;
        if (kind == literals) self.beginLiterals();
    }

    /// 7.1 and 7.3, for the literals' block that begins.
    fn beginLiterals(self: *Decoder) void {
        const block = self.blocks[literals].type;
        const map = self.maps[0].items[block * 64 ..][0..64];
        self.plain_tree = map[0];
        self.is_plain = std.mem.allEqual(u8, map, map[0]);
        if (self.is_plain) return;
        const Way = struct { first: *const [256]u8, second: ?*const [256]u8, shift: u3 };
        const way: Way = switch (self.tables.modes[block]) {
            0 => .{ .first = &low_six, .second = null, .shift = 0 },
            1 => .{ .first = &high_six, .second = null, .shift = 0 },
            2 => .{ .first = &tables.lut0, .second = &tables.lut1, .shift = 0 },
            3 => .{ .first = &tables.lut2, .second = &tables.lut2, .shift = 3 },
        };
        const classes: usize = if (way.second == null) 1 else if (way.shift == 0) 4 else 8;
        for (0..classes) |class| {
            for (self.tables.contexts[class * 256 ..][0..256], way.first, 0..) |*entry, first, byte| {
                const next: u32 = if (way.second) |second| second[byte] else 0;
                entry.* = @as(u32, map[(first << way.shift | class) & 63]) * literal_room << 11 | next << 8;
            }
        }
    }

    const low_six: [256]u8 = made: {
        var all: [256]u8 = undefined;
        for (&all, 0..) |*context, byte| context.* = byte & 63;
        break :made all;
    };
    const high_six: [256]u8 = made: {
        var all: [256]u8 = undefined;
        for (&all, 0..) |*context, byte| context.* = byte >> 2;
        break :made all;
    };

    /// The place in `contexts` of a literal at `pos`.
    fn contextAt(self: *const Decoder, pos: usize) usize {
        // (At the stream's start both bytes are 0. Moving the window leaves more than two.)
        const first: usize = if (pos > 0) self.window[pos - 1] else 0;
        const second: usize = if (pos > 1) self.window[pos - 2] else 0;
        return self.tables.contexts[second] & 0x700 | first;
    }

    // Commands, a symbol at a time.

    /// 5: 15 + 24 bits, and what the copy's length has.
    fn command(self: *Decoder) Stop!void {
        const blocks = &self.blocks[commands];
        if (blocks.left == 0) try self.nextBlock(commands);
        self.fill();
        const what = Whole.look(self.command_trees.items[@as(usize, blocks.type) * command_room ..][0..command_room], self.bits);
        if (@as(u32, what.code) + what.insert_extra > self.count) return error.NeedInput;
        self.drop(what.code);
        blocks.left -= 1;
        self.inserted = what.insert_base + self.take(what.insert_extra);
        self.copied = what.copy_base;
        self.copied_extra = @intCast(what.all - what.code - what.insert_extra);
        self.context = what.context;
        self.same_distance = what.same_distance;
        self.step = .copy_length;
    }

    fn insert(self: *Decoder) Stop!void {
        const blocks = &self.blocks[literals];
        while (self.inserted != 0) {
            if (self.pos >= self.end) return error.Full;
            if (blocks.left == 0) try self.nextBlock(literals);
            const tree = if (self.is_plain) self.plain_tree * literal_room else self.tables.contexts[self.contextAt(self.pos)] >> 11;
            if (self.count < longest_code) self.fill();
            const found = Plain.look(self.literal_trees.items[tree..][0..literal_room], self.bits);
            if (found.taken > self.count) return error.NeedInput;
            self.drop(found.taken);
            self.window[self.pos] = @intCast(found.symbol);
            self.pos += 1;
            blocks.left -= 1;
            self.inserted -= 1;
        }
    }

    /// 4 and 8: where the command copies from: 15 + 24 bits at most.
    fn refer(self: *Decoder) Stop!void {
        // (A word may have gone beyond the room's end, and `slack` is for one.)
        if (self.pos >= self.end) return error.Full;
        var is_last_one = self.same_distance;
        if (self.same_distance) self.distance = self.last[self.last_at] else {
            const blocks = &self.blocks[distances];
            if (blocks.left == 0) try self.nextBlock(distances);
            self.fill();
            const tree = self.maps[1].items[blocks.type * 4 + self.context];
            const what = Reach.look(self.distance_trees.items[@as(usize, tree) * distance_room ..][0..distance_room], self.bits);
            if (what.all > self.count) return error.NeedInput;
            self.drop(what.code);
            if (what.is_other) {
                self.distance = shortDistance(&self.last, self.last_at, what.base) orelse return error.InvalidData;
                is_last_one = what.base == 0;
            } else self.distance = what.base + (self.take(what.all - what.code) << self.postfix_bits);
            blocks.left -= 1;
        }
        const furthest: u32 = if (self.is_full) self.reach else @intCast(@min(self.pos, self.reach));
        if (self.distance > furthest) {
            const length = word(self.window, self.pos, self.distance, self.distance - furthest - 1, self.copied) orelse return error.InvalidData;
            if (length > self.left) return error.InvalidData;
            self.pos += length;
            self.left -= length;
            self.step = if (self.left == 0) .meta_block_end else .command;
            return;
        }
        if (self.copied > self.left) return error.InvalidData;
        self.left -= self.copied;
        if (!is_last_one) {
            self.last_at = (self.last_at + 1) & 3;
            self.last[self.last_at] = self.distance;
        }
        self.step = .copy;
    }

    /// 4: the distance of one of the first 16 symbols; none where there is no such.
    fn shortDistance(last: *const [4]u32, last_at: u32, symbol: u32) callconv(hot) ?u32 {
        const what = tables.short_distances[symbol & 15];
        const distance = @as(i64, last[(last_at -% what.which) & 3]) + what.add;
        return if (distance > 0) @intCast(distance) else null;
    }

    /// 8: a word of the dictionary, `beyond` what a command can reach, is written at `pos`. Its length; none where there is no such word.
    noinline fn word(window: []u8, pos: usize, distance: u32, beyond: u32, length: u32) ?u32 {
        if (length < 4 or length > 24) return null;
        const index_bits = tables.word_index_bits[length];
        const index = beyond & @as(u32, @intCast(mask(index_bits)));
        const which = beyond >> index_bits;
        if (which >= tables.transforms.len) return null;
        const transform = &tables.transforms[which];
        const entry = dictionary()[tables.word_offsets[length] + index * length ..][0..length];
        const first = @min(transform.omit_first, length);
        const middle = entry[first..][0..length -| transform.omit_first -| transform.omit_last];
        const out = window[pos..][0 .. transform.prefix.len + middle.len + transform.suffix.len];
        // (As Google's decoder has it: such words, one after another, would never end.)
        if (out.len == 0 and distance <= 120) return null;
        @memcpy(out[0..transform.prefix.len], transform.prefix);
        const inner = out[transform.prefix.len..][0..middle.len];
        @memcpy(inner, middle);
        @memcpy(out[transform.prefix.len + middle.len ..], transform.suffix);
        if (transform.ferment != .none) {
            var at: usize = 0;
            while (at < inner.len) {
                at += ferment(inner[at..]);
                if (transform.ferment == .first) break;
            }
        }
        return @intCast(out.len);
    }

    /// 8, Ferment: capitals, of a kind, for the character of UTF-8 that `character` begins with. How long it is, though the word may end within it.
    fn ferment(character: []u8) usize {
        const byte = character[0];
        if (byte < 0xc0) {
            if (byte >= 'a' and byte <= 'z') character[0] ^= 32;
            return 1;
        }
        if (byte < 0xe0) {
            if (character.len > 1) character[1] ^= 32;
            return 2;
        }
        if (character.len > 2) character[2] ^= 5;
        return 3;
    }

    // Commands, whole ones.

    /// Commands for as long as neither the input nor the window's room ends within one, nor a block, nor the meta-block. What it leaves half done says `step`.
    noinline fn quickly(self: *Decoder, comptime is_plain: bool) error{InvalidData}!void {
        const input = self.input;
        // A literal's context is of two bytes; and what `bits` has of an earlier call's input is not here.
        if (self.pos < 2 or self.pos >= self.end or self.at * 8 < self.count) return;
        const window = self.window;
        // Which bit of the input is the next.
        var place = self.at * 8 - self.count;
        var pos = self.pos;
        // Where the meta-block ends, or the window's room.
        const stop = self.pos + self.left;
        const limit = @min(self.end, stop);
        const blocks = &self.blocks;
        const command_tree = self.command_trees.items[@as(usize, blocks[commands].type) * command_room ..][0..command_room];
        const literal_trees = self.literal_trees.items;
        const plain = literal_trees[@as(usize, self.plain_tree) * literal_room ..][0..literal_room];
        const contexts = &self.tables.contexts;
        const distance_map = self.maps[1].items[@as(usize, blocks[distances].type) * 4 ..][0..4];
        var distance_trees: [4]*align(4) const [distance_room]Reach = undefined;
        for (&distance_trees, distance_map) |*tree, which| tree.* = self.distance_trees.items[@as(usize, which) * distance_room ..][0..distance_room];
        const postfix_bits = self.postfix_bits;
        const reach: usize = self.reach;
        // How many commands there are at least until a block of them or of distances ends: a command has one distance at most.
        const budget = @min(blocks[commands].left, blocks[distances].left);
        var commands_left = budget;
        var without_symbol: u32 = 0;
        var literals_left = blocks[literals].left;
        // The last one first.
        var last: @Vector(4, u32) = undefined;
        inline for (0..4) |i| last[i] = self.last[(self.last_at -% i) & 3];
        defer {
            self.at = place / 8;
            self.bits = 0;
            self.count = 0;
            self.fill();
            self.drop(@intCast(place % 8));
            self.pos = pos;
            self.left = @intCast(stop - pos);
            blocks[commands].left -= budget - commands_left;
            blocks[distances].left -= budget - commands_left - without_symbol;
            blocks[literals].left = literals_left;
            self.last_at = 3;
            inline for (0..4) |i| self.last[3 - i] = last[i];
        }
        while (commands_left != 0) {
            const at = place >> 3;
            const end = at + In.room;
            if (end > input.len) break;
            // The byte that `in` begins at.
            var from = at;
            var in: In = .{ .here = input[at..end][0..In.room], .bit = place & 7, .bits = 0 };
            in.refill();
            var what = command_tree[@as(u8, @truncate(in.bits))];
            if (what.is_other) {
                if (!what.is_second) break;
                what = what.follow(command_tree, in.bits);
                if (what.is_other) break;
            }
            // What is added to the literals' number, and above it to the copy's length.
            const extra = (in.bits & mask(what.all)) >> what.code;
            var copied: usize = undefined;
            if (what.is_copy) {
                copied = @as(usize, what.copy_base) +% extra;
                // The end of the meta-block is here too, as a copy is of two bytes at least.
                if (copied > limit -% pos) break;
                in.drop(what.all);
                // A distance is of 15 + 24 bits at most.
                if (what.all > In.least - 39) in.refill();
            } else {
                const inserted: usize = @as(usize, what.insert_base) +% (extra & mask(what.insert_extra));
                copied = @as(usize, what.copy_base) +% (extra >> what.insert_extra);
                if (inserted +% copied > limit -% pos or inserted > literals_left) break;
                in.drop(what.all);
                var to = window[pos..][0..inserted];
                const two = window[pos -% 2 ..][0..2];
                var context: u32 = contexts[two[0]] & 0x700 | two[1];
                if (inserted > 16) {
                    // (Each literal is of 15 bits at most.)
                    if (inserted * 2 + 2 * In.room > input.len - at) break;
                    while (to.len > 16) {
                        in.refill();
                        for (to[0..3]) |*byte| byte.* = if (is_plain) in.literal(plain) else in.literalOf(contexts, literal_trees, &context);
                        to = to[3..];
                        from += in.bit >> 3;
                        in = .{ .here = input[from..][0..In.room], .bit = in.bit & 7, .bits = 0 };
                    }
                }
                literals_left = @intCast(literals_left -% inserted);
                // Most commands have one literal, or two.
                in.refill();
                while (to.len > 2) : (to = to[2..]) {
                    for (to[0..2]) |*byte| byte.* = if (is_plain) in.literal(plain) else in.literalOf(contexts, literal_trees, &context);
                    in.refill();
                }
                if (to.len != 0) to[0] = if (is_plain) in.literal(plain) else in.literalOf(contexts, literal_trees, &context);
                if (to.len > 1) to[1] = if (is_plain) in.literal(plain) else in.literalOf(contexts, literal_trees, &context);
                pos +%= inserted;
                in.refill();
            }
            commands_left -%= 1;

            const furthest = @min(pos, reach);
            const distance: usize = near: {
                var distance: usize = undefined;
                if (what.same_distance) {
                    distance = last[0];
                    without_symbol +%= 1;
                    place = from *% 8 +% in.bit;
                    if (distance <= furthest) break :near distance;
                } else {
                    const tree = distance_trees[what.context];
                    var of = tree[@as(u8, @truncate(in.bits))];
                    if (of.is_other) {
                        if (of.is_second) of = of.follow(tree, in.bits);
                        if (of.is_other) {
                            place = from *% 8 +% in.bit +% of.all;
                            const all: [4]u32 = last;
                            const short = tables.short_distances[of.base & 15];
                            const nearby = @as(i64, all[short.which]) + short.add;
                            if (nearby <= 0) return error.InvalidData;
                            distance = @intCast(nearby);
                            if (distance <= furthest) {
                                // The last one again is none to keep.
                                if (of.base != 0) last = withLast(last, distance);
                                break :near distance;
                            }
                        }
                    }
                    if (!of.is_other) {
                        distance = of.base +% (@as(usize, @truncate((in.bits & mask(of.all)) >> of.code)) << postfix_bits);
                        place = from *% 8 +% in.bit +% of.all;
                        if (distance <= furthest) {
                            last = withLast(last, distance);
                            break :near distance;
                        }
                    }
                }
                pos += try self.far(pos, distance, copied, stop -% pos);
                // (A word may go beyond the window's room.)
                if (pos < limit) continue else break;
            };
            copy(window, pos, distance, copied);
            pos +%= copied;
        }
        if (pos == stop) self.step = .meta_block_end;
    }

    fn withLast(last: @Vector(4, u32), distance: usize) callconv(hot) @Vector(4, u32) {
        return @shuffle(u32, last, @as(@Vector(4, u32), @splat(@as(u32, @truncate(distance)))), @Vector(4, i32){ -1, 0, 1, 2 });
    }

    /// A word of the dictionary for a copy from further back than there is anything.
    noinline fn far(self: *const Decoder, pos: usize, distance: usize, copied: usize, left: usize) error{InvalidData}!u32 {
        const furthest = if (self.is_full) self.reach else @min(pos, self.reach);
        const length = word(self.window, pos, @intCast(distance), @intCast(distance - furthest - 1), @intCast(copied)) orelse return error.InvalidData;
        return if (length > left) error.InvalidData else length;
    }

    /// `length` bytes from `distance` before `pos`, and up to 63 more after them.
    fn copy(window: []u8, pos: usize, distance: usize, length: usize) callconv(hot) void {
        if (distance < 32) return closeCopy(window, pos, distance, length);
        const both = window[pos -% distance ..][0 .. distance +% 64];
        both[distance..][0..32].* = both[0..32].*;
        if (length <= 32) return;
        both[distance +% 32 ..][0..32].* = both[32..64].*;
        if (length > 64) restOfCopy(window, pos, distance, length);
    }

    noinline fn restOfCopy(window: []u8, pos: usize, distance: usize, length: usize) void {
        const many = (length - 33) & ~@as(usize, 31);
        const to = window[pos + 64 ..][0..many];
        const from = window[pos + 64 - distance ..][0..many];
        var i: usize = 0;
        while (i < many) : (i += 32) to[i..][0..32].* = from[i..][0..32].*;
    }

    /// The same where what is copied is written meanwhile, or nearly.
    noinline fn closeCopy(window: []u8, pos: usize, distance: usize, length: usize) void {
        if (distance == 1) return @memset(window[pos..][0..length], window[pos - 1]);
        if (distance >= 8) {
            var i: usize = 0;
            while (i < length) : (i += 8) window[pos + i ..][0..8].* = window[pos + i - distance ..][0..8].*;
            return;
        }
        for (window[pos..][0..length], window[pos - distance ..][0..length]) |*to, from| to.* = from;
    }
};

/// The input as `quickly` reads it, a command at a time.
const In = struct {
    /// From the byte on that the command begins in: more than it takes with sixteen literals, 57 + 240 + 39 bits.
    here: *const [room]u8,
    /// Which bit of that is the lowest of `bits`.
    bit: usize,
    /// `least` bits or more after `refill`, for what the lowest of `bits` begin.
    bits: u64,

    const room = 72;
    const least = 57;

    fn refill(self: *In) callconv(hot) void {
        self.bits = std.mem.readInt(u64, self.here[@as(u6, @truncate(self.bit >> 3))..][0..8], .little) >> @as(u3, @truncate(self.bit));
    }

    fn drop(self: *In, many: u8) callconv(hot) void {
        self.bits >>= @truncate(many);
        self.bit +%= many;
    }

    fn literal(self: *In, table: *const [literal_room]Plain.Place) callconv(hot) u8 {
        const found = Plain.look(table, self.bits);
        self.drop(@truncate(found.taken));
        return @truncate(found.symbol);
    }

    fn literalOf(self: *In, contexts: *align(4) const [8 * 256]u32, trees: []const Plain.Place, context: *u32) callconv(hot) u8 {
        const entry = contexts[context.* & 0x7ff];
        const byte = self.literal(trees[entry >> 11 ..][0..literal_room]);
        context.* = entry & 0x700 | byte;
        return byte;
    }
};

/// The lowest `many` bits, 63 at most.
fn mask(many: usize) callconv(hot) u64 {
    return (@as(u64, 1) << @truncate(many)) - 1;
}

/// RFC 7932 Appendix A, as Google's encoder has it too: one copy of its 122,784 bytes in the program.
fn dictionary() *const [122_784]u8 {
    return BrotliGetDictionary().data[0..122_784];
}

/// c/common/dictionary.h.
const BrotliDictionary = extern struct {
    size_bits_by_length: [32]u8,
    offsets_by_length: [32]u32,
    data_size: usize,
    data: [*]const u8,
};
extern fn BrotliGetDictionary() callconv(.c) *const BrotliDictionary;

/// The stream that `input` begins with, into `output`, which it is to fill exactly: whether it does.
pub fn whole(allocator: Allocator, input: []const u8, output: []u8) bool {
    var decoder = Decoder.init(allocator) catch return false;
    defer decoder.deinit();
    const progress = decoder.decompress(input, output) catch return false;
    return progress.status == .finished and progress.produced == output.len;
}

test {
    _ = tables;
}
