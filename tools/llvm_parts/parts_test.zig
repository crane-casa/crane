//! split.zig and check.zig on small files that Zig's own writer of bitcode makes: what
//! the parts have, and that each way in which they could be wrong is found.

const std = @import("std");
const builtin = @import("builtin");
const Builder = std.zig.llvm.Builder;
const bitstream = @import("bitstream.zig");
const split = @import("split.zig");
const check = @import("check.zig");
const testing = std.testing;
const Allocator = std.mem.Allocator;

/// Eight functions of one type, private but for the first, each with a call of another;
/// a variable that they share, a constant without a name, one that names a block of a
/// function, and a second name for one of the functions.
const Sample = struct {
    /// Whom each function calls.
    calls: [8]u3 = .{ 1, 2, 3, 4, 5, 6, 7, 0 },
    state: i32 = 7,
    constant: i32 = 9,
    second_name_of: usize = 2,
    state_linkage: Builder.Linkage = .internal,
    /// The names' ends of two of them, which are one name up to `@@`.
    ends: [2][]const u8 = .{ "with @@iterator", "with @@iterator.check" },
    /// The compiler's numbers in the names of two others.
    numbers: [2]u32 = .{ 21207, 21311 },

    fn text(self: Sample, arena: Allocator) ![]const u8 {
        var b: Builder = try .init(.{ .allocator = arena, .name = "sample", .target = &builtin.target });
        const kind = try b.fnType(.i32, &.{.i32}, .normal);
        var functions: [8]Builder.Function.Index = undefined;
        for (&functions, 0..) |*f, i| {
            f.* = try b.addFunction(kind, switch (i) {
                3, 4 => try b.strtabStringFmt("sample.{s}", .{self.ends[i - 3]}),
                6, 7 => try b.strtabStringFmt("sample__struct_7.f__func_{d}", .{self.numbers[i - 6]}),
                else => try b.strtabStringFmt("sample.f{d}", .{i}),
            }, .default);
            if (i > 0) f.setLinkage(.internal, &b);
        }
        const elsewhere = try b.addFunction(kind, try b.strtabString("elsewhere"), .default);
        const state = try b.addVariable(try b.strtabString("sample.state"), .i32, .default);
        try state.setInitializer(try b.intConst(.i32, self.state), &b);
        state.ptrConst(&b).global.setLinkage(self.state_linkage, &b);
        const constant = try b.addVariable(.empty, .i32, .default);
        try constant.setInitializer(try b.intConst(.i32, self.constant), &b);
        constant.ptrConst(&b).global.setLinkage(.private, &b);
        constant.setMutability(.constant, &b);
        constant.ptrConst(&b).global.setUnnamedAddr(.unnamed_addr, &b);
        for (functions, 0..) |f, i| {
            var wip: Builder.WipFunction = try .init(&b, .{ .function = f, .strip = true });
            defer wip.deinit();
            wip.cursor = .{ .block = try wip.block(0, "") };
            var value = wip.arg(0);
            const callee = if (i == 5) elsewhere else functions[self.calls[i]];
            value = try wip.call(.normal, .default, .none, kind, callee.toValue(&b), &.{value}, "");
            // A body of its own size for each.
            for (0..1 + i * 3) |_| value = try wip.bin(.add, value, try wip.load(.normal, .i32, (if (i % 2 == 0) state else constant).toValue(&b), .default, ""), "");
            const other = try wip.block(1, "");
            _ = try wip.br(other);
            wip.cursor = .{ .block = other };
            _ = try wip.ret(value);
            try wip.finish();
        }
        const jump = try b.addVariable(try b.strtabString("sample.jump"), .ptr, .default);
        try jump.setInitializer(try b.blockAddrConst(functions[6], @fromBackingInt(1)), &b);
        jump.ptrConst(&b).global.setLinkage(.internal, &b);
        _ = try b.addAlias(try b.strtabString("second@name"), kind, .default, functions[self.second_name_of].toConst(&b));
        return std.mem.sliceAsBytes(try b.toBitcode(arena, .{ .name = "test", .version = .{ .major = 0, .minor = 17, .patch = 1 } }));
    }
};

