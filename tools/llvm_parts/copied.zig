//! The functions of a release that LLVM copies into each of their callers.
//!
//! A function that is inline for its speed alone says `callconv(hot)`
//! (src/base/invariant.zig). When the compiler does the copying it analyses each copy
//! again and writes a record for each that tells a debugger where it stands, and it
//! looks for a new record among all the old ones, from the first on: the 310,000
//! copies of a release were two thirds of the compiler's own work. LLVM is quick at
//! it, and its copies name themselves to a debugger as the compiler's do. So these
//! functions are plain ones to the compiler, and LLVM is told of them.
//!
//! Zig has no word for LLVM's `alwaysinline`. LLVM takes a list of what to add to which
//! function (llvm/lib/Transforms/IPO/ForceFunctionAttrs.cpp). `listOf` makes it: what
//! the sources that the compiler read declare so, and the names that it wrote for that.

const std = @import("std");
const Allocator = std.mem.Allocator;
const BitcodeReader = std.zig.llvm.BitcodeReader;
const testing = std.testing;

/// How a function says it.
const says = "callconv(hot)";

/// A function that a source file declares so.
pub const Declared = struct {
    /// Its file's path without the ending, in its parts.
    file: []const []const u8,
    /// What it stands in below its file, the outermost first: structures and functions,
    /// those of them that have a name.
    inside: []const []const u8,
    name: []const u8,
};

/// Adds the functions that `source`, the file at `path`, declares so.
pub fn declared(arena: Allocator, path: []const u8, source: [:0]const u8, found: *std.ArrayList(Declared)) Allocator.Error!void {
    if (std.mem.indexOf(u8, source, says) == null) return;
    const ending = std.fs.path.extension(path);
    var file: std.ArrayList([]const u8) = .empty;
    var parts = std.mem.tokenizeAny(u8, path[0 .. path.len - ending.len], "/\\");
    while (parts.next()) |part| try file.append(arena, part);

    var tokens: std.zig.Tokenizer = .init(source);
    // The name of what each open brace belongs to; null: it has none of its own.
    var open: std.ArrayList(?[]const u8) = .empty;
    // What the next brace belongs to: the function or the declaration that was named last.
    var named: ?[]const u8 = null;
    var before: std.zig.Token.Tag = .semicolon;
    while (true) {
        const token = tokens.next();
        // A function's head is read to its end, and what comes then begins anew.
        defer before = if (token.tag == .keyword_fn) .semicolon else token.tag;
        switch (token.tag) {
            .eof => return,
            .keyword_fn => {
                const name = tokens.next();
                // `fn (u8) void` is a type.
                if (name.tag != .identifier) continue;
                named = textOf(source, name);
                const head = headOf(source, &tokens);
                if (head.copied) {
                    var inside: std.ArrayList([]const u8) = .empty;
                    for (open.items) |scope| if (scope) |each| try inside.append(arena, each);
                    try found.append(arena, .{ .file = file.items, .inside = inside.items, .name = named.? });
                }
                if (head.has_body) try open.append(arena, named);
                named = null;
            },
            // `*const T` declares nothing.
            .keyword_const, .keyword_var => switch (before) {
                .semicolon, .l_brace, .r_brace, .comma, .doc_comment, .container_doc_comment, .string_literal, .keyword_pub, .keyword_export, .keyword_extern, .keyword_threadlocal, .keyword_comptime => {
                    const name = tokens.next();
                    if (name.tag == .identifier) named = textOf(source, name);
                },
                else => {},
            },
            .l_brace => {
                try open.append(arena, named);
                named = null;
            },
            .r_brace => _ = open.pop(),
            .semicolon => named = null,
            else => {},
        }
    }
}

/// What a function's head says: all of it from its name to its body, or to the end of one without.
const Head = struct { copied: bool = false, has_body: bool = false };

/// Reads it, and the brace of the body.
fn headOf(source: []const u8, tokens: *std.zig.Tokenizer) Head {
    var head: Head = .{};
    // Inside its parameters, and inside the braces of a type: `error{Full}!void {`.
    var brackets: usize = 0;
    var braces: usize = 0;
    var before = [_]std.zig.Token.Tag{ .eof, .eof };
    while (true) {
        const token = tokens.next();
        switch (token.tag) {
            .eof => return head,
            .l_paren => brackets += 1,
            .r_paren => brackets -|= 1,
            .l_brace => if (braces > 0 or brackets > 0) {
                braces += 1;
            } else switch (before[1]) {
                .keyword_error, .keyword_struct, .keyword_enum, .keyword_union, .keyword_opaque => braces += 1,
                else => {
                    head.has_body = true;
                    return head;
                },
            },
            .r_brace => braces -|= 1,
            .semicolon => if (braces == 0 and brackets == 0) return head,
            .identifier => if (before[0] == .keyword_callconv and before[1] == .l_paren and std.mem.eql(u8, textOf(source, token), "hot")) {
                head.copied = true;
            },
            else => {},
        }
        before = .{ before[1], token.tag };
    }
}

