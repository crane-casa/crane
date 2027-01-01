//! The file itself (ISO 32000-2, 7): numbered objects one after the other, streams packed with deflate, and at the end a table that says where each object begins. It is written from its
//! first byte to its last: an object gets its number when somebody first names it (`reserve`) and is written once, whenever it is whole.

const std = @import("std");
const dropping = @import("dropping");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;
const flate = std.compress.flate;

/// error.TooLarge: the file would be larger than `File.most`. error.GivenUp: nobody waits for it any more (`File.given_up`).
pub const Error = Allocator.Error || std.Io.Writer.Error || error{ TooLarge, GivenUp };

/// The number of an object.
pub const Ref = u32;

pub const File = struct {
    allocator: Allocator,
    out: *std.Io.Writer,
    /// How much is written, and how much may be.
    at: u64 = 0,
    most: u64,
    given_up: ?*const std.atomic.Value(bool) = null,
    /// Where each object begins, that of object 1 first. 0: not written yet.
    places: std.ArrayList(u64) = .empty,
    /// What `ID` is made of: the bytes that are written.
    sum: [2]std.hash.Wyhash = .{ .init(0), .init(1) },
    packer: ?*Packer = null,

    const Packer = struct {
        window: [flate.max_window_len]u8,
        compress: flate.Compress,
        done: std.Io.Writer.Allocating,
    };

    /// `out` is the caller's, who flushes it.
    pub fn init(allocator: Allocator, out: *std.Io.Writer, most: u64) Error!File {
        var self: File = .{ .allocator = allocator, .out = out, .most = most };
        // (Four bytes over 127 say to who carries the file that it is no text: 7.5.2.)
        try self.raw("%PDF-1.7\n%\xE2\xE3\xCF\xD3\n");
        return self;
    }

    pub fn deinit(self: *File) void {
        self.places.deinit(self.allocator);
        if (self.packer) |packer| {
            packer.done.deinit();
            self.allocator.destroy(packer);
        }
        self.* = undefined;
    }

    fn raw(self: *File, bytes: []const u8) Error!void {
        if (bytes.len > self.most - self.at) return error.TooLarge;
        try self.out.writeAll(bytes);
        self.at += bytes.len;
        for (&self.sum) |*sum| sum.update(bytes);
    }

    pub fn reserve(self: *File) Allocator.Error!Ref {
        try self.places.append(self.allocator, 0);
        return @intCast(self.places.items.len);
    }

    fn begin(self: *File, ref: Ref) Error!void {
        invariant.assert(self.places.items[ref - 1] == 0, @src());
        if (self.given_up) |given_up| if (given_up.load(.monotonic)) return error.GivenUp;
        self.places.items[ref - 1] = self.at;
        var buffer: [24]u8 = undefined;
        try self.raw(std.fmt.bufPrint(&buffer, "{d} 0 obj\n", .{ref}) catch |err| invariant.unexpected(err, @src()));
    }

    pub fn object(self: *File, ref: Ref, body: []const u8) Error!void {
        try self.begin(ref);
        try self.raw(body);
        try self.raw("\nendobj\n");
    }

    /// The same for one that nobody has named yet.
    pub fn add(self: *File, body: []const u8) Error!Ref {
        const ref = try self.reserve();
        try self.object(ref, body);
        return ref;
    }

    pub const Packing = enum {
        /// Deflate, thoroughly: drawing and fonts.
        text,
        /// Deflate, quickly: pictures.
        pixels,
        /// As it is; the entries say how it is packed already, if it is.
        none,
    };

    /// A stream with `data`, and with `entries` in its dictionary besides those that every stream has.
    pub fn stream(self: *File, ref: Ref, entries: []const u8, data: []const u8, how: Packing) Error!void {
        var bytes = data;
        var is_packed = false;
        if (how != .none) {
            const small = try self.pack(data, how);
            // (What rows of pixels are written as says that they are packed.)
            if (small.len < data.len or how == .pixels) {
                bytes = small;
                is_packed = true;
            }
        }
        try self.begin(ref);
        var buffer: [80]u8 = undefined;
        try self.raw("<<");
        try self.raw(entries);
        try self.raw(std.fmt.bufPrint(&buffer, "{s}/Length {d}>>\nstream\n", .{ if (is_packed) "/Filter/FlateDecode" else "", bytes.len }) catch |err| invariant.unexpected(err, @src()));
        try self.raw(bytes);
        try self.raw("\nendstream\nendobj\n");
    }

    /// `data` as a zlib stream, which is there until the next one.
    fn pack(self: *File, data: []const u8, how: Packing) Error![]const u8 {
        const packer = self.packer orelse made: {
            const packer = try self.allocator.create(Packer);
            packer.done = .init(self.allocator);
            self.packer = packer;
            break :made packer;
        };
        dropping.all(&packer.done);
        // (It wants room for its first bytes.)
        packer.done.ensureUnusedCapacity(64 + data.len / 4) catch return error.OutOfMemory;
        packed_: {
            packer.compress = flate.Compress.init(&packer.done.writer, &packer.window, .zlib, if (how == .text) .level_6 else .level_4) catch break :packed_;
            packer.compress.writer.writeAll(data) catch break :packed_;
            packer.compress.finish() catch break :packed_;
            return packer.done.written();
        }
        // What it writes to is memory alone.
        return error.OutOfMemory;
    }

    /// The table, and what a reader begins with. Every object that was named has been written.
    pub fn finish(self: *File, root: Ref, info: ?Ref) Error!void {
        const table = self.at;
        const id = [2]u64{ self.sum[0].final(), self.sum[1].final() };
        var buffer: [160]u8 = undefined;
        try self.raw(std.fmt.bufPrint(&buffer, "xref\n0 {d}\n0000000000 65535 f \n", .{self.places.items.len + 1}) catch |err| invariant.unexpected(err, @src()));
        for (self.places.items) |place| {
            invariant.assert(place != 0, @src());
            // (Twenty bytes each, the end of the line with them: 7.5.4. A file of more than ten digits has no such table; nobody has one.)
            try self.raw(std.fmt.bufPrint(&buffer, "{d:0>10} 00000 n \n", .{place}) catch |err| invariant.unexpected(err, @src()));
        }
        try self.raw(std.fmt.bufPrint(&buffer, "trailer\n<</Size {d}/Root {d} 0 R", .{ self.places.items.len + 1, root }) catch |err| invariant.unexpected(err, @src()));
        if (info) |its| try self.raw(std.fmt.bufPrint(&buffer, "/Info {d} 0 R", .{its}) catch |err| invariant.unexpected(err, @src()));
        try self.raw(std.fmt.bufPrint(&buffer, "/ID[<{x:0>16}{x:0>16}><{x:0>16}{x:0>16}>]>>\nstartxref\n{d}\n%%EOF\n", .{ id[0], id[1], id[0], id[1], table }) catch |err| invariant.unexpected(err, @src()));
    }
};

