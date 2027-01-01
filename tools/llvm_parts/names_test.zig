//! names.zig on small programs that Zig's own writer of bitcode makes: what a number of
//! the compiler's becomes, and what a change of the program changes in the names.

const std = @import("std");
const builtin = @import("builtin");
const Builder = std.zig.llvm.Builder;
const bitstream = @import("bitstream.zig");
const split = @import("split.zig");
const check = @import("check.zig");
const testing = std.testing;
const Allocator = std.mem.Allocator;

/// A private function that adds a number to its argument, asks for the length of a text and
/// calls another.
const Function = struct {
    name: []const u8,
    adds: i32 = 0,
    says: ?[]const u8 = null,
    calls: ?usize = null,
    /// Whose address it gives away.
    gives: ?usize = null,
    /// Whether it says how long the text is, too.
    with_length: bool = false,
    /// The line where it says that it is, as `@src()` does.
    line: ?i32 = null,
    /// Whether the program has it only because it had a use for it before.
    left: bool = false,
    type: enum { int, long } = .int,
};

/// The compiler's file for a program of `functions`. The constant of each text has a number that
/// no function's has. What none of them names has a second name that others know, so that the
/// program uses it, but where it is `left`; and where each is named, the first has one.
fn programOf(arena: Allocator, functions: []const Function, first_constant: usize) ![]const u8 {
    return programFor(arena, functions, first_constant, "generic");
}

/// The same for the machine `processor`.
fn programFor(arena: Allocator, functions: []const Function, first_constant: usize, processor: []const u8) ![]const u8 {
    var b: Builder = try .init(.{ .allocator = arena, .name = "program", .target = &builtin.target });
    const length = try b.addFunction(try b.fnType(.i32, &.{.ptr}, .normal), try b.strtabString("length"), .default);
    const place = try b.opaqueType(try b.string("lang.SourceLocation"));
    b.namedTypeSetBody(place, try b.structType(.normal, &.{ .ptr, .i32, .i32 }));
    const made = try arena.alloc(Builder.Function.Index, functions.len);
    for (functions, made) |f, *index| {
        const of: Builder.Type = if (f.type == .int) .i32 else .i64;
        index.* = try b.addFunction(try b.fnType(of, &.{of}, .normal), try b.strtabString(f.name), .default);
        index.setLinkage(.internal, &b);
        index.setUnnamedAddr(.unnamed_addr, &b);
        var own: [3]Builder.Attribute.Index = undefined;
        for (&own, [_][2][]const u8{ .{ "frame-pointer", "all" }, .{ "target-cpu", processor }, .{ "target-features", processor } }) |*of_index, text|
            of_index.* = try b.attr(.{ .string = .{ .kind = try b.string(text[0]), .value = try b.string(text[1]) } });
        index.setAttributes(try b.fnAttrs(&.{try b.attrs(&own)}), &b);
    }
    for (functions, made, 0..) |f, index, i| {
        const of: Builder.Type = if (f.type == .int) .i32 else .i64;
        var wip: Builder.WipFunction = try .init(&b, .{ .function = index, .strip = true });
        defer wip.deinit();
        wip.cursor = .{ .block = try wip.block(0, "") };
        var value = try wip.bin(.add, wip.arg(0), try b.intValue(of, f.adds), "");
        if (f.says) |text| {
            const constant = try b.addVariable(try b.strtabStringFmt("__anon_{d}", .{first_constant + i}), try b.arrayType(text.len + 1, .i8), .default);
            try constant.setInitializer(try b.stringConst(try b.fmt("{s}\x00", .{text})), &b);
            constant.setMutability(.constant, &b);
            constant.ptrConst(&b).global.setLinkage(.internal, &b);
            constant.ptrConst(&b).global.setUnnamedAddr(.unnamed_addr, &b);
            const back = try wip.call(.normal, .default, .none, length.typeOf(&b), length.toValue(&b), &.{constant.toValue(&b)}, "");
            value = try wip.bin(.xor, value, try wip.conv(.unsigned, back, .unneeded, of, ""), "");
            if (f.with_length) {
                const takes = b.getGlobal(try b.strtabString("takes")) orelse (try b.addFunction(try b.fnType(.void, &.{ .ptr, .i64 }, .normal), try b.strtabString("takes"), .default)).ptrConst(&b).global;
                _ = try wip.call(.normal, .default, .none, takes.typeOf(&b), takes.toValue(), &.{ constant.toValue(&b), try b.intValue(.i64, text.len) }, "");
            }
        }
        if (f.line) |line| {
            const constant = try b.addVariable(try b.strtabStringFmt("__anon_{d}", .{first_constant + functions.len + i}), place, .default);
            try constant.setInitializer(try b.structConst(place, &.{ try b.nullConst(.ptr), try b.intConst(.i32, line), try b.intConst(.i32, 5) }), &b);
            constant.setMutability(.constant, &b);
            constant.ptrConst(&b).global.setLinkage(.internal, &b);
            constant.ptrConst(&b).global.setUnnamedAddr(.unnamed_addr, &b);
            const back = try wip.call(.normal, .default, .none, length.typeOf(&b), length.toValue(&b), &.{constant.toValue(&b)}, "");
            value = try wip.bin(.xor, value, try wip.conv(.unsigned, back, .unneeded, of, ""), "");
        }
        if (f.gives) |other| {
            const back = try wip.call(.normal, .default, .none, length.typeOf(&b), length.toValue(&b), &.{made[other].toValue(&b)}, "");
            value = try wip.bin(.xor, value, try wip.conv(.unsigned, back, .unneeded, of, ""), "");
        }
        if (f.calls) |other| {
            const callee: Builder.Type = if (functions[other].type == .int) .i32 else .i64;
            const back = try wip.call(.normal, .default, .none, made[other].typeOf(&b), made[other].toValue(&b), &.{try wip.conv(.unsigned, value, .unneeded, callee, "")}, "");
            value = try wip.bin(.xor, value, try wip.conv(.unsigned, back, .unneeded, of, ""), "");
        }
        _ = try wip.ret(value);
        try wip.finish();
    }
    var known: std.StringHashMapUnmanaged(usize) = .empty;
    for (functions, made, 0..) |f, index, i| {
        for (functions) |other| {
            if (other.calls == i or other.gives == i) break;
        } else if (!f.left) {
            const name = f.name[0 .. std.mem.indexOf(u8, f.name, "__") orelse f.name.len];
            const times = try known.getOrPutValue(arena, name, 0);
            times.value_ptr.* += 1;
            _ = try b.addAlias(try b.strtabStringFmt("known.{s}.{d}", .{ name, times.value_ptr.* }), index.typeOf(&b), .default, index.toConst(&b));
        }
    }
    if (known.count() == 0) _ = try b.addAlias(try b.strtabString("known"), made[0].typeOf(&b), .default, made[0].toConst(&b));
    return std.mem.sliceAsBytes(try b.toBitcode(arena, .{ .name = "test", .version = .{ .major = 0, .minor = 17, .patch = 1 } }));
}

