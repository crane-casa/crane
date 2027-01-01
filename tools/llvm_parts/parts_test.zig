//! split.zig and check.zig on small files that Zig's own writer of bitcode makes: what
//! the parts have, and that each way in which they could be wrong is found.

const std = @import("std");
const builtin = @import("builtin");
const Builder = std.zig.llvm.Builder;
const bitstream = @import("bitstream.zig");
const split = @import("split.zig");
const check = @import("check.zig");
const Declared = @import("copied.zig").Declared;
const testing = std.testing;
const Allocator = std.mem.Allocator;

/// Eight functions of one type, private but for the first, each with a call of another;
/// a variable that they share, a constant without a name, one that names a block of a
/// function, and a second name for one of the functions.
pub const Sample = struct {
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
    /// Whether the third function needs a type, a constant and a function that no other does.
    more: bool = false,
    /// How many types and lists of attributes the third function has for itself.
    types: u32 = 0,
    /// Whether every function reads two constants of the file's own, a small and a large one, and
    /// what the small one is.
    known: ?i32 = null,
    /// Whether a function writes the variable that the others read.
    writes: bool = false,
    /// Whether the fifth function alone names that variable.
    alone: bool = false,
    /// Whether the third function calls three others besides with an address: `sample.of_stack` with one of its
    /// own stack, `sample.of_written` with the same, which does not say that it only reads there, and
    /// `sample.of_state` with that of the variable. The first is called by way of `sample.on`.
    hands: bool = false,
    /// Whether each instruction of the eight says where in the source it is, and each body besides what a
    /// variable of the source is.
    lines: bool = false,
    /// Whether each of them has the code of another function in it, that chooses and gives a number. With `lines` that has
    /// a block of its own, which comes before those of the choice, and the number is what comes from there, as the
    /// compiler writes it (plain_body.zig); and a constant is given in the same way.
    has_others: bool = false,
    /// What the file says of its source.
    source: []const u8 = "sample",
    /// Which machine the file is for: it says that of itself.
    target: *const std.Target = &builtin.target,

    pub fn text(self: Sample, arena: Allocator) ![]const u8 {
        var b: Builder = try .init(.{ .allocator = arena, .name = self.source, .target = self.target, .strip = !self.lines });
        const kind = try b.fnType(.i32, &.{.i32}, .normal);
        const file = if (self.lines) try b.debugFile(try b.metadataString("sample.zig"), try b.metadataString("/src")) else undefined;
        const unit = if (self.lines) try b.debugCompileUnit(file, try b.metadataString("zig"), null, try b.metadataTuple(&.{}), .{ .optimized = false }) else undefined;
        var functions: [8]Builder.Function.Index = undefined;
        for (&functions, 0..) |*f, i| {
            f.* = try b.addFunction(kind, switch (i) {
                3, 4 => try b.strtabStringFmt("sample.{s}", .{self.ends[i - 3]}),
                6, 7 => try b.strtabStringFmt("sample__struct_7.f__func_{d}", .{self.numbers[i - 6]}),
                else => try b.strtabStringFmt("sample{d}.f", .{i}),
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
        var known: [2]Builder.Variable.Index = undefined;
        if (self.known) |value| {
            var numbers: [2000]Builder.Constant = undefined;
            for (&numbers, 0..) |*n, i| n.* = try b.intConst(.i32, 100_003 * i);
            const table = try b.arrayType(numbers.len, .i32);
            for (&known, [_]Builder.Type{ .i32, table }, [_]Builder.Constant{ try b.intConst(.i32, value), try b.arrayConst(table, &numbers) }, [_][]const u8{ "sample.known", "sample.table" }) |*variable, of, is, name| {
                variable.* = try b.addVariable(try b.strtabString(name), of, .default);
                try variable.setInitializer(is, &b);
                variable.ptrConst(&b).global.setLinkage(.private, &b);
                variable.setMutability(.constant, &b);
                variable.ptrConst(&b).global.setUnnamedAddr(.unnamed_addr, &b);
            }
        }
        const takes_address = try b.fnType(.i32, &.{.ptr}, .normal);
        var takers: [4]Builder.Function.Index = undefined;
        if (self.hands) for (&takers, [_][]const u8{ "sample.of_stack", "sample.on", "sample.of_written", "sample.of_state" }, 0..) |*f, name, i| {
            f.* = try b.addFunction(takes_address, try b.strtabString(name), .default);
            f.setLinkage(.internal, &b);
            var only_reads = [_]Builder.Attribute.Index{try b.attr(.readonly)};
            if (i != 2) f.setAttributes(try b.fnAttrs(&.{ .none, .none, try b.attrs(&only_reads) }), &b);
        };
        for (functions, 0..) |f, i| {
            var wip: Builder.WipFunction = try .init(&b, .{ .function = f, .strip = !self.lines });
            defer wip.deinit();
            wip.cursor = .{ .block = try wip.block(0, "Start") };
            var value = wip.arg(0);
            const subprogram = if (self.lines) try b.debugSubprogram(file, try b.metadataString("f"), try b.metadataString("sample.f"), 1, 1, try b.debugSubroutineType(try b.metadataTuple(&.{})), .{ .di_flags = .{}, .sp_flags = .{ .Definition = true } }, unit) else undefined;
            if (self.lines) {
                f.setSubprogram(subprogram, &b);
                wip.debug_location = .{ .location = .{ .line = 2, .column = 3, .scope = subprogram.toOptional(), .inlined_at = .none } };
                const local = (try b.debugLocalVar(try b.metadataString("value"), file, subprogram, 2, try b.debugSignedType(try b.metadataString("i32"), 32))).toValue();
                for (0..9) |_| _ = try wip.callIntrinsic(.normal, .none, .@"dbg.value", &.{}, &.{ (try wip.debugValue(value)).toValue(), local, (try b.debugExpression(&.{})).toValue() }, "");
            }
            const callee = if (i == 5) elsewhere else functions[self.calls[i]];
            value = try wip.call(.normal, .default, .none, kind, callee.toValue(&b), &.{value}, "");
            if (i == 2 and self.more) {
                const wide = try b.fnType(.i128, &.{.i128}, .normal);
                const another = try b.addFunction(wide, try b.strtabString("another"), .default);
                const back = try wip.call(.normal, .default, .none, wide, another.toValue(&b), &.{try b.intValue(.i128, 77)}, "");
                value = try wip.bin(.xor, value, try wip.cast(.trunc, back, .i32, ""), "");
            }
            if (i == 2 and self.types > 0) {
                const taker = try b.fnType(.void, &.{.ptr}, .normal);
                const takes = try b.addFunction(taker, try b.strtabString("takes"), .default);
                for (0..self.types) |n| {
                    const place = try wip.alloca(.normal, try b.arrayType(1000 + n, .i8), .none, .default, .default, "");
                    var of_place = [_]Builder.Attribute.Index{try b.attr(.{ .dereferenceable = @intCast(1000 + n) })};
                    _ = try wip.call(.normal, .default, try b.fnAttrs(&.{ .none, .none, try b.attrs(&of_place) }), taker, takes.toValue(&b), &.{place}, "");
                }
            }
            if (i == 2 and self.hands) {
                const place = try wip.alloca(.normal, try b.arrayType(2, .i32), .none, .default, .default, "");
                const second = try wip.gep(.inbounds, .i32, place, &.{try b.intValue(.i64, 1)}, "");
                _ = try wip.store(.normal, value, second, .default);
                for (takers[1..], [_]Builder.Value{ second, second, state.toValue(&b) }) |f_of, address| value = try wip.bin(.xor, value, try wip.call(.normal, .default, .none, takes_address, f_of.toValue(&b), &.{address}, ""), "");
            }
            if (self.known != null) for (known) |variable| {
                value = try wip.bin(.add, value, try wip.load(.normal, .i32, variable.toValue(&b), .default, ""), "");
            };
            // By a place in it, as the compiler writes that of a member.
            if (i == @as(usize, if (self.alone) 4 else 1) and self.writes) _ = try wip.store(.normal, value, (try b.gepConst(.normal, .i32, state.toConst(&b), null, &.{try b.intConst(.i64, 0)})).toValue(), .default);
            if (i == 2 and !self.alone) value = try wip.bin(.add, value, try wip.load(.normal, .i32, (try b.gepConst(.inbounds, .i32, state.toConst(&b), null, &.{try b.intConst(.i64, 0)})).toValue(), .default, ""), "");
            // A body of its own size for each.
            for (0..1 + i * 3) |line| {
                if (self.lines) wip.debug_location.location.line = @intCast(100 * line + 3);
                value = try wip.bin(.add, value, try wip.load(.normal, .i32, (if (if (self.alone) i == 4 else i % 2 == 0) state else constant).toValue(&b), .default, ""), "");
            }
            if (self.has_others) for (0..2) |_| {
                const after = if (self.lines) try wip.block(1, "Copied") else undefined;
                const begins = wip.cursor.block;
                const more = try wip.block(1, "More");
                const both = try wip.block(2, "Both");
                _ = try wip.brCond(try wip.icmp(.slt, value, try b.intValue(.i32, 77), ""), more, both, .none);
                wip.cursor = .{ .block = more };
                const twice = try wip.bin(.add, value, value, "");
                _ = try wip.br(both);
                wip.cursor = .{ .block = both };
                const one_of = try wip.phi(.i32, "");
                one_of.finish(&.{ value, twice }, &.{ begins, more }, &wip);
                var gives = one_of.toValue();
                var seven = try b.intValue(.i32, 7);
                if (self.lines) {
                    _ = try wip.br(after);
                    wip.cursor = .{ .block = after };
                    const given = try wip.phi(.i32, "");
                    given.finish(&.{gives}, &.{both}, &wip);
                    const constantly = try wip.phi(.i32, "");
                    constantly.finish(&.{seven}, &.{both}, &wip);
                    gives = given.toValue();
                    seven = constantly.toValue();
                }
                value = try wip.bin(.xor, gives, try wip.load(.normal, .i32, state.toValue(&b), .default, ""), "");
                value = try wip.bin(.mul, value, seven, "");
            };
            const other = try wip.block(1, "Done");
            _ = try wip.br(other);
            wip.cursor = .{ .block = other };
            _ = try wip.ret(value);
            try wip.finish();
        }
        if (self.hands) for (takers, 0..) |f, i| {
            var wip: Builder.WipFunction = try .init(&b, .{ .function = f, .strip = true });
            defer wip.deinit();
            wip.cursor = .{ .block = try wip.block(0, "") };
            var value = if (i == 1) try wip.call(.normal, .default, .none, takes_address, takers[0].toValue(&b), &.{wip.arg(0)}, "") else try wip.load(.normal, .i32, wip.arg(0), .default, "");
            for (0..30 + i) |_| value = try wip.bin(.add, value, value, "");
            _ = try wip.ret(value);
            try wip.finish();
        };
        const jump = try b.addVariable(try b.strtabString("sample.jump"), .ptr, .default);
        try jump.setInitializer(try b.blockAddrConst(functions[6], @fromBackingInt(1)), &b);
        _ = try b.addAlias(try b.strtabString("second@name"), kind, .default, functions[self.second_name_of].toConst(&b));
        return bytesOf(&b, arena);
    }
};

pub fn bytesOf(b: *Builder, arena: Allocator) ![]const u8 {
    return std.mem.sliceAsBytes(try b.toBitcode(arena, .{ .name = "test", .version = .{ .major = 0, .minor = 17, .patch = 1 } }));
}

/// The machines that a release is made for. What the compiler writes says which one it is for, so the same bit of two of their files is of
/// something else (GitHub #2550).
pub const machines = [_][]const u8{ "x86_64-linux", "aarch64-linux", "aarch64-macos", "x86_64-macos" };

pub fn machine(name: []const u8) !std.Target {
    return std.zig.system.resolveTargetQuery(testing.io, try .parse(.{ .arch_os_abi = name }));
}

/// A file with nearly every kind of record that Zig writes for a program of Crane's: two
/// functions that use them, with debug information.
pub fn everything(arena: Allocator) ![]const u8 {
    return everythingFor(arena, &builtin.target);
}

/// The same for another machine.
pub fn everythingFor(arena: Allocator, target: *const std.Target) ![]const u8 {
    var b: Builder = try .init(.{ .allocator = arena, .name = "everything", .target = target, .strip = false });
    var assembly: std.Io.Writer.Allocating = .init(arena);
    try assembly.writer.writeAll(".globl nothing_of_ours\n");
    try b.finishModuleAsm(&assembly);

    const named = try b.opaqueType(try b.string("everything.Named"));
    const pair = try b.structType(.normal, &.{ .i32, .ptr });
    const three = try b.arrayType(3, .ptr);
    b.namedTypeSetBody(named, try b.structType(.@"packed", &.{ .i8, three, pair }));
    const lanes = try b.vectorType(.normal, 4, .i32);
    const unary = try b.fnType(.i32, &.{ .i32, .ptr }, .normal);
    const nothing_back = try b.fnType(.void, &.{}, .normal);
    const many = try b.fnType(.i32, &.{.ptr}, .vararg);

    var of_function = [_]Builder.Attribute.Index{ try b.attr(.nounwind), try b.attr(.{ .string = .{ .kind = try b.string("target-cpu"), .value = try b.string("generic") } }), try b.attr(.{ .string = .{ .kind = try b.string("probe"), .value = .none } }) };
    var of_place = [_]Builder.Attribute.Index{ try b.attr(.{ .@"align" = .wrap(.fromByteUnits(16)) }), try b.attr(.nonnull), try b.attr(.{ .elementtype = named }) };
    const attributes = try b.fnAttrs(&.{ try b.attrs(&of_function), .none, .none, try b.attrs(&of_place) });
    var functions: [2]Builder.Function.Index = undefined;
    for (&functions, [_][]const u8{ "first", "everything.second__func_77" }) |*f, name| {
        f.* = try b.addFunction(unary, try b.strtabString(name), .default);
        f.setAttributes(attributes, &b);
    }
    functions[0].setLinkage(.linkonce_odr, &b);
    functions[1].setLinkage(.internal, &b);
    const clean = try b.addFunction(nothing_back, try b.strtabString("clean"), .default);
    const print = try b.addFunction(many, try b.strtabString("print"), .default);

    // Values in values: a text, a table with addresses in it, a structure, a difference.
    const words = try b.addVariable(.empty, try b.arrayType(6, .i8), .default);
    try words.setInitializer(try b.stringConst(try b.string("words\x00")), &b);
    words.setMutability(.constant, &b);
    words.ptrConst(&b).global.setLinkage(.private, &b);
    words.ptrConst(&b).global.setUnnamedAddr(.unnamed_addr, &b);
    const table = try b.addVariable(try b.strtabString("__anon_812"), three, .default);
    try table.setInitializer(try b.arrayConst(three, &.{ functions[0].toConst(&b), try b.gepConst(.inbounds, .i8, words.toConst(&b), null, &.{try b.intConst(.i64, 2)}), try b.nullConst(.ptr) }), &b);
    table.setMutability(.constant, &b);
    table.ptrConst(&b).global.setLinkage(.internal, &b);
    table.setSection(try b.string(if (target.ofmt == .macho) "__DATA,__kept" else ".kept"), &b);
    const all = try b.addVariable(try b.strtabString("everything.all"), named, .default);
    try all.setInitializer(try b.structConst(named, &.{ try b.intConst(.i8, 3), try b.zeroInitConst(three), try b.structConst(pair, &.{ try b.undefConst(.i32), table.toConst(&b) }) }), &b);
    all.ptrConst(&b).global.setLinkage(.internal, &b);
    const number = try b.addVariable(try b.strtabString("everything.number"), .i64, .default);
    try number.setInitializer(try b.binConst(.sub, try b.castConst(.ptrtoint, table.toConst(&b), .i64), try b.castConst(.ptrtoint, all.toConst(&b), .i64)), &b);
    const of_thread = try b.addVariable(try b.strtabString("everything.of_thread"), .i128, .default);
    try of_thread.setInitializer(try b.intConst(.i128, 1 << 90), &b);
    of_thread.setThreadLocal(.generaldynamic, &b);

    // What the program does not use: one that the unit lists, and one whose address a
    // debugger is told.
    const left, const told = both: {
        var made: [2]Builder.Variable.Index = undefined;
        for (&made, [_][]const u8{ "everything.left", "everything.told" }) |*variable, name| {
            variable.* = try b.addVariable(try b.strtabString(name), .i32, .default);
            try variable.setInitializer(try b.intConst(.i32, 11), &b);
            variable.ptrConst(&b).global.setLinkage(.internal, &b);
        }
        break :both made;
    };

    // Second names, which the other part must declare as what they are names of.
    const first_again = try b.addAlias(try b.strtabString("first_again"), unary, .default, functions[0].toConst(&b));
    const number_again = try b.addAlias(try b.strtabString("number_again"), .i64, .default, number.toConst(&b));

    const file = try b.debugFile(try b.metadataString("everything.zig"), try b.metadataString("/src"));
    const int = try b.debugSignedType(try b.metadataString("i32"), 32);
    const variables = try b.debugForwardReference();
    const unit = try b.debugCompileUnit(file, try b.metadataString("zig"), null, variables, .{ .optimized = false });
    const expression = try b.debugExpression(&.{});
    const described = try b.debugGlobalVarExpression(try b.debugGlobalVar(try b.metadataString("all"), try b.metadataString("everything.all"), file, file, 3, int, all, .{ .local = true }), expression);
    all.setGlobalVariableExpression(described, &b);
    const unused = try b.debugGlobalVarExpression(try b.debugGlobalVar(try b.metadataString("left"), try b.metadataString("everything.left"), file, file, 4, int, left, .{ .local = true }), expression);
    left.setGlobalVariableExpression(unused, &b);
    b.resolveDebugForwardReference(variables, try b.metadataTuple(&.{ described, unused }));
    try b.addNamedMetadata(try b.string("llvm.dbg.cu"), &.{unit});
    const version = try b.metadataTuple(&.{ try b.metadataConstant(try b.intConst(.i32, 2)), (try b.metadataString("Debug Info Version")).toMetadata(), try b.metadataConstant(try b.intConst(.i32, 3)) });
    try b.addNamedMetadata(try b.string("llvm.module.flags"), &.{version});

    // One that was copied into another one, and with that into both. Of that other one no line is left.
    const between = try b.debugSubprogram(file, try b.metadataString("between"), try b.metadataString("everything.between"), 95, 95, try b.debugSubroutineType(try b.metadataTuple(&.{int})), .{ .di_flags = .{}, .sp_flags = .{ .Definition = true } }, unit);
    const copied = try b.debugSubprogram(file, try b.metadataString("copied"), try b.metadataString("everything.copied"), 90, 90, try b.debugSubroutineType(try b.metadataTuple(&.{int})), .{ .di_flags = .{}, .sp_flags = .{ .Definition = true } }, unit);
    for (functions, 0..) |f, i| {
        const line: u32 = @intCast(10 * i + 1);
        const subprogram = try b.debugSubprogram(file, try b.metadataString(if (i == 0) "first" else "second__func_77"), try b.metadataString(if (i == 0) "first" else "everything.second__func_77"), line, line, try b.debugSubroutineType(try b.metadataTuple(&.{ int, int })), .{ .di_flags = .{ .StaticMember = true }, .sp_flags = .{ .Definition = true } }, unit);
        f.setSubprogram(subprogram, &b);
        var wip: Builder.WipFunction = try .init(&b, .{ .function = f, .strip = false });
        defer wip.deinit();
        const start = try wip.block(0, "Start");
        const round = try wip.block(2, "Round");
        const again = try wip.block(1, "Again");
        const cold = try wip.block(1, "Cold");
        const done = try wip.block(2, "Done");
        const ten = try b.intValue(.i32, 10);

        wip.cursor = .{ .block = start };
        wip.debug_location = .{ .location = .{ .line = line + 1, .column = 3, .scope = subprogram.toOptional(), .inlined_at = .none } };
        const place = try wip.alloca(.normal, named, .none, .fromByteUnits(16), .default, "");
        const local = (try b.debugLocalVar(try b.metadataString("place"), file, subprogram, line + 1, int)).toValue();
        for ([_]Builder.Value{ place, wip.arg(0), try b.intValue(.i32, 41 + i), told.toValue(&b) }, [_]Builder.Intrinsic{ .@"dbg.declare", .@"dbg.value", .@"dbg.value", .@"dbg.value" }) |value, of| {
            _ = try wip.callIntrinsic(.normal, .none, of, &.{}, &.{ (try wip.debugValue(value)).toValue(), local, expression.toValue() }, "");
        }
        _ = try wip.store(.normal, try b.structValue(pair, &.{ try b.intConst(.i32, 5), all.toConst(&b) }), try wip.gepStruct(named, place, 2, ""), .fromByteUnits(1));
        _ = try wip.callIntrinsicAssumeCold();
        _ = try wip.br(round);

        wip.cursor = .{ .block = round };
        const so_far = try wip.phi(.i32, "");
        const more = try wip.bin(.@"add nuw", so_far.toValue(), ten, "");
        so_far.finish(&.{ wip.arg(0), more }, &.{ start, again }, &wip);
        const read = try wip.loadAtomic(.normal, .i64, if (i == 0) number.toValue(&b) else number_again.toValue(&b), .system, .acquire, .fromByteUnits(8), "");
        const exchanged = try wip.cmpxchg(.strong, .normal, number.toValue(&b), read, try b.intValue(.i64, 6), .system, .seq_cst, .monotonic, .fromByteUnits(8), "");
        _ = try wip.atomicrmw(.normal, .add, number.toValue(&b), read, .singlethread, .monotonic, .fromByteUnits(8), "");
        _ = try wip.storeAtomic(.normal, read, number.toValue(&b), .system, .release, .fromByteUnits(8));
        _ = try wip.fence(.system, .seq_cst);
        const filled = try wip.insertElement(try b.poisonValue(lanes), try wip.cast(.trunc, read, .i32, ""), ten, "");
        const mask = try b.vectorValue(lanes, &.{ try b.intConst(.i32, 0), try b.intConst(.i32, 5), try b.intConst(.i32, 1), try b.intConst(.i32, 1) });
        const lane = try wip.extractElement(try wip.shuffleVector(filled, try b.splatValue(lanes, try b.intConst(.i32, 4)), mask, ""), ten, "");
        const chosen = try wip.select(.normal, try wip.extractValue(exchanged, &.{1}, ""), lane, more, "");
        var choice = try wip.@"switch"(chosen, cold, 2, .none);
        try choice.addCase(try b.intConst(.i32, 77), again, &wip);
        try choice.addCase(try b.intConst(.i32, 78), done, &wip);
        choice.finish(&wip);

        wip.cursor = .{ .block = again };
        const half = try wip.bin(.@"fmul fast", try wip.cast(.sitofp, chosen, .double, ""), try b.doubleValue(0.5), "");
        _ = try wip.brCond(try wip.fcmp(.normal, .olt, try wip.un(.fneg, half, ""), try b.doubleValue(1.5), ""), round, done, .then_likely);

        wip.cursor = .{ .block = cold };
        // In a block of the function.
        const inner = try b.debugLexicalBlock(try b.debugLexicalBlock(subprogram, file, line + 5, 7), file, line + 6, 9);
        wip.debug_location = .{ .location = .{ .line = line + 6, .column = 11, .scope = inner.toOptional(), .inlined_at = .none } };
        _ = try wip.callIntrinsic(.normal, .none, .@"dbg.value", &.{}, &.{ (try wip.debugValue(try b.intValue(.i32, 43))).toValue(), local, expression.toValue() }, "");
        _ = try wip.call(.normal, .default, .none, nothing_back, clean.toValue(&b), &.{}, "");
        _ = try wip.@"unreachable"();

        wip.cursor = .{ .block = done };
        const last = try wip.phi(.i32, "");
        last.finish(&.{ chosen, lane }, &.{ round, again }, &wip);
        wip.debug_location = .{ .location = .{ .line = 91, .column = 5, .scope = copied.toOptional(), .inlined_at = (try b.debugLocation(96, 3, between, try b.debugLocation(line + 7, 13, inner, null))).toOptional() } };
        const both = try wip.insertValue(try b.poisonValue(pair), last.toValue(), &.{0}, "");
        _ = try wip.callAsm(.none, nothing_back, .{ .sideeffect = true }, try b.string("nop"), try b.string("~{memory}"), &.{}, "");
        const printed = try wip.call(.fast, .default, attributes, many, print.toValue(&b), &.{ words.toValue(&b), try wip.extractValue(both, &.{0}, ""), of_thread.toValue(&b) }, "");
        _ = try wip.ret(try wip.call(.normal, .default, attributes, unary, if (i == 0) functions[1].toValue(&b) else first_again.toValue(&b), &.{ printed, table.toValue(&b) }, ""));
        try wip.finish();
    }
    return bytesOf(&b, arena);
}

fn expectParts(text: []const u8, made: split.Parts) !void {
    try testing.expectEqual(@as(?check.Fault, null), try check.check(testing.allocator, text, made.names, made.alike, made.parts));
}

test "the reader of records reads what the one of Zig's own library does" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try everything(arena);
    for ([_][]const u8{ text, (try split.split(arena, text, 2)).parts[1].text, try (Sample{}).text(arena) }) |of| {
        var stream: std.Io.Reader = .fixed(of);
        var theirs: std.zig.llvm.BitcodeReader = .init(testing.allocator, .{ .reader = &stream });
        defer theirs.deinit();
        try theirs.checkMagic(split.magic);
        var ours: check.Items = .init(arena, try bitstream.padded(arena, of));
        var numbers: usize = 0;
        while (try theirs.next()) |item| {
            var other = (try ours.next()).?;
            // That one takes the abbreviations for other blocks for itself.
            while (other == .block and other.block.id == split.block.abbreviations) {
                try ours.learnGiven(other.block);
                other = (try ours.next()).?;
            }
            switch (item) {
                .start_block => |block| {
                    try testing.expectEqual(block.id, other.block.id);
                    try ours.enter(other.block);
                },
                .end_block => try testing.expect(other == .end),
                .record => |record| {
                    try testing.expectEqual(record.id, other.record.code);
                    // It writes the letters of a name of six bits each as letters.
                    for (record.operands, other.record.values) |theirs_is, *is| {
                        if (theirs_is == is.*) continue;
                        try testing.expect(is.* < 64);
                        is.* = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._"[@intCast(is.*)];
                    }
                    try testing.expectEqualSlices(u64, record.operands, other.record.values);
                    try testing.expectEqualSlices(u8, record.blob, other.record.blob);
                    numbers += record.operands.len;
                },
            }
        }
        try testing.expect(try ours.next() == null);
        try testing.expect(numbers > 500);
    }
}

test "each part has its share of the bodies and what they need, and the parts together are the file" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try (Sample{}).text(arena);
    for ([_]u32{ 1, 2, 3, 8, 20 }) |count| {
        const made = try split.split(arena, text, count);
        try expectParts(text, made);
        // Seven functions and one variable were private.
        try testing.expectEqual(split.Counts{ .functions = 8, .variables = 2, .aliases = 1, .made_visible = 8, .copied = made.counts.copied }, made.counts);
        // To a linker of ELF files a name ends at `@@`: these two would be one. The name of what
        // others know stays.
        for ([_][]const u8{ "sample.with ##iterator", "second@name" }) |name| {
            var found: usize = 0;
            for (made.parts) |part| found += @intFromBool(std.mem.indexOf(u8, part.text, name) != null);
            try testing.expect(found > 0);
        }
        for (made.parts) |part| {
            try testing.expectEqual(@as(usize, 0), part.text.len % 4);
            for ([_][]const u8{ "with @@", "__func_21207", "__func_21311" }) |name| try testing.expect(std.mem.indexOf(u8, part.text, name) == null);
        }
    }
    // The tables are in the order in which one part of everything needs them, so a second
    // time it is the same.
    const one = try split.split(arena, text, 1);
    const again = try split.split(arena, one.parts[0].text, 1);
    try testing.expectEqualSlices(u8, one.parts[0].text, again.parts[0].text);
    try testing.expectEqual(@as(usize, 0), again.counts.made_visible);
}

test "what LLVM copies into its callers is in each part that names it, with its body and with what that names" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try (Sample{}).text(arena);
    // The first function calls the second, that the third, and that a fourth, which is none of these.
    const functions = [_]Declared{
        .{ .file = &.{ "src", "sample1" }, .inside = &.{}, .name = "f" },
        .{ .file = &.{ "src", "sample2" }, .inside = &.{}, .name = "f" },
    };
    const plain = try split.split(arena, text, 8);
    const made = try split.splitToCopy(arena, text, 8, &functions);
    try testing.expectEqual(@as(?check.Fault, null), try faultOf(text, made, made.to_copy));
    // The parts of the first function and of the second have one of them or both beside their own.
    var guests: usize = 0;
    for (made.parts, plain.parts) |part, before| {
        const more = try bodiesOf(part.text) - try bodiesOf(before.text);
        guests += more;
        if (more == 0) try testing.expectEqualSlices(u8, before.text, part.text);
    }
    try testing.expect(guests >= 2 and guests == made.counts.guests);
    var without = made.counts;
    without.guests = 0;
    without.copied = plain.counts.copied;
    try testing.expectEqual(plain.counts, without);
    // LLVM's list for each has those that it has a body of, by their names in it.
    var splitter: split.Splitter = try .init(arena, try bitstream.padded(arena, text), 8, .{ .functions = &functions });
    var lines: usize = 0;
    for (made.parts, 0..) |part, number| {
        const again = try splitter.part(@intCast(number));
        var list: std.Io.Writer.Allocating = .init(arena);
        try splitter.writeToCopy(&list.writer);
        for ([_][]const u8{ "sample1.f", "sample2.f" }) |name| {
            const line = try std.fmt.allocPrint(arena, "{s},alwaysinline\n", .{name});
            try testing.expectEqual(std.mem.indexOf(u8, part.text, name) != null, std.mem.indexOf(u8, list.written(), line) != null);
        }
        lines += std.mem.countScalar(u8, list.written(), '\n');
        try testing.expectEqualSlices(u8, part.text, again.text);
    }
    try testing.expectEqual(2 + guests, lines);

    // Who does not know of them finds more definitions than one, and who expects them finds none.
    try testing.expect(try faultOf(text, made, &.{}) != null);
    try testing.expectEqualStrings("one that is to be copied is there without its body or its value", (try faultOf(text, plain, made.to_copy)).?.what);
    // Another function's body in the place of one is another body.
    const other = [_]Declared{ functions[0], .{ .file = &.{ "src", "sample3" }, .inside = &.{}, .name = "f" } };
    try testing.expect(try faultOf(text, try split.splitToCopy(arena, text, 8, &other), made.to_copy) != null);
}