/// What an object or a stream says, as it is written: numbers, names, texts.
pub const Text = struct {
    allocator: Allocator,
    bytes: std.ArrayList(u8) = .empty,

    pub fn init(allocator: Allocator) Text {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Text) void {
        self.bytes.deinit(self.allocator);
        self.* = undefined;
    }

    pub fn clear(self: *Text) void {
        dropping.all(&self.bytes);
    }

    pub fn add(self: *Text, bytes: []const u8) Allocator.Error!void {
        try self.bytes.appendSlice(self.allocator, bytes);
    }

    pub fn print(self: *Text, comptime format: []const u8, values: anytype) Allocator.Error!void {
        try self.bytes.print(self.allocator, format, values);
    }

    /// `value` and a space, to a thousandth: a place on the paper, in CSS pixels.
    pub fn place(self: *Text, value: f64) Allocator.Error!void {
        return self.decimal(value, 3);
    }

    pub fn point(self: *Text, x: f64, y: f64) Allocator.Error!void {
        try self.place(x);
        try self.place(y);
    }

    /// `value` and a space, to a millionth: what others are multiplied with.
    pub fn factor(self: *Text, value: f64) Allocator.Error!void {
        return self.decimal(value, 6);
    }

    /// (7.3.3: no exponent. What is past a billion is as good as a billion, and what is none is 0.)
    fn decimal(self: *Text, value: f64, comptime digits: comptime_int) Allocator.Error!void {
        const one: f64 = comptime made: {
            var by: comptime_int = 1;
            for (0..digits) |_| by *= 10;
            break :made by;
        };
        const known = if (std.math.isNan(value)) 0 else std.math.clamp(value, -1e9, 1e9);
        const all: i64 = @intFromFloat(@round(known * one));
        var buffer: [32]u8 = undefined;
        var end: usize = buffer.len;
        var rest = @abs(all);
        end -= 1;
        buffer[end] = ' ';
        var is_seen = false;
        for (0..digits) |_| {
            const digit: u8 = @intCast(rest % 10);
            rest /= 10;
            if (digit == 0 and !is_seen) continue;
            is_seen = true;
            end -= 1;
            buffer[end] = '0' + digit;
        }
        if (is_seen) {
            end -= 1;
            buffer[end] = '.';
        }
        while (true) {
            end -= 1;
            buffer[end] = '0' + @as(u8, @intCast(rest % 10));
            rest /= 10;
            if (rest == 0) break;
        }
        if (all < 0) {
            end -= 1;
            buffer[end] = '-';
        }
        try self.add(buffer[end..]);
    }

    pub fn ref(self: *Text, of: Ref) Allocator.Error!void {
        try self.print("{d} 0 R", .{of});
    }

    /// Some bytes as a string (7.3.4.2).
    pub fn string(self: *Text, bytes: []const u8) Allocator.Error!void {
        try self.add("(");
        for (bytes) |byte| switch (byte) {
            '(', ')', '\\' => try self.add(&.{ '\\', byte }),
            // (An end of a line in a string is read as a newline, whichever it was.)
            '\r' => try self.add("\\r"),
            else => try self.add(&.{byte}),
        };
        try self.add(")");
    }

    /// UTF-8 as a text string (7.9.2.2): as it is where every reader's own table has it so, else UTF-16.
    pub fn textString(self: *Text, utf8: []const u8) Allocator.Error!void {
        for (utf8) |byte| {
            if (byte < 0x20 or byte > 0x7E) break;
        } else return self.string(utf8);
        try self.add("<FEFF");
        try self.utf16(utf8);
        try self.add(">");
    }

    /// UTF-8 as the digits of UTF-16, the higher byte first. A string of script's may hold half of a surrogate pair, which is no character: U+FFFD stands for that.
    pub fn utf16(self: *Text, utf8: []const u8) Allocator.Error!void {
        var at: usize = 0;
        while (at < utf8.len) {
            const len: usize = std.unicode.utf8ByteSequenceLength(utf8[at]) catch 0;
            const own = utf8[at..][0..@min(@max(1, len), utf8.len - at)];
            at += own.len;
            // utf-8: what is none is exactly what is asked.
            const character = if (own.len == len) std.unicode.utf8Decode(own) catch std.unicode.replacement_character else std.unicode.replacement_character;
            if (character < 0x10000) try self.print("{X:0>4}", .{character}) else {
                const rest = character - 0x10000;
                try self.print("{X:0>4}{X:0>4}", .{ 0xD800 + (rest >> 10), 0xDC00 + (rest & 0x3FF) });
            }
        }
    }
};