/// A program in one part, compared with its file.
const Made = struct {
    names: []const []const u8,
    texts: []const []const u8,
    parts: []const check.Part,
    counts: split.Counts,

    fn of(arena: Allocator, functions: []const Function, first_constant: usize, parts: u32) !Made {
        const text = try programOf(arena, functions, first_constant);
        const made = try split.split(arena, text, parts);
        try testing.expectEqual(@as(?check.Fault, null), try check.check(testing.allocator, text, made.names, made.alike, made.parts));
        var texts: std.ArrayList([]const u8) = .empty;
        for (made.parts) |part| {
            var items: check.Items = .init(arena, try bitstream.padded(arena, part.text));
            while (try items.next()) |item| switch (item) {
                .block => |block| if (block.id == split.block.module or block.id == split.block.constants) try items.enter(block) else {
                    items.pass(block);
                },
                .record => |record| if (items.depth == 2 and record.code == 9) {
                    const is = try arena.alloc(u8, record.values.len);
                    for (is, record.values) |*c, letter| c.* = @intCast(letter);
                    try texts.append(arena, is);
                },
                .end => {},
            };
        }
        // The variables are before the functions in the file.
        return .{ .names = made.names, .texts = texts.items, .parts = made.parts, .counts = made.counts };
    }

    /// The new name of the only one whose name began like that.
    fn named(self: Made, start: []const u8) ![]const u8 {
        var found: ?[]const u8 = null;
        for (self.names) |name| if (std.mem.startsWith(u8, name, start)) {
            if (found != null) return error.TwoOfThem;
            found = name;
        };
        return found orelse error.NoneOfThem;
    }

    /// How many different ones there are, but for the second names.
    fn different(self: Made, arena: Allocator) !usize {
        var each: std.StringHashMapUnmanaged(void) = .empty;
        for (self.names) |name| if (!std.mem.startsWith(u8, name, "known")) try each.put(arena, name, {});
        return each.count();
    }

    fn has(self: Made, name: []const u8) bool {
        for (self.names) |is| if (std.mem.eql(u8, is, name)) return true;
        return false;
    }
};

test "a copy of a function has the number of its code, whatever the compiler counted before it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const before: Made = try .of(arena, &.{ .{ .name = "mem.eql__func_507", .adds = 1 }, .{ .name = "mem.eql__func_912", .adds = 2 }, .{ .name = "mem.eql__func_913", .adds = 2, .type = .long } }, 1000, 1);
    // Another copy is first, and every number is another.
    const after: Made = try .of(arena, &.{ .{ .name = "mem.eql__func_8", .adds = 3 }, .{ .name = "mem.eql__func_914", .adds = 2, .type = .long }, .{ .name = "mem.eql__func_1021", .adds = 2 }, .{ .name = "mem.eql__func_1022", .adds = 1 } }, 2000, 1);
    var different: std.StringHashMapUnmanaged(void) = .empty;
    for (before.names) |name| {
        if (!after.has(name)) std.debug.print("{s} is not in {any}\n", .{ name, after.names.len });
        try different.put(arena, name, {});
    }
    for (before.names) |name| try testing.expect(after.has(name));
    try testing.expectEqual(before.names.len, different.count());
}

test "a function is called the same whichever processor the program is for" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const functions = [_]Function{ .{ .name = "mem.eql__func_507", .adds = 1 }, .{ .name = "mem.eql__func_912", .adds = 2, .calls = 0 }, .{ .name = "main.f", .calls = 1 } };
    const first = (try split.split(arena, try programFor(arena, &functions, 1000, "generic"), 1)).names;
    const second = (try split.split(arena, try programFor(arena, &functions, 1000, "znver5"), 1)).names;
    for (first, second) |a, b| try testing.expectEqualStrings(a, b);
}