fn textOf(source: []const u8, token: std.zig.Token) []const u8 {
    const text = source[token.loc.start..token.loc.end];
    // @"type"
    return if (text.len > 3 and text[0] == '@') text[2 .. text.len - 1] else text;
}

/// Whether `name`, as the compiler wrote it for LLVM, is that of one among `functions`.
///
/// The compiler writes the file's path below its module, then what the function stands in,
/// then its name, with points between: `heap.classes.Table(u32,null).at`. What is made
/// anew for its arguments has them in brackets or a number (`at__anon_281`), and so has a
/// structure without a name (`make__struct_77`). Of two with one name the second ends in a
/// number of its own (`root.lock.3`).
pub fn isOneOf(functions: []const Declared, name: []const u8) bool {
    var buffer: [32][]const u8 = undefined;
    const parts = partsOf(name, &buffer) orelse return false;
    for (functions) |f| {
        if (parts.len < f.inside.len + 2 or !std.mem.eql(u8, parts[parts.len - 1], f.name)) continue;
        const file = parts[0 .. parts.len - 1 - f.inside.len];
        if (same(parts[file.len .. parts.len - 1], f.inside) and file.len <= f.file.len and same(file, f.file[f.file.len - file.len ..])) return true;
    }
    return false;
}

/// The same of a hundred thousand names: by its own name alone most are none of them.
pub const Set = struct {
    functions: []const Declared,
    names: std.StringHashMapUnmanaged(void) = .empty,

    pub fn of(gpa: Allocator, functions: []const Declared) Allocator.Error!Set {
        var self: Set = .{ .functions = functions };
        errdefer self.deinit(gpa);
        for (functions) |f| try self.names.put(gpa, f.name, {});
        return self;
    }

    pub fn deinit(self: *Set, gpa: Allocator) void {
        self.names.deinit(gpa);
    }

    pub fn has(self: *const Set, name: []const u8) bool {
        var buffer: [32][]const u8 = undefined;
        const parts = partsOf(name, &buffer) orelse return false;
        return self.names.contains(parts[parts.len - 1]) and isOneOf(self.functions, name);
    }
};

fn same(a: []const []const u8, b: []const []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!std.mem.eql(u8, x, y)) return false;
    return true;
}

/// What stands between the points of `name`, each without its arguments and its number;
/// null when there is more of it than `buffer` holds, or nothing.
fn partsOf(name: []const u8, buffer: [][]const u8) ?[]const []const u8 {
    var count: usize = 0;
    var i: usize = 0;
    while (i <= name.len) {
        const from = i;
        var end: ?usize = null;
        var depth: usize = 0;
        while (i < name.len and (depth > 0 or name[i] != '.')) : (i += 1) switch (name[i]) {
            '(', '[', '{' => {
                if (depth == 0 and end == null) end = i;
                depth += 1;
            },
            ')', ']', '}' => depth -|= 1,
            else => {},
        };
        if (count == buffer.len) return null;
        buffer[count] = withoutNumber(name[from .. end orelse i]);
        count += 1;
        i += 1;
    }
    // The second of two with one name.
    if (count > 1 and isNumber(buffer[count - 1])) count -= 1;
    return if (count == 0) null else buffer[0..count];
}

/// Every kind of number that the compiler ends a name in.
const numbered = [_][]const u8{ "__anon_", "__struct_", "__func_", "__enum_", "__union_", "__opaque_" };

fn withoutNumber(part: []const u8) []const u8 {
    const at = std.mem.lastIndexOf(u8, part, "__") orelse return part;
    for (numbered) |kind| {
        if (std.mem.startsWith(u8, part[at..], kind) and isNumber(part[at + kind.len ..])) return part[0..at];
    }
    return part;
}

fn isNumber(text: []const u8) bool {
    for (text) |c| if (!std.ascii.isDigit(c)) return false;
    return text.len > 0;
}

/// What LLVM's list says of each function in it.
const attribute = "alwaysinline";

/// The first comma of a line ends the name, so a name has this for each that it has.
pub const in_place_of_comma = ';';