test "each part has every table and its share of the bodies, and the parts together are the file" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try (Sample{}).text(arena);
    for ([_]u32{ 1, 2, 3, 8, 20 }) |count| {
        const made = try split.split(arena, text, count);
        try testing.expectEqual(@as(?check.Fault, null), try check.check(testing.allocator, text, made.texts));
        try testing.expectEqual(@as(usize, 8), made.counts.functions);
        try testing.expectEqual(@as(usize, 2), made.counts.variables);
        try testing.expectEqual(@as(usize, 1), made.counts.copied);
        try testing.expectEqual(@as(usize, 1), made.counts.aliases);
        // Seven functions and two variables were private.
        try testing.expectEqual(@as(usize, 9), made.counts.made_visible);
        try testing.expectEqual(@as(usize, 4), made.counts.renamed);
        for (made.texts) |part| {
            try testing.expectEqual(@as(usize, 0), part.len % 4);
            // To a linker of ELF files a name ends at `@@`: these two would be one.
            try testing.expect(std.mem.indexOf(u8, part, "sample.with ##iterator") != null and std.mem.indexOf(u8, part, "with @@") == null);
            // The compiler's own numbers go: the two functions are the first and the second.
            try testing.expect(std.mem.indexOf(u8, part, "sample__struct_0.f__func_0") != null and std.mem.indexOf(u8, part, "sample__struct_1.f__func_1") != null);
            // The name of what others know stays.
            try testing.expect(std.mem.indexOf(u8, part, "second@name") != null);
        }
    }
    // The file's own bytes come out of one part again but for what was private.
    const one = try split.split(arena, text, 1);
    const again = try split.split(arena, one.texts[0], 1);
    try testing.expectEqualSlices(u8, one.texts[0], again.texts[0]);
    try testing.expectEqual(@as(usize, 0), again.counts.made_visible);
}

test "the parts one after the other in the same memory are the same parts" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try (Sample{}).text(arena);
    const all = try split.split(arena, text, 3);
    var splitter: split.Splitter = try .init(arena, try bitstream.padded(arena, text), 3);
    splitter.out.gpa = testing.allocator;
    defer splitter.out.bytes.deinit(testing.allocator);
    var checker: check.Checker = .init(testing.allocator, text);
    defer checker.deinit();
    for (all.texts, 0..) |part, number| {
        const again = try splitter.part(@intCast(number));
        try testing.expectEqualSlices(u8, part, again);
        try testing.expectEqual(@as(?check.Fault, null), try checker.next(again));
    }
    try testing.expectEqual(@as(?check.Fault, null), checker.end());
    try testing.expectEqual(all.counts, splitter.counts);
}

test "a program whose private names have other numbers of the compiler's has the same parts" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try (Sample{}).text(arena);
    const later = try (Sample{ .numbers = .{ 21208, 1073741828 } }).text(arena);
    try testing.expect(!std.mem.eql(u8, text, later));
    const made = try split.split(arena, text, 3);
    const again = try split.split(arena, later, 3);
    for (made.texts, again.texts) |part, same| try testing.expectEqualSlices(u8, part, same);
    try testing.expectEqual(@as(?check.Fault, null), try check.check(testing.allocator, later, made.texts));
}

test "a file with nothing in it is for the same machine" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try (Sample{}).text(arena);
    const nothing = try split.nothing(arena, text);
    try testing.expect(nothing.len < text.len / 2);
    const made = try split.split(arena, nothing, 2);
    try testing.expectEqual(split.Counts{}, made.counts);
    // LLVM's machine and its data layout, a character in each number.
    var stream: std.Io.Reader = .fixed(nothing);
    var reader: std.zig.llvm.BitcodeReader = .init(testing.allocator, .{ .reader = &stream });
    defer reader.deinit();
    try reader.checkMagic(split.magic);
    var found: usize = 0;
    while (try reader.next()) |item| if (item == .record and (item.record.id == split.module_code.triple or item.record.id == split.module_code.data_layout)) {
        found += 1;
    };
    try testing.expect(found >= 2);
}