test "copies of one code are told apart by what they call, and then counted" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // Two that call copies of another function, and those two call functions with names.
    const functions = [_]Function{
        .{ .name = "main.one" },
        .{ .name = "main.two", .adds = 1 },
        .{ .name = "fmt.write__func_1", .calls = 0 },
        .{ .name = "fmt.write__func_2", .calls = 1 },
        .{ .name = "fmt.print__func_3", .calls = 2 },
        .{ .name = "fmt.print__func_4", .calls = 3 },
    };
    const before: Made = try .of(arena, &functions, 100, 1);
    // The same in another order: whichever the compiler counted first.
    var turned = functions;
    turned[2].name = "fmt.write__func_7";
    turned[4].name = "fmt.print__func_9";
    const after: Made = try .of(arena, &turned, 100, 1);
    for (before.names) |name| try testing.expect(after.has(name));
}

test "copies that nothing tells apart are one, where they are only called" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var functions = [_]Function{
        .{ .name = "mem.eql__func_1", .adds = 1 },
        .{ .name = "mem.eql__func_2", .adds = 1 },
        // Another code, another type, another name.
        .{ .name = "mem.eql__func_3", .adds = 2 },
        .{ .name = "mem.eql__func_4", .adds = 1, .type = .long },
        .{ .name = "mem.find__func_5", .adds = 1 },
        // Two that call the first two.
        .{ .name = "mem.starts__func_6", .calls = 0 },
        .{ .name = "mem.starts__func_7", .calls = 1 },
        .{ .name = "mem.starts__func_8", .calls = 2 },
        // Two pairs that call each other.
        .{ .name = "a.even__func_9", .calls = 9 },
        .{ .name = "a.odd__func_10", .calls = 8 },
        .{ .name = "a.even__func_11", .calls = 11 },
        .{ .name = "a.odd__func_12", .calls = 10 },
        .{ .name = "main.f", .calls = 5 },
        .{ .name = "main.g", .calls = 6 },
        .{ .name = "main.h", .calls = 7 },
        .{ .name = "main.i", .calls = 8 },
        .{ .name = "main.j", .calls = 10 },
    };
    for ([_]u32{ 1, 4 }) |parts| {
        const made: Made = try .of(arena, &functions, 100, parts);
        for ([_][2]usize{ .{ 0, 1 }, .{ 5, 6 }, .{ 8, 10 }, .{ 9, 11 } }) |pair| try testing.expectEqualStrings(made.names[1 + pair[0]], made.names[1 + pair[1]]);
        try testing.expectEqual(1 + functions.len - 4, try made.different(arena));
        try testing.expectEqual(functions.len - 4, made.counts.functions);
        try testing.expectEqual(@as(usize, 4), made.counts.alike);
    }
    // Somebody may ask whether two addresses are the same: then the two are two, and so are those
    // that call them.
    functions[12].gives = 1;
    const given: Made = try .of(arena, &functions, 100, 4);
    try testing.expectEqual(1 + functions.len - 2, try given.different(arena));
    try testing.expectEqual(functions.len - 2, given.counts.functions);
}

test "in a release each function is there for itself, with debug information or without" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try bitstream.padded(arena, try programOf(arena, &.{
        .{ .name = "mem.eql__func_1", .adds = 1 },
        .{ .name = "mem.eql__func_2", .adds = 1 },
        .{ .name = "main.f", .calls = 0 },
        .{ .name = "main.g", .calls = 1 },
    }, 100));
    for ([_]split.Choice{ .{}, .ofRelease(&.{}, null, null) }, [_]usize{ 3, 4 }) |choice, functions| {
        const splitter: split.Splitter = try .init(arena, text, 1, choice);
        var there: usize = 0;
        for (splitter.bodies.items) |b| there += @intFromBool(b.part == 0);
        try testing.expectEqual(functions, there);
    }
}

test "one more of the copies that nothing tells apart does not change the names of the others" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // A copy for each of so many functions with names, one that calls a copy of another function, which has one of
    // its own, and one that calls two.
    const users = 12;
    var functions: std.ArrayList(Function) = .empty;
    for (0..users) |i| {
        try functions.append(arena, .{ .name = try std.fmt.allocPrint(arena, "main.f{d}", .{i}), .calls = functions.items.len + 1 });
        try functions.append(arena, .{ .name = try std.fmt.allocPrint(arena, "fmt.write__func_{d}", .{100 + i}), .calls = functions.items.len + 1 });
        try functions.append(arena, .{ .name = try std.fmt.allocPrint(arena, "mem.eql__func_{d}", .{200 + i}), .adds = 1 });
    }
    const namesOf = struct {
        fn namesOf(memory: Allocator, all: []const Function) ![]const []const u8 {
            const splitter: split.Splitter = try .init(memory, try bitstream.padded(memory, try programOf(memory, all, 1000)), 1, .ofRelease(&.{}, null, null));
            const names = try splitter.namesOfAll();
            return names[names.len - splitter.named.items.len + 1 ..][0..all.len];
        }
    }.namesOf;
    const before = try namesOf(arena, functions.items);
    for (0..8) |one| {
        var more = try functions.clone(arena);
        // First in the file, where its copies have the numbers before all others.
        try more.insertSlice(arena, 0, &.{
            .{ .name = try std.fmt.allocPrint(arena, "main.new{d}", .{one}), .calls = 1 },
            .{ .name = "fmt.write__func_1", .calls = 2 },
            .{ .name = "mem.eql__func_2", .adds = 1 },
        });
        for (more.items[3..]) |*f| if (f.calls) |*callee| {
            callee.* += 3;
        };
        const after = try namesOf(arena, more.items);
        var others: usize = 0;
        for (before, after[3..]) |a, b| others += @intFromBool(!std.mem.eql(u8, a, b));
        try testing.expectEqual(0, others);
        var each: std.StringHashMapUnmanaged(void) = .empty;
        for (after) |name| try each.put(arena, name, {});
        try testing.expectEqual(more.items.len, each.count());
    }
}