/// What a file says of its variable `name`: how it is linked, and whether its value is there. Null
/// when it does not name it.
pub fn variableOf(arena: Allocator, text: []const u8, name: []const u8) !?struct { linkage: u64, has_value: bool, is_constant: bool } {
    var stream: std.Io.Reader = .fixed(try arena.dupe(u8, text));
    var reader: std.zig.llvm.BitcodeReader = .init(arena, .{ .reader = &stream });
    try reader.checkMagic(split.magic);
    var variables: std.ArrayList([]const u64) = .empty;
    var names: []const u8 = "";
    while (try reader.next()) |item| switch (item) {
        .start_block => |b| if (b.id != split.block.module and b.id != split.block.names) try reader.skipBlock(b),
        .end_block => {},
        .record => |r| if (r.blob.len > 0) {
            names = try arena.dupe(u8, r.blob);
        } else if (r.id == split.module_code.variable) try variables.append(arena, try arena.dupe(u64, r.operands)),
    };
    for (variables.items) |v| if (std.mem.eql(u8, names[@intCast(v[0])..][0..@intCast(v[1])], name))
        return .{ .linkage = v[split.variable_field.linkage], .has_value = v[split.variable_field.value] != 0, .is_constant = v[split.variable_field.constant] & 1 == 1 };
    return null;
}