const testing = std.testing;

test "numbers are as short as they may be, and never have an exponent" {
    var text: Text = .init(testing.allocator);
    defer text.deinit();
    for ([_]f64{ 0, 1, -1, 0.5, 12.25, -0.0004, 0.0005, 1e30, -7.1239, 100, std.math.nan(f64) }) |value| try text.place(value);
    try testing.expectEqualStrings("0 1 -1 0.5 12.25 0 0.001 1000000000 -7.124 100 0 ", text.bytes.items);
    text.clear();
    try text.factor(0.70710678);
    try text.factor(-0.000001);
    try testing.expectEqualStrings("0.707107 -0.000001 ", text.bytes.items);
}

test "texts" {
    var text: Text = .init(testing.allocator);
    defer text.deinit();
    try text.textString("a (b) \\");
    try text.textString("Sh\u{E4}\u{1F600}");
    try testing.expectEqualStrings("(a \\(b\\) \\\\)<FEFF0053006800E4D83DDE00>", text.bytes.items);
    // Half of a pair, as a script may put it into a title, and what is no text at all.
    text.clear();
    try text.textString("a\xED\xA0\x80b\xFF\xE2\x82");
    try testing.expectEqualStrings("<FEFF0061FFFD0062FFFDFFFD>", text.bytes.items);
}

test "a file says where each of its objects is" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var file: File = try .init(testing.allocator, &out.writer, std.math.maxInt(u64));
    defer file.deinit();
    const root = try file.reserve();
    const line_ = "0 0 10 10 re f\n";
    var data: [20 * line_.len]u8 = undefined;
    for (0..20) |i| @memcpy(data[i * line_.len ..][0..line_.len], line_);
    const stream = try file.reserve();
    try file.stream(stream, "/Kind/Of", &data, .text);
    try file.object(root, "<</Type/Catalog>>");
    try file.finish(root, null);
    const bytes = out.written();
    const table = std.mem.indexOf(u8, bytes, "xref\n0 3\n").?;
    for ([_][]const u8{ "1 0 obj", "2 0 obj" }, 0..) |head, i| {
        const line = bytes[table + "xref\n0 3\n".len + 20 * (i + 1) ..][0..20];
        const place = try std.fmt.parseInt(usize, line[0..10], 10);
        try testing.expect(std.mem.startsWith(u8, bytes[place..], head));
    }
    const tail = try std.fmt.allocPrint(testing.allocator, "startxref\n{d}\n%%EOF\n", .{table});
    defer testing.allocator.free(tail);
    try testing.expect(std.mem.endsWith(u8, bytes, tail));
    const from = std.mem.indexOf(u8, bytes, "stream\n").? + 7;
    var in: std.Io.Reader = .fixed(bytes[from..]);
    var window: [flate.max_window_len]u8 = undefined;
    var inflate: flate.Decompress = .init(&in, .zlib, &window);
    const back = try inflate.reader.allocRemaining(testing.allocator, .unlimited);
    defer testing.allocator.free(back);
    try testing.expectEqualStrings(&data, back);
}