test "a text that several functions say is there once" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const functions = [_]Function{
        .{ .name = "main.f", .says = "a text" },
        .{ .name = "main.g", .says = "a text" },
        .{ .name = "main.h", .says = "another" },
        // What the two say of themselves is another text for each.
        .{ .name = "mem.eql__func_12", .adds = 1, .says = "eql__func_12" },
        .{ .name = "mem.eql__func_34", .adds = 2, .says = "eql__func_34" },
        // And of two copies that are one it is one.
        .{ .name = "mem.find__func_56", .says = "find__func_56" },
        .{ .name = "mem.find__func_78", .says = "find__func_78" },
        .{ .name = "main.i", .calls = 5 },
        .{ .name = "main.j", .calls = 6 },
    };
    const made: Made = try .of(arena, &functions, 100, 3);
    try testing.expectEqual(@as(usize, 5), made.counts.variables);
    try testing.expectEqual(functions.len - 1, made.counts.functions);
}

test "a change of a function does not change the names of those that call it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var functions = [_]Function{ .{ .name = "mem.eql__func_507", .adds = 1 }, .{ .name = "mem.find__func_508", .calls = 0 }, .{ .name = "main.f", .calls = 1 } };
    const before: Made = try .of(arena, &functions, 100, 1);
    functions[0].adds = 5;
    const after: Made = try .of(arena, &functions, 100, 1);
    try testing.expectEqualStrings(try before.named("mem.find"), try after.named("mem.find"));
    try testing.expect(!std.mem.eql(u8, try before.named("mem.eql"), try after.named("mem.eql")));
}

test "a structure has the number of its place among those of its name" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const before: Made = try .of(arena, &.{ .{ .name = "main.f__struct_412.g" }, .{ .name = "main.f__struct_733.g" }, .{ .name = "main.h__enum_120__struct_734.g" } }, 100, 1);
    const after: Made = try .of(arena, &.{ .{ .name = "main.h__enum_999__struct_988.g" }, .{ .name = "main.f__struct_987.g" }, .{ .name = "main.f__struct_501.g" }, .{ .name = "main.a__struct_500.g" } }, 100, 1);
    for (before.names) |name| try testing.expect(after.has(name));
    // Nothing else in a name is a number of the compiler's, and what others know keeps its own.
    const other: Made = try .of(arena, &.{ .{ .name = "main.a__b_12" }, .{ .name = "main.a__structs_12" }, .{ .name = "main.a__struct_" } }, 100, 1);
    for ([_][]const u8{ "main.a__b_12", "main.a__structs_12", "main.a__struct_", "length" }) |name| try testing.expect(other.has(name));
}

test "a constant has the number of its value, and what a text says of a function is the function's" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const functions = [_]Function{
        .{ .name = "main.f", .says = "a text" },
        .{ .name = "main.g", .says = "another" },
        .{ .name = "mem.eql__func_12345", .says = "eql__func_12345" },
        .{ .name = "main.h__struct_678.i", .says = "Box(main.h__struct_678)" },
        // No name of the file's.
        .{ .name = "main.j", .says = "eql__func_54321 h__struct_67 a__b_12 __func_" },
    };
    const before: Made = try .of(arena, &functions, 100, 1);
    var turned: [functions.len + 1]Function = undefined;
    turned[0] = .{ .name = "main.new", .says = "a new text" };
    for (functions, turned[1..]) |f, *is| is.* = f;
    turned[3] = .{ .name = "mem.eql__func_99887", .says = "eql__func_99887" };
    turned[4] = .{ .name = "main.h__struct_999.i", .says = "Box(main.h__struct_999)" };
    const after: Made = try .of(arena, &turned, 7000, 1);
    for (before.names) |name| try testing.expect(after.has(name));
    for (before.texts) |text| {
        for (after.texts) |other| {
            if (std.mem.eql(u8, text, other)) break;
        } else return error.AnotherText;
    }
    const eql = try before.named("mem.eql");
    const structure = try before.named("main.h");
    var found: usize = 0;
    for (before.texts) |text| {
        if (std.mem.startsWith(u8, text, "eql__func_") and text.len == 15) {
            try testing.expectEqualStrings(eql[eql.len - 5 ..], text[10..]);
            found += 1;
        } else if (std.mem.startsWith(u8, text, "Box(")) {
            try testing.expectEqualStrings(structure[structure.len - 5 .. structure.len - 2], text[text.len - 4 .. text.len - 1]);
            found += 1;
        } else if (std.mem.eql(u8, text, functions[4].says.?) or std.mem.eql(u8, text, "a text") or std.mem.eql(u8, text, "another")) found += 1;
    }
    try testing.expectEqual(@as(usize, 5), found);
}