test "a part has the value of a small constant that another one defines, and of a large one the name alone" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try (Sample{ .known = 1_234_567, .writes = true }).text(arena);
    const padded = try bitstream.padded(arena, text);
    const names = [_][]const u8{ "sample.known", "sample.table" };
    var parts: [4][]const u8 = undefined;
    for ([_]usize{ 64, 0 }) |words| {
        var splitter: split.Splitter = try .init(arena, padded, parts.len, .{ .constants = words });
        var checker: check.Checker = .init(testing.allocator, padded, try splitter.namesOfAll(), splitter.alike);
        defer checker.deinit();
        checker.to_copy = splitter.lent;
        var defines: [names.len]usize = @splat(0);
        var borrows: [names.len]usize = @splat(0);
        var only_names: [names.len]usize = @splat(0);
        for (0..parts.len) |number| {
            const part = try splitter.part(@intCast(number));
            try testing.expectEqual(@as(?check.Fault, null), try checker.next(part));
            if (words > 0) parts[number] = try arena.dupe(u8, part.text);
            for (names, 0..) |name, i| {
                const is = try variableOf(arena, part.text, name) orelse continue;
                (if (!is.has_value) &only_names[i] else if (is.linkage == split.linkage.available_externally) &borrows[i] else &defines[i]).* += 1;
            }
        }
        try testing.expectEqual(@as(?check.Fault, null), checker.end());
        // Each is defined once, and one part or more has it from there.
        try testing.expectEqual([_]usize{ 1, 1 }, defines);
        try testing.expect(only_names[1] > 0 and borrows[1] == 0);
        try testing.expectEqual(if (words > 0) only_names[1] else 0, borrows[0]);
        try testing.expectEqual(borrows[0], splitter.counts.guest_values);
    }
    // Another value is another part for each that has it.
    const changed = try bitstream.padded(arena, try (Sample{ .known = 7_654_321, .writes = true }).text(arena));
    var splitter: split.Splitter = try .init(arena, changed, parts.len, .{ .constants = 64 });
    for (parts, 0..) |part, number|
        try testing.expectEqual(try variableOf(arena, part, names[0]) == null, std.mem.eql(u8, part, (try splitter.part(@intCast(number))).text));
}