test "a body that is lost, or there twice, or another function's, or that calls another function is found" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try (Sample{}).text(arena);
    const made = try split.split(arena, text, 3);
    const parts = made.texts;
    try expectFault("a body is in no part", text, &.{ parts[0], parts[1] });
    try expectFault("a body is in two parts", text, &.{ parts[0], parts[1], parts[2], parts[1] });
    try expectFault("it ends before the file", text, &.{ parts[0], parts[1], parts[2][0..4] });
    try expectFault("it is no bitcode", text, &.{ parts[0], parts[1], "nothing" });
    // The parts of a file in which one function calls another of the same type, and of
    // one in which two functions have each other's bodies.
    for ([_]Sample{ .{ .calls = .{ 1, 2, 3, 4, 5, 6, 7, 1 } }, .{ .calls = .{ 1, 2, 4, 3, 5, 6, 7, 0 } } }) |other| {
        const wrong = try split.split(arena, try other.text(arena), 3);
        try expectFault("a function has another body", text, wrong.texts);
    }
}

test "another value, another name's owner and other visibility are found" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try (Sample{}).text(arena);
    try expectFault("a table is another", text, (try split.split(arena, try (Sample{ .state = 8 }).text(arena), 3)).texts);
    try expectFault("an alias is another", text, (try split.split(arena, try (Sample{ .second_name_of = 3 }).text(arena), 1)).texts);
    try expectFault("another visibility", try (Sample{ .state_linkage = .external }).text(arena), (try split.split(arena, text, 2)).texts);
    try expectFault("a name is another", text, (try split.split(arena, try (Sample{ .ends = .{ "with @@iterator", "with @@iterator.other" } }).text(arena), 3)).texts);
    // A number may be another one, but not one that is taken, nor another in another part.
    const made = try split.split(arena, text, 2);
    const taken = try arena.dupe(u8, made.texts[0]);
    const second = "sample__struct_1.f__func_1";
    const first = "sample__struct_0.f__func_0";
    @memcpy(taken[std.mem.indexOf(u8, taken, second).?..][0..second.len], first);
    try expectFault("two things have one name", text, &.{ taken, made.texts[1] });
    const other = try arena.dupe(u8, made.texts[1]);
    other[std.mem.indexOf(u8, other, second).? + second.len - 1] = '2';
    try expectFault("a name is another", text, &.{ made.texts[0], other });
    try expectFault("a private name that other programs can see", text, (try split.split(arena, try (Sample{ .state_linkage = .external }).text(arena), 2)).texts);
}

fn expectFault(what: []const u8, file: []const u8, parts: []const []const u8) !void {
    const fault = (try check.check(testing.allocator, file, parts)) orelse return error.NothingFound;
    try testing.expectEqualStrings(what, fault.what);
}

/// `split` does not take a file. testing.expectError would print the parts, all their bytes.
fn expectRefused(why: split.Error, made: split.Error!split.Parts) !void {
    if (made) |_| return error.NotRefused else |is| try testing.expectEqual(why, is);
}

test "what the splitter does not know it refuses" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try expectRefused(error.UnknownLinkage, split.split(arena, try (Sample{ .state_linkage = .appending }).text(arena), 2));
    try expectRefused(error.UnknownLinkage, split.split(arena, try (Sample{ .state_linkage = .available_externally }).text(arena), 2));
    // One name with `#` for `@` would be another function's.
    try expectRefused(error.NameTaken, split.split(arena, try (Sample{ .ends = .{ "with @x", "with #x" } }).text(arena), 2));
    const text = try (Sample{}).text(arena);
    try expectRefused(error.TooManyParts, split.split(arena, text, 0));
    try expectRefused(error.Malformed, split.split(arena, text[0 .. text.len - 4], 2));
    try expectRefused(error.Malformed, split.split(arena, "BC\xC0\xDE\xff\xff\xff\xff\xff\xff\xff\xff", 2));
    // Any one byte of the file's another: an error or parts, never a crash.
    var prng: std.Random.DefaultPrng = .init(1453);
    for (0..400) |_| {
        const damaged = try arena.dupe(u8, text);
        damaged[prng.random().uintLessThan(usize, damaged.len)] ^= @as(u8, 1) << prng.random().int(u3);
        _ = split.split(arena, damaged, 2) catch continue;
    }
}