test "one function more changes the parts that have it and its text, and no other" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const before = try arena.alloc(Function, 200);
    for (before, 0..) |*f, i| f.* = .{
        .name = try std.fmt.allocPrint(arena, "module{d}.{s}{d}", .{ i / 5, if (i % 2 == 0) "f" else "copy__func_", if (i % 2 == 0) i else 2 * i }),
        .adds = @intCast(i),
        .says = if (i % 3 == 0) try std.fmt.allocPrint(arena, "text {d}", .{i}) else null,
        .calls = if (i > 0) i - 1 else null,
    };
    // In the middle of them, and all that the compiler counts after it is one more.
    const after = try arena.alloc(Function, 201);
    for (after, 0..) |*f, i| f.* = if (i < 100) before[i] else if (i == 100) .{ .name = "module100.new__func_200", .says = "a new text", .calls = 7 } else .{
        .name = if (i % 2 == 1) before[i - 1].name else try std.fmt.allocPrint(arena, "module{d}.copy__func_{d}", .{ (i - 1) / 5, 2 * i + 1 }),
        .adds = before[i - 1].adds,
        .says = before[i - 1].says,
        .calls = if (i == 101) 99 else i - 1,
    };
    const parts = 16;
    const one: Made = try .of(arena, before, 1000, parts);
    const other: Made = try .of(arena, after, 5000, parts);
    var changed: usize = 0;
    for (one.parts, other.parts) |a, b| changed += @intFromBool(!std.mem.eql(u8, a.text, b.text));
    // The text goes with the function.
    try testing.expectEqual(1, changed);
}

/// The parts of a release whose objects are kept, each compared with the file.
const KeptParts = struct {
    fn of(memory: Allocator, program: []const u8) ![]const []const u8 {
        const text = try bitstream.padded(memory, program);
        var splitter: split.Splitter = try .init(memory, text, 16, .ofKept(&.{}));
        var checker: check.Checker = .init(memory, text, try splitter.namesOfAll(), splitter.alike);
        checker.to_copy = splitter.lent;
        checker.visible = splitter.visible;
        checker.entered = splitter.entered;
        checker.copies = splitter.copies;
        const parts = try memory.alloc([]const u8, 16);
        for (parts, 0..) |*bytes, number| {
            const part = try splitter.part(@intCast(number));
            try testing.expectEqual(null, try checker.next(part));
            bytes.* = try memory.dupe(u8, part.text);
        }
        try testing.expectEqual(null, checker.end());
        return parts;
    }

    fn others(before: []const []const u8, after: []const []const u8) usize {
        var count: usize = 0;
        for (before, after) |a, b| count += @intFromBool(!std.mem.eql(u8, a, b));
        return count;
    }
};

test "in a release of kept parts an array of another length changes the part that has it, and none that names it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const Program = struct {
        /// Eight functions read a table, each from a place of its own. It is so long that they have its name alone.
        fn of(memory: Allocator, entries: usize) ![]const u8 {
            var b: Builder = try .init(.{ .allocator = memory, .name = "program", .target = &builtin.target });
            const array = try b.arrayType(entries, .i64);
            const table = try b.addVariable(try b.strtabString("names.table"), array, .default);
            const values = try memory.alloc(Builder.Constant, entries);
            for (values, 0..) |*value, i| value.* = try b.intConst(.i64, i);
            try table.setInitializer(try b.arrayConst(array, values), &b);
            table.setMutability(.constant, &b);
            table.ptrConst(&b).global.setLinkage(.internal, &b);
            for (0..8) |i| {
                const function = try b.addFunction(try b.fnType(.i64, &.{.i64}, .normal), try b.strtabStringFmt("file{d}.f", .{i}), .default);
                var wip: Builder.WipFunction = try .init(&b, .{ .function = function, .strip = true });
                defer wip.deinit();
                wip.cursor = .{ .block = try wip.block(0, "") };
                const at = try wip.gep(.inbounds, .i64, table.toValue(&b), &.{wip.arg(0)}, "");
                _ = try wip.ret(try wip.bin(.add, try wip.load(.normal, .i64, at, .default, ""), try b.intValue(.i64, i), ""));
                try wip.finish();
            }
            return std.mem.sliceAsBytes(try b.toBitcode(memory, .{ .name = "test", .version = .{ .major = 0, .minor = 17, .patch = 1 } }));
        }
    };
    const before = try KeptParts.of(arena, try Program.of(arena, 600));
    try testing.expectEqual(1, KeptParts.others(before, try KeptParts.of(arena, try Program.of(arena, 601))));
}

test "in a release of kept parts a small function is in each part that calls it, and a change of a larger one is in one part" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // Eight that are called from elsewhere and call one each, which has more instructions than another part may have of it, and
    // one small one that all of those call.
    var functions: std.ArrayList(Function) = .empty;
    try functions.append(arena, .{ .name = "small.f", .adds = 3 });
    for (0..8) |i| {
        try functions.append(arena, .{ .name = try std.fmt.allocPrint(arena, "large{d}.f", .{i}), .adds = @intCast(i), .says = "a text", .line = 7, .gives = 0, .calls = 0, .type = .long });
        try functions.append(arena, .{ .name = try std.fmt.allocPrint(arena, "user{d}.g", .{i}), .says = "another text", .line = 8, .gives = 0, .calls = 1 + 2 * i, .type = .long });
    }
    const before = try KeptParts.of(arena, try programOf(arena, functions.items, 100));
    functions.items[5].adds = 1000;
    try testing.expectEqual(1, KeptParts.others(before, try KeptParts.of(arena, try programOf(arena, functions.items, 100))));
    functions.items[5].adds = 2;
    functions.items[0].adds = 4;
    try testing.expect(KeptParts.others(before, try KeptParts.of(arena, try programOf(arena, functions.items, 100))) > 2);
}