test "a variable that nothing writes is a constant in every part, and one that a function writes is not" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_]bool{ false, true }) |writes| {
        const text = try bitstream.padded(arena, try (Sample{ .state_linkage = .internal, .writes = writes }).text(arena));
        var splitter: split.Splitter = try .init(arena, text, 4, .{ .constants = 64 });
        // The second time around the splitter has it wrong.
        for ([_]bool{ false, true }) |is_wrong| {
            if (is_wrong) for (splitter.named.items, 0..) |*n, value| if (std.mem.eql(u8, splitter.nameOf(value), "sample.state")) {
                n.unwritten = true;
            };
            var checker: check.Checker = .init(testing.allocator, text, try splitter.namesOfAll(), splitter.alike);
            defer checker.deinit();
            checker.to_copy = splitter.lent;
            var constants: usize = 0;
            var found: usize = 0;
            for (0..4) |number| {
                const part = try splitter.part(@intCast(number));
                try testing.expectEqual(@as(?check.Fault, null), try checker.next(part));
                const is = try variableOf(arena, part.text, "sample.state") orelse continue;
                found += 1;
                constants += @intFromBool(is.is_constant);
                // Its value is there with it, or LLVM could do nothing with that.
                if (!writes) try testing.expect(is.has_value);
            }
            try testing.expect(found > 1);
            try testing.expectEqual(if (writes and !is_wrong) 0 else found, constants);
            const fault = checker.end();
            if (writes and is_wrong) try testing.expectEqualStrings("a variable that something may write is a constant", fault.?.what) else try testing.expectEqual(null, fault);
        }
    }
}