/// Writes the line of a function whose name, `name` and `end`, has no comma.
pub fn writeLine(w: *std.Io.Writer, name: []const u8, end: []const u8) std.Io.Writer.Error!void {
    try w.print("{s}{s},{s}\n", .{ name, end, attribute });
}

/// The same for one that LLVM is to make small.
pub fn writeSmall(w: *std.Io.Writer, name: []const u8, end: []const u8) std.Io.Writer.Error!void {
    try w.print("{s}{s},minsize\n", .{ name, end });
}

/// LLVM's list of the functions of `code`, a file of the compiler's for LLVM, that are among
/// `functions`: a line for each, its name and the attribute with a comma between them.
///
/// The first comma ends the name there, and a function of a generic structure with several
/// arguments has one in its name (`heap.Table(u32,null).at`). It gets a semicolon in its place,
/// in `code` itself. LLVM alone goes by that name: a debugger reads another copy, among the
/// texts of the debug information. (LLVM takes such a name in an argument as well,
/// `-force-attribute=`, and compares each with the name of every function: for a thousand
/// of them that was a fifth of its work.)
pub fn listOf(gpa: Allocator, arena: Allocator, functions: []const Declared, code: []u8) ![]const u8 {
    var file: std.Io.Reader = .fixed(code);
    var reader: BitcodeReader = .init(gpa, .{ .reader = &file });
    defer reader.deinit();
    try reader.checkMagic("BC\xc0\xde");
    // LLVM's numbers (llvm/include/llvm/Bitcode/LLVMBitCodes.h).
    const module_block = 8;
    const module_function = 8;
    const string_table_block = 23;
    const string_table_blob = 1;
    // A module says where in the string table each name stands, and the table comes after it.
    var defined: std.ArrayList([2]usize) = .empty;
    defer defined.deinit(gpa);
    var table: []const u8 = "";
    while (try reader.next()) |item| switch (item) {
        .start_block => |block| if (block.id != module_block and block.id != string_table_block) try reader.skipBlock(block),
        .record => |record| if (record.blob.len > 0 and record.id == string_table_blob) {
            table = try arena.dupe(u8, record.blob);
        } else if (record.id == module_function and record.operands.len > 4 and record.operands[4] == 0) {
            try defined.append(gpa, .{ @intCast(record.operands[0]), @intCast(record.operands[1]) });
        },
        .end_block => {},
    };
    // The table where it stands: near the end of the file, and as it was read.
    const from = std.mem.lastIndexOf(u8, code, table[0..@min(table.len, 256)]) orelse return error.NoStringTable;
    if (table.len > code.len - from or !std.mem.eql(u8, table, code[from..][0..table.len])) return error.NoStringTable;
    const in_code = code[from..][0..table.len];

    var set: Set = try .of(gpa, functions);
    defer set.deinit(gpa);
    var all: std.StringHashMapUnmanaged(void) = .empty;
    defer all.deinit(gpa);
    var changed: std.ArrayList([]const u8) = .empty;
    defer changed.deinit(gpa);
    var list: std.Io.Writer.Allocating = .init(arena);
    for (defined.items) |place| {
        if (place[0] > table.len or place[1] > table.len - place[0]) return error.NameOutsideTheTable;
        const name = table[place[0]..][0..place[1]];
        try all.put(gpa, name, {});
        if (!set.has(name)) continue;
        const written = in_code[place[0]..][0..place[1]];
        if (std.mem.indexOfScalar(u8, written, ',') != null) {
            std.mem.replaceScalar(u8, written, ',', in_place_of_comma);
            try changed.append(gpa, written);
        }
        try writeLine(&list.writer, written, "");
    }
    for (changed.items) |name| if (all.contains(name)) return error.TwoOfOneName;
    return list.written();
}

/// The option of LLVM's that takes the file of the list.
pub const option = "-forceattrs-csv-path=";

const example =
    \\//! A file; fn no() callconv(hot) in its words is none.
    \\const std = @import("std");
    \\const hot = @import("invariant").hot;
    \\pub fn plain(a: u32) u32 {
    \\    return a;
    \\}
    \\/// A copy for each caller.
    \\pub fn first(a: *const Table, of: fn (u32) u32) callconv(hot) u32 {
    \\    return of(a.at(0));
    \\}
    \\pub const Table = struct {
    \\    values: [4]u32 = .{ 0, 1, 2, 3 },
    \\    pub fn at(self: *const Table, i: usize) callconv(hot) u32 {
    \\        return self.values[i];
    \\    }
    \\    pub fn len(_: *const Table) usize {
    \\        return 4;
    \\    }
    \\    pub const Row = struct {
    \\        pub fn len(_: Row) callconv(hot) usize {
    \\            return 1;
    \\        }
    \\    };
    \\};
    \\pub fn full(t: *const Table) error{Full}!*const Table {
    \\    const Kept = struct {
    \\        fn of(x: *const Table) callconv(hot) *const Table {
    \\            return x;
    \\        }
    \\    };
    \\    return Kept.of(t);
    \\}
    \\pub fn List(comptime T: type, comptime end: ?T) type {
    \\    const kept = .{ .end = end };
    \\    return struct {
    \\        pub fn @"type"(_: @This()) callconv(hot) type {
    \\            return @TypeOf(kept);
    \\        }
    \\        pub fn called(_: @This()) callconv(.c) void {}
    \\    };
    \\}