test "a function that says another text changes its own part, and no other" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const before = try arena.alloc(Function, 120);
    for (before, 0..) |*f, i| f.* = .{
        .name = try std.fmt.allocPrint(arena, "module{d}.f{d}", .{ i / 4, i }),
        .adds = @intCast(i),
        // One for each function, and one that several say: the first of them has it.
        .says = if (i % 10 == 9) "said by many" else try std.fmt.allocPrint(arena, "text {d}", .{i}),
    };
    const after = try arena.dupe(Function, before);
    // All of one module, as where a line more stands above them.
    for (after[40..44]) |*f| f.says = try std.fmt.allocPrint(arena, "{s}, a line further on", .{f.says.?});
    const parts = 16;
    const one: Made = try .of(arena, before, 1000, parts);
    const other: Made = try .of(arena, after, 1000, parts);
    var changed: usize = 0;
    for (one.parts, other.parts) |a, b| changed += @intFromBool(!std.mem.eql(u8, a.text, b.text));
    try testing.expectEqual(1, changed);
}

test "where a check stands in the source, which its text says, is not in the names of its functions" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const functions = [_]Function{
        .{ .name = "invariant.failed__func_7", .says = "a tree without a root at dom:tree.zig:98:13 in remove", .with_length = true },
        .{ .name = "invariant.failed__func_8", .says = "a tree without a root at dom:tree.zig:107:9 in remove", .with_length = true },
        .{ .name = "invariant.failed__func_9", .says = "a tree without a root at dom:tree.zig:98:13 in insert", .with_length = true },
        .{ .name = "tree.remove", .calls = 0 },
        .{ .name = "tree.take", .calls = 1 },
        .{ .name = "tree.insert", .calls = 2 },
    };
    var lower = functions;
    lower[0].says = "a tree without a root at dom:tree.zig:101:13 in remove";
    lower[1].says = "a tree without a root at dom:tree.zig:110:9 in remove";
    lower[2].says = "a tree without a root at dom:tree.zig:101:13 in insert";
    const before: Made = try .of(arena, &functions, 100, 1);
    const after: Made = try .of(arena, &lower, 100, 1);
    for (before.names, after.names) |a, b| try testing.expectEqualStrings(a, b);
    // They are three all the same, and each says its own.
    for (before.names, 0..) |name, i| for (before.names[0..i]) |other| try testing.expect(!std.mem.eql(u8, name, other));
    for (lower[0..3]) |f| {
        for (after.texts) |text| {
            if (std.mem.find(u8, text, f.says.?) != null) break;
        } else return error.NotSaid;
    }
}

test "one line more in a file changes the parts of what stands below it, and not of those that call it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const before = try arena.alloc(Function, 120);
    for (before, 0..) |*f, i| f.* = .{
        // Copies of generic functions, each called from other modules.
        .name = try std.fmt.allocPrint(arena, "module{d}.f{d}__func_{d}", .{ i / 4, i % 2, 1000 + i }),
        .adds = @intCast(i),
        .calls = (i + 61) % before.len,
        .line = @intCast(10 * i),
    };
    const after = try arena.dupe(Function, before);
    for (after[42..44]) |*f| f.line = f.line.? + 1;
    const parts = 16;
    const one: Made = try .of(arena, before, 1000, parts);
    const other: Made = try .of(arena, after, 1000, parts);
    var changed: usize = 0;
    for (one.parts, other.parts) |a, b| changed += @intFromBool(!std.mem.eql(u8, a.text, b.text));
    try testing.expectEqual(1, changed);
}

/// Functions in the modules of a program, with texts and lines, which call each other.
fn many(arena: Allocator, n: usize) ![]Function {
    const all = try arena.alloc(Function, n);
    for (all, 0..) |*f, i| f.* = .{
        .name = try std.fmt.allocPrint(arena, "module{d}.f{d}__func_{d}", .{ i / 4, i % 2, 1000 + i }),
        .adds = @intCast(i),
        .calls = (i + 61) % n,
        .says = if (i % 3 == 0) try std.fmt.allocPrint(arena, "text {d}", .{i / 9}) else null,
        .line = if (i % 5 == 0) @intCast(10 * i) else null,
    };
    return all;
}

test "a part is the same whatever the order was in which the compiler made its functions" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const before = try many(arena, 120);
    // The first stays: it has the name that others know. Each other one is somewhere else.
    const places = try arena.alloc(usize, before.len);
    for (places, 0..) |*place, i| place.* = i;
    var random: std.Random.DefaultPrng = .init(1453);
    random.random().shuffle(usize, places[1..]);
    const after = try arena.alloc(Function, before.len);
    for (before, places) |f, place| {
        after[place] = f;
        after[place].calls = places[f.calls.?];
    }
    for ([_]u32{ 1, 16 }) |parts| {
        const one: Made = try .of(arena, before, 1000, parts);
        const other: Made = try .of(arena, after, 1000, parts);
        for (one.parts, other.parts) |a, b| try testing.expectEqualSlices(u8, a.text, b.text);
    }
}

test "what the program does not use any more is in no part, and changes none" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const before = try many(arena, 120);
    // As a compiler that stays has them after an edit: of some functions there is the one that was
    // before too. They call what is there still and each other, in a circle, and one has a text
    // of its own.
    const after = try arena.alloc(Function, before.len + 6);
    @memcpy(after[0..before.len], before);
    for (after[before.len..], 0..) |*f, i| {
        f.* = before[7 * i];
        f.left = true;
        f.name = try std.fmt.allocPrint(arena, "{s}{d}", .{ f.name[0 .. f.name.len - 4], 7000 + i });
        f.calls = if (i % 2 == 0) before.len + (i + 2) % 6 else i;
    }
    after[before.len + 1].says = "said by nobody now";
    for ([_]u32{ 1, 16 }) |parts| {
        const one: Made = try .of(arena, before, 1000, parts);
        const other: Made = try .of(arena, after, 1000, parts);
        for (one.parts, other.parts) |a, b| try testing.expectEqualSlices(u8, a.text, b.text);
    }
}