/// How many bodies a file has.
fn bodiesOf(text: []const u8) !usize {
    var stream: std.Io.Reader = .fixed(text);
    var reader: std.zig.llvm.BitcodeReader = .init(testing.allocator, .{ .reader = &stream });
    defer reader.deinit();
    try reader.checkMagic(split.magic);
    var bodies: usize = 0;
    while (try reader.next()) |item| if (item == .start_block and item.start_block.id != split.block.module) {
        bodies += @intFromBool(item.start_block.id == split.block.function);
        try reader.skipBlock(item.start_block);
    };
    return bodies;
}

/// The first fault of `made` as the parts of `text`, for one who is told that the functions of
/// `to_copy` are copied.
fn faultOf(text: []const u8, made: split.Parts, to_copy: []const bool) !?check.Fault {
    const padded = try bitstream.padded(testing.allocator, text);
    defer testing.allocator.free(padded);
    var checker: check.Checker = .init(testing.allocator, padded, made.names, made.alike);
    defer checker.deinit();
    checker.to_copy = to_copy;
    for (made.parts) |part| if (try checker.next(part)) |fault| return fault;
    return checker.end();
}

test "a file with every kind of record is its parts" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try everything(arena);
    var all: check.Part = undefined;
    for ([_]u32{ 1, 2, 3 }) |count| {
        const made = try split.split(arena, text, count);
        try expectParts(text, made);
        // The assembly is in the program once.
        for (made.parts, 0..) |part, i| try testing.expectEqual(@as(usize, @intFromBool(i == 0)), try recordsOf(part.text, split.module_code.assembly));
        // The debug information has the name that the function has.
        const new_name = for (made.names) |name| {
            if (std.mem.startsWith(u8, name, "everything.second__func_")) break name;
        } else return error.NoName;
        var said: usize = 0;
        for (made.parts) |part| said += std.mem.count(u8, part.text, new_name);
        try testing.expect(said >= 2 and !std.mem.endsWith(u8, new_name, "_77"));
        // Each part has the metadata of its own functions and variables.
        if (count == 1) all = made.parts[0] else for (made.parts) |part| try testing.expect(part.texts.len < all.texts.len and part.metadata.len < all.metadata.len);
    }
}