;

test "the functions that a file declares so, with what they stand in" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var found: std.ArrayList(Declared) = .empty;
    try declared(arena, "/tree/src/heap/classes.zig", example, &found);
    try declared(arena, "/tree/src/heap/other.zig", "pub fn at(i: usize) usize { return i; }", &found);
    const want = [_]struct { []const []const u8, []const u8 }{
        .{ &.{}, "first" },
        .{ &.{"Table"}, "at" },
        .{ &.{ "Table", "Row" }, "len" },
        .{ &.{ "full", "Kept" }, "of" },
        .{ &.{"List"}, "type" },
    };
    try testing.expectEqual(want.len, found.items.len);
    for (want, found.items) |one, is| {
        try testing.expectEqualStrings(one[1], is.name);
        try testing.expectEqual(one[0].len, is.inside.len);
        for (one[0], is.inside) |a, b| try testing.expectEqualStrings(a, b);
        try testing.expectEqualStrings("classes", is.file[is.file.len - 1]);
    }
}

test "the names that the compiler writes for them, and not those of others" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var found: std.ArrayList(Declared) = .empty;
    try declared(arena, "/tree/src/heap/classes.zig", example, &found);
    for ([_][]const u8{
        "classes.first",
        "classes.first__anon_281",
        // The module's root is a directory above.
        "heap.classes.first",
        "classes.Table.at",
        "classes.Table.at.3",
        "classes.Table.Row.len",
        "classes.full.Kept.of",
        "classes.List(u32,null).type",
        "classes.List([:0]const u8,\"a.b\").type",
        "classes.List(fn (u8) void,null).type__anon_7",
    }) |name| try testing.expect(isOneOf(found.items, name));
    for ([_][]const u8{
        "classes.plain",
        "classes.Table.len", // that of the row is one
        "classes.at",
        "other.first",
        "dom.classes.first", // another module's file of the same name
        "classes.List(u32,null).called",
        "first",
        "classes",
        "",
    }) |name| try testing.expect(!isOneOf(found.items, name));
}

test "LLVM's list of a file has those with a body, and no name in it ends early" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var found: std.ArrayList(Declared) = .empty;
    try declared(arena, "/tree/src/heap/classes.zig", example, &found);
    var b: std.zig.llvm.Builder = try .init(.{ .allocator = arena, .strip = true });
    defer b.deinit();
    const none = try b.fnType(.void, &.{}, .normal);
    for ([_][]const u8{ "classes.first", "classes.plain", "classes.Table.at__anon_5", "classes.List(u32,null).type", "classes.List(u32,1).called", "classes.Table.Row.len" }, 0..) |name, i| {
        const f = try b.addFunction(none, try b.strtabString(name), .default);
        // The last is only declared.
        if (i == 5) continue;
        var wip: std.zig.llvm.Builder.WipFunction = try .init(&b, .{ .function = f, .strip = true });
        defer wip.deinit();
        wip.cursor = .{ .block = try wip.block(0, "entry") };
        _ = try wip.retVoid();
        try wip.finish();
    }
    const code = std.mem.sliceAsBytes(try arena.dupe(u32, try b.toBitcode(arena, .{ .name = "test", .version = .{ .major = 0, .minor = 17, .patch = 1 } })));
    const before = try arena.dupe(u8, code);
    try testing.expectEqualStrings(
        \\classes.first,alwaysinline
        \\classes.Table.at__anon_5,alwaysinline
        \\classes.List(u32;null).type,alwaysinline
        \\
    , try listOf(testing.allocator, arena, found.items, code));
    // One letter of the file is another.
    var others: usize = 0;
    for (before, code) |a, c| others += @intFromBool(a != c);
    try testing.expectEqual(1, others);
    try testing.expect(std.mem.indexOf(u8, code, "classes.List(u32;null).type") != null);
    try testing.expect(std.mem.indexOf(u8, code, "classes.List(u32,1).called") != null);
}