test "what is said to be used by nothing is found where a part has it, or others know it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try programOf(arena, try many(arena, 12), 1000);
    const made = try split.split(arena, text, 2);
    var used: usize = 0;
    for (0..made.names.len) |wrong| {
        // For this one another is in the parts.
        if (made.alike.values[wrong] != wrong) continue;
        const living = try arena.alloc(bool, made.names.len);
        @memset(living, true);
        living[wrong] = false;
        var said = made.alike;
        said.living = living;
        const fault = (try check.check(testing.allocator, text, made.names, said, made.parts)).?;
        const others_know = !std.mem.startsWith(u8, made.names[wrong], "module") and !std.mem.startsWith(u8, made.names[wrong], "__anon");
        try testing.expectEqualStrings(if (others_know) "what others know is said to be used by nothing" else "it has what is said to be used by nothing", fault.what);
        used += 1;
    }
    try testing.expect(used > 12);
}

test "one more of the structures that nothing tells apart does not change the names of the others" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // As the places where something is allocated: each a copy of one function with a structure of its own.
    const Sites = struct {
        fn of(memory: Allocator, users: []const []const u8) ![]Function {
            const functions = try memory.alloc(Function, 3 * users.len);
            for (users, 0..) |user, i| functions[3 * i ..][0..3].* = .{
                .{ .name = try std.fmt.allocPrint(memory, "heap.of__func_{d}__struct_{d}.site", .{ 100 + i, 200 + i }) },
                .{ .name = try std.fmt.allocPrint(memory, "heap.of__func_{d}", .{100 + i}), .calls = 3 * i },
                .{ .name = user, .calls = 3 * i + 1 },
            };
            return functions;
        }
    };
    const before: Made = try .of(arena, try Sites.of(arena, &.{ "dom.remove", "dom.insert", "html.parse", "css.read" }), 1000, 1);
    const after: Made = try .of(arena, try Sites.of(arena, &.{ "dom.remove", "url.parse", "dom.insert", "html.parse", "css.read" }), 1000, 1);
    for ([_]usize{ 0, 1, 2, 3 }, [_]usize{ 0, 2, 3, 4 }) |i, now| for (0..3) |k| try testing.expectEqualStrings(before.names[1 + 3 * i + k], after.names[1 + 3 * now + k]);
}

test "structures of one name are told apart by what they have, and by nothing more than it takes" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // By a function that only one of them has; by code; and by whom it calls.
    const functions = [_]Function{
        .{ .name = "main.f__struct_10.g", .adds = 1 },
        .{ .name = "main.f__struct_20.g", .adds = 1 },
        .{ .name = "main.f__struct_20.h", .adds = 1 },
        .{ .name = "main.k__struct_30.g", .adds = 1 },
        .{ .name = "main.k__struct_40.g", .adds = 2 },
        .{ .name = "main.n__struct_50.g", .calls = 0 },
        .{ .name = "main.n__struct_60.g", .calls = 1 },
    };
    const before: Made = try .of(arena, &functions, 100, 1);
    // The compiler came to them the other way round.
    var turned = functions;
    for (&turned, [_][]const u8{ "main.f__struct_90.g", "main.f__struct_80.g", "main.f__struct_80.h", "main.k__struct_70.g", "main.k__struct_60.g", "main.n__struct_50.g", "main.n__struct_40.g" }) |*f, name| f.name = name;
    const after: Made = try .of(arena, &turned, 100, 1);
    for (0..functions.len) |i| try testing.expectEqualStrings(before.names[1 + i], after.names[1 + i]);
    // A change of the code of one that is told by its functions alone gives it no other name.
    turned[1].adds = 7;
    const changed: Made = try .of(arena, &turned, 100, 1);
    for ([_]usize{ 0, 1, 2 }) |i| try testing.expectEqualStrings(before.names[1 + i], changed.names[1 + i]);
}

test "the second function of a name has the name for itself once the first is not used any more" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const alone: Made = try .of(arena, &.{ .{ .name = "main.f", .adds = 1 }, .{ .name = "main.g", .calls = 0 } }, 100, 1);
    const after: Made = try .of(arena, &.{ .{ .name = "main.f", .adds = 5, .left = true }, .{ .name = "main.g", .calls = 2 }, .{ .name = "main.f.2", .adds = 1 } }, 100, 1);
    try testing.expectEqualStrings("main.f", after.names[3]);
    try testing.expectEqualSlices(u8, alone.parts[0].text, after.parts[0].text);
    // Where both are there, they are counted in the order of those that name them, not of the compiler's.
    const functions = [_]Function{ .{ .name = "main.f", .adds = 1 }, .{ .name = "main.f.2", .adds = 2 }, .{ .name = "main.g", .calls = 0 }, .{ .name = "main.h", .calls = 1 } };
    const one: Made = try .of(arena, &functions, 100, 1);
    var turned = functions;
    turned[0].adds = 2;
    turned[1].adds = 1;
    turned[2].calls = 1;
    turned[3].calls = 0;
    const other: Made = try .of(arena, &turned, 100, 1);
    try testing.expectEqualStrings(one.names[1], other.names[2]);
    try testing.expectEqualStrings(one.names[2], other.names[1]);
    // So each keeps its name, whatever becomes of its code.
    for (3..12) |adds| {
        var changed = functions;
        changed[0].adds = @intCast(adds);
        const made: Made = try .of(arena, &changed, 100, 1);
        for (1..3) |i| try testing.expectEqualStrings(one.names[i], made.names[i]);
    }
    // A name that ends like that and has no first one keeps it.
    const own: Made = try .of(arena, &.{.{ .name = "main.f.12" }}, 100, 1);
    try testing.expectEqualStrings("main.f.12", own.names[1]);
}