test "what one function needs is in its own part" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const before = try split.split(arena, try (Sample{}).text(arena), 4);
    const text = try (Sample{ .more = true }).text(arena);
    const after = try split.split(arena, text, 4);
    try expectParts(text, after);
    // One part has a type, a constant and a function more, and the others are as they were.
    var changed: usize = 0;
    for (before.parts, after.parts) |was, is| if (!std.mem.eql(u8, was.text, is.text)) {
        changed += 1;
        try testing.expect(is.types.len > was.types.len and is.constants.len > was.constants.len and is.globals.len == was.globals.len + 1);
    };
    try testing.expectEqual(@as(usize, 1), changed);
}

test "the parts one after the other in the same memory are the same parts" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try (Sample{}).text(arena);
    const all = try split.split(arena, text, 3);
    const padded = try bitstream.padded(arena, text);
    var splitter: split.Splitter = try .init(arena, padded, 3, .{});
    splitter.out.gpa = testing.allocator;
    defer splitter.out.bytes.deinit(testing.allocator);
    var checker: check.Checker = .init(testing.allocator, padded, try splitter.namesOfAll(), splitter.alike);
    defer checker.deinit();
    for (all.parts, 0..) |part, number| {
        const again = try splitter.part(@intCast(number));
        try testing.expectEqualSlices(u8, part.text, again.text);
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
    for (made.parts, again.parts) |part, same| try testing.expectEqualSlices(u8, part.text, same.text);
    try expectParts(later, made);
}

test "a part says neither how much else its file has nor what the file is called" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // The compiler writes the number of a type with 9 bits in the one, with 11 in the other,
    // and that of a list of attributes as well.
    const text = try (Sample{ .types = 300 }).text(arena);
    const other = try (Sample{ .types = 1100, .source = "another" }).text(arena);
    const made = try split.split(arena, text, 8);
    const again = try split.split(arena, other, 8);
    try expectParts(text, made);
    try expectParts(other, again);
    var same: usize = 0;
    for (made.parts, again.parts) |a, b| same += @intFromBool(std.mem.eql(u8, a.text, b.text));
    try testing.expectEqual(@as(usize, 7), same);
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
    for ([_]u32{ split.module_code.triple, split.module_code.data_layout }) |code| try testing.expectEqual(@as(usize, 1), try recordsOf(nothing, code));
}