/// The names of the two functions that stand in a structure in `visit`: first that of the one that
/// adds 1, then that of the one that adds 2.
fn walksOf(arena: Allocator, functions: []const Function) ![2][]const u8 {
    const made: Made = try .of(arena, functions, 100, 4);
    var found: [2][]const u8 = undefined;
    var next: usize = 0;
    for (functions) |f| if (std.mem.endsWith(u8, f.name, ".Walk.each")) {
        // The file has them in this order too.
        next = for (made.names[next..], next..) |name, i| {
            if (std.mem.endsWith(u8, name, ".Walk.each")) break i;
        } else return error.NoneOfThem;
        found[@intCast(f.adds - 1)] = made.names[next];
        next += 1;
    };
    return found;
}

test "what stands in a function that the program does not have has the number of what it is, and two of them have two" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // A compiler that stays makes a generic function anew after a change, with another number, and
    // keeps what stood in it, a structure and its function, by the name that it had.
    const functions = [_]Function{
        .{ .name = "main.visit__func_900", .calls = 2, .left = true },
        .{ .name = "main.visit__func_4000", .calls = 3, .left = true },
        .{ .name = "main.visit__func_900.Walk.each", .adds = 1 },
        .{ .name = "main.visit__func_4000.Walk.each", .adds = 2 },
        .{ .name = "main.visit__func_7100", .adds = 3, .calls = 2 },
        .{ .name = "main.visit__func_7200", .adds = 4, .calls = 3 },
    };
    const before = try walksOf(arena, &functions);
    try testing.expect(!std.mem.eql(u8, before[0], before[1]));
    // Whatever the compiler counted before, and whichever it came to first.
    var turned: [functions.len]Function = undefined;
    for (functions, 0..) |f, i| turned[functions.len - 1 - i] = f;
    for (&turned) |*f| if (f.calls) |other| {
        f.calls = functions.len - 1 - other;
    };
    turned[2] = .{ .name = "main.visit__func_61.Walk.each", .adds = 2 };
    turned[3] = .{ .name = "main.visit__func_77.Walk.each", .adds = 1 };
    turned[4].name = "main.visit__func_61";
    turned[5].name = "main.visit__func_77";
    const after = try walksOf(arena, &turned);
    for (before, after) |a, b| try testing.expectEqualStrings(a, b);
    // One alone has the number of its place, and a text that names it has the same.
    const alone: Made = try .of(arena, &.{ .{ .name = "main.visit__func_900.Walk.each", .adds = 1 }, .{ .name = "main.says", .says = "visit__func_900.Walk" } }, 100, 1);
    const name = try alone.named("main.visit");
    const digits = name["main.visit__func_".len..][0 .. name.len - "main.visit__func_".len - ".Walk.each".len];
    var said = false;
    for (alone.texts) |text| said = said or std.mem.eql(u8, text, try std.fmt.allocPrint(arena, "visit__func_{s}.Walk", .{digits[digits.len - 3 ..]}));
    try testing.expect(said);
    try testing.expect(!std.mem.allEqual(u8, digits, '0'));
}

test "what stands in a function is called the same whether the function is the one of before or made anew" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // From nothing: two instances of a generic function, each with a structure's function in it.
    const fresh = [_]Function{
        .{ .name = "main.visit__func_500", .adds = 3, .calls = 2 },
        .{ .name = "main.visit__func_501", .adds = 4, .calls = 3 },
        .{ .name = "main.visit__func_500.Walk.each", .adds = 1 },
        .{ .name = "main.visit__func_501.Walk.each", .adds = 2 },
        .{ .name = "main.says", .says = "visit__func_500.Walk" },
    };
    // And from a compiler that stayed: both were made anew, and what stands in them was not.
    const stayed = [_]Function{
        .{ .name = "main.visit__func_710", .adds = 3, .calls = 2 },
        .{ .name = "main.visit__func_720", .adds = 4, .calls = 3 },
        .{ .name = "main.visit__func_900.Walk.each", .adds = 1 },
        .{ .name = "main.visit__func_400.Walk.each", .adds = 2 },
        .{ .name = "main.says", .says = "visit__func_900.Walk" },
        .{ .name = "main.visit__func_900", .calls = 2, .left = true },
        .{ .name = "main.visit__func_400", .calls = 3, .left = true },
    };
    for ([_]u32{ 1, 8 }) |parts| {
        const one: Made = try .of(arena, &fresh, 100, parts);
        const other: Made = try .of(arena, &stayed, 100, parts);
        for (one.parts, other.parts) |a, b| try testing.expectEqualSlices(u8, a.text, b.text);
    }
    // Another code of the function is no other name for what stands in it.
    var changed = fresh;
    changed[0].adds = 30;
    const before = try walksOf(arena, &fresh);
    for (before, try walksOf(arena, &changed)) |a, b| try testing.expectEqualStrings(a, b);
}