/// How many records of `code` the module of `text` has.
fn recordsOf(text: []const u8, code: u32) !usize {
    var stream: std.Io.Reader = .fixed(text);
    var reader: std.zig.llvm.BitcodeReader = .init(testing.allocator, .{ .reader = &stream });
    defer reader.deinit();
    try reader.checkMagic(split.magic);
    var found: usize = 0;
    while (try reader.next()) |item| switch (item) {
        .start_block => |entered| if (entered.id != split.block.module) try reader.skipBlock(entered),
        .record => |record| found += @intFromBool(record.id == code),
        .end_block => {},
    };
    return found;
}

test "a body that is lost, or there twice, or another function's, or that calls another function is found" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try (Sample{}).text(arena);
    const made = try split.split(arena, text, 3);
    const parts = made.parts;
    try expectFault("a body is in no part", text, made, &.{ parts[0], parts[1] });
    try expectFault("a body is in two parts", text, made, &.{ parts[0], parts[1], parts[2], parts[1] });
    var short = parts[2];
    short.text = short.text[0..4];
    try expectFault("it ends before the file", text, made, &.{ parts[0], parts[1], short });
    short.text = "nothing";
    try expectFault("it is no bitcode", text, made, &.{ parts[0], parts[1], short });
    // The parts of a file in which one function calls another of the same type, and of
    // one in which two functions have each other's bodies.
    for ([_]Sample{ .{ .calls = .{ 1, 2, 3, 4, 5, 6, 7, 1 } }, .{ .calls = .{ 1, 2, 4, 3, 5, 6, 7, 0 } } }) |other| {
        const wrong = try split.split(arena, try other.text(arena), 3);
        try expectFault("a function has another body", text, made, wrong.parts);
    }
}

test "another value, another name's owner and other visibility are found" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try (Sample{}).text(arena);
    var names = try split.split(arena, text, 1);
    try expectFault("a constant is another", text, names, (try split.split(arena, try (Sample{ .state = 8 }).text(arena), 3)).parts);
    try expectFault("an alias is another", text, names, (try split.split(arena, try (Sample{ .second_name_of = 3 }).text(arena), 1)).parts);
    try expectFault("another visibility", try (Sample{ .state_linkage = .external }).text(arena), names, (try split.split(arena, text, 2)).parts);
    try expectFault("a private name that other programs can see", text, names, (try split.split(arena, try (Sample{ .state_linkage = .external }).text(arena), 2)).parts);
    const other = try split.split(arena, try (Sample{ .ends = .{ "with @@iterator", "with @@iterator.other" } }).text(arena), 3);
    try expectFault("a name is another", text, names, other.parts);
    try expectFault("a name is another", text, other, other.parts);
    // A number may be another one, but not one that is taken.
    const taken = try arena.dupe([]const u8, names.names);
    var first: ?[]const u8 = null;
    for (taken) |*name| if (std.mem.startsWith(u8, name.*, "sample__struct_")) {
        if (first) |theirs| name.* = theirs else first = name.*;
    };
    names.names = taken;
    try expectFault("two things have one name", text, names, &.{});
}

test "two that are not the same are not one, whichever they are" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_][]const u8{ try everything(arena), try (Sample{}).text(arena), try (Sample{ .calls = .{ 1, 2, 3, 4, 5, 6, 7, 1 } }).text(arena) }) |text| {
        const made = try split.split(arena, text, 1);
        try testing.expect(made.alike.types.len > 5 and made.alike.values.len > 15);
        inline for (.{ "types", "groups", "lists", "values" }) |table| {
            const right = @field(made.alike, table);
            for (right, 0..) |first, i| if (first == i) for (0..i) |other| {
                const wrong = try arena.dupe(u32, right);
                for (wrong) |*is| {
                    if (is.* == i) is.* = right[other];
                }
                var said = made;
                @field(said.alike, table) = wrong;
                if (std.mem.eql(u8, table, "values")) {
                    const names = try arena.dupe([]const u8, made.names);
                    if (i < names.len and other < names.len) names[i] = names[other];
                    said.names = names;
                }
                // The file alone shows it: the part is empty.
                const padded = try bitstream.padded(arena, text);
                var checker: check.Checker = .init(testing.allocator, padded, said.names, said.alike);
                defer checker.deinit();
                const fault = (try checker.next(.{ .text = "", .types = &.{}, .groups = &.{}, .lists = &.{}, .globals = &.{}, .constants = &.{}, .texts = &.{}, .metadata = &.{} })).?;
                if (std.mem.eql(u8, fault.what, "it is no bitcode")) {
                    std.debug.print("not found: {s} {d} is said to be {d}\n", .{ table, i, other });
                    return error.NothingFound;
                }
            };
        }
    }
}

/// `names`: whose names the parts are to have, and what is to be there for what.
fn expectFault(what: []const u8, file: []const u8, names: split.Parts, parts: []const check.Part) !void {
    const fault = if (parts.len > 0) try check.check(testing.allocator, file, names.names, names.alike, parts) else fault: {
        // What is wrong with the names is found with the first part, whatever it is.
        const padded = try bitstream.padded(testing.allocator, file);
        defer testing.allocator.free(padded);
        var checker: check.Checker = .init(testing.allocator, padded, names.names, names.alike);
        defer checker.deinit();
        break :fault try checker.next(.{ .text = "", .types = &.{}, .groups = &.{}, .lists = &.{}, .globals = &.{}, .constants = &.{}, .texts = &.{}, .metadata = &.{} });
    };
    try testing.expectEqualStrings(what, (fault orelse return error.NothingFound).what);
}

/// A text of bitcode again, but for one number in one of its records.
pub const Changed = struct {
    arena: Allocator,
    reader: bitstream.Reader,
    writer: bitstream.Writer,
    /// Which number, of all that are not said by an abbreviation.
    target: usize,
    /// What it is then. Null: its lowest bit is another.
    to: ?u64 = null,
    met: usize = 0,
    /// The block and the record of it, and which of its operands.
    at: ?struct { block: u64, code: u64, operand: usize } = null,
    abbreviations: std.AutoHashMapUnmanaged(u64, bitstream.Abbreviations) = .empty,
    fields: std.ArrayList(u64) = .empty,

    /// Null when it has fewer numbers.
    pub fn text(self: *Changed) !?[]const u8 {
        try self.writer.raw(split.magic);
        self.reader.at = 32;
        while (self.reader.at + 64 <= self.reader.end()) try self.item(2, 0, null);
        return if (self.at == null) null else self.writer.bytes.items;
    }

    const own_abbreviations = 0;

    /// The next of a block whose numbers have `width` bits.
    fn item(self: *Changed, width: u7, block: u64, known: ?*bitstream.Abbreviations) anyerror!void {
        const start = self.reader.at;
        const id = self.reader.bits(width);
        if (id == 1) {
            const inner = try self.reader.vbr(8);
            const inner_width: u7 = @intCast(try self.reader.vbr(4));
            self.reader.alignWord();
            const words: usize = @intCast(self.reader.bits(32));
            const end = self.reader.at + words * 32;
            try self.writer.bits(1, width);
            try self.writer.vbr(inner, 8);
            try self.writer.vbr(inner_width, 4);
            try self.writer.alignWord();
            const head = self.writer.bytes.items.len;
            try self.writer.bits(0, 32);
            try self.writer.alignWord();
            if (inner == own_abbreviations) {
                try self.ofOtherBlocks(inner_width);
            } else {
                var list: bitstream.Abbreviations = .{ .arena = self.arena };
                if (self.abbreviations.get(inner)) |given| try list.list.appendSlice(self.arena, given.list.items);
                while (self.reader.at + inner_width <= end) {
                    var ahead = self.reader;
                    if (ahead.bits(inner_width) == 0) break;
                    try self.item(inner_width, inner, &list);
                }
            }
            try self.writer.bits(0, inner_width);
            try self.writer.alignWord();
            self.writer.patchWord(head, @intCast((self.writer.bytes.items.len - head - 4) / 4));
            self.reader.at = end;
        } else if (id == 2) {
            try known.?.define(&self.reader);
            try self.writer.copy(&self.reader, start, self.reader.at);
        } else {
            const blob = known.?.blob;
            try known.?.read(&self.reader, id, self.arena, &self.fields);
            const has_blob = !std.meta.eql(blob, known.?.blob);
            if (!has_blob) for (self.fields.items, 0..) |*field, i| {
                const literal = if (id == 3) false else i < known.?.list.items[@intCast(id - 4)].len and known.?.list.items[@intCast(id - 4)][i] == .literal;
                if (literal) continue;
                if (self.met == self.target) {
                    field.* = self.to orelse field.* ^ 1;
                    self.at = .{ .block = block, .code = self.fields.items[0], .operand = i };
                }
                self.met += 1;
            };
            if (has_blob) try self.writer.copy(&self.reader, start, self.reader.at) else try known.?.write(&self.writer, width, id, self.fields.items);
        }
    }

    fn ofOtherBlocks(self: *Changed, width: u7) !void {
        var of: u64 = 0;
        while (true) {
            const start = self.reader.at;
            const id = self.reader.bits(width);
            if (id == 0) return;
            if (id == 2) {
                const list = try self.abbreviations.getOrPut(self.arena, of);
                if (!list.found_existing) list.value_ptr.* = .{ .arena = self.arena };
                try list.value_ptr.define(&self.reader);
            } else {
                _ = try self.reader.vbr(6);
                _ = try self.reader.vbr(6);
                of = try self.reader.vbr(6);
            }
            try self.writer.copy(&self.reader, start, self.reader.at);
        }
    }
};

test "a part in which any one number is another is found" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_][]const u8{ try everything(arena), try (Sample{ .writes = true }).text(arena) }, 0..) |text, which| {
        const made = try split.split(arena, text, 2);
        for (0..made.parts.len) |of| {
            const padded = try bitstream.padded(arena, made.parts[of].text);
            var one_state: std.heap.ArenaAllocator = .init(testing.allocator);
            defer one_state.deinit();
            var target: usize = 0;
            while (true) : (target += 1) {
                _ = one_state.reset(.retain_capacity);
                var changed: Changed = .{ .arena = one_state.allocator(), .reader = .{ .bytes = padded }, .writer = .{ .gpa = one_state.allocator() }, .target = target };
                const parts = try one_state.allocator().dupe(check.Part, made.parts);
                parts[of].text = try changed.text() orelse break;
                const fault = check.check(testing.allocator, text, made.names, made.alike, parts) catch continue;
                if (fault != null) continue;
                // Where the name of one without a name is means nothing.
                const at = changed.at.?;
                if (at.block == split.block.module and at.code == split.module_code.variable and at.operand == 1) continue;
                // The first of the two has a variable that nothing writes: that it is a constant is true.
                if (which == 0 and at.block == split.block.module and at.code == split.module_code.variable and at.operand == 1 + split.variable_field.constant) continue;
                std.debug.print("not found: block {d}, record {d}, operand {d}\n", .{ at.block, at.code, at.operand });
                return error.NothingFound;
            }
            try testing.expect(target > 200);
        }
    }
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
}

test "a file with a bit or a number that is another is refused, or is divided, whichever machine it is for" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var damaged_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer damaged_state.deinit();
    for (machines, 0..) |name, n| {
        const target = try machine(name);
        for ([_][]const u8{ try (Sample{ .target = &target }).text(arena), try everythingFor(arena, &target) }) |whole| {
            var prng: std.Random.DefaultPrng = .init(1453);
            // All of the first bits, which say how the rest is read: with one of them another the file seems to have no constants.
            const all: usize = if (n == 0) 500 else 0;
            for (0..all + 200) |i| {
                _ = damaged_state.reset(.retain_capacity);
                const damaged = try damaged_state.allocator().dupe(u8, whole);
                const bit = if (i < all) i else prng.random().uintLessThan(usize, 8 * damaged.len);
                damaged[bit / 8] ^= @as(u8, 1) << @intCast(bit % 8);
                try divideAndCheck(damaged_state.allocator(), damaged);
            }
        }
    }
    // One that is larger than any that the file can have, and than the 32 bits that a number has in the parts.
    const whole = try everything(arena);
    var target: usize = 0;
    while (true) : (target += 1) {
        _ = damaged_state.reset(.retain_capacity);
        const of_it = damaged_state.allocator();
        var changed: Changed = .{ .arena = of_it, .reader = .{ .bytes = try bitstream.padded(of_it, whole) }, .writer = .{ .gpa = of_it }, .target = target, .to = if (target % 2 == 0) 1 << 32 else std.math.maxInt(u64) };
        // (An abbreviation may have no room for it.)
        try divideAndCheck(of_it, changed.text() catch continue orelse break);
    }
    try testing.expect(target > 200);
}

/// Divides the file, and compares the parts with it, as a build does. Each may refuse it.
fn divideAndCheck(arena: Allocator, text: []const u8) !void {
    const made = split.split(arena, text, 2) catch return;
    _ = check.check(testing.allocator, text, made.names, made.alike, made.parts) catch return;
}
