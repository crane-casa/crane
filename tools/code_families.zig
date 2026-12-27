//! How much machine code each family of functions takes in a program.
//!
//!   code_families <program>                                   report, the largest first
//!   code_families --most=<bytes> [--name=<build>] <program>   check
//!
//! A family is what the source has as one function: those with one name but for the
//! numbers that Zig ends some names in, the types and values that a generic function
//! is made for, and `.cold`, the half of a function that LLVM puts elsewhere.
//!
//! What it is for: a small function that a thousand places call can be copied into
//! each of them, and nobody sees it. The optimizer decides that by the counted profile
//! of the release, which grows old as the code changes. In December 2026 a release had
//! 27 MB more code than the day before, a third of all, and its link took half as much
//! memory again: the function that notes an interface's template stood in each of 1,083
//! functions that make an interface's object, and std.log with it (GitHub #1841). Such
//! a function says `noinline`.
//!
//! It reads the program's symbols, so it needs a build that keeps its names.

const std = @import("std");
const builtin = @import("builtin");
const Program = @import("engine_checks.zig").Program;
const Allocator = std.mem.Allocator;
const Io = std.Io;

const Family = struct { bytes: u64 = 0, functions: u64 = 0 };
const Families = std.StringArrayHashMapUnmanaged(Family);

/// What Zig puts before a number of its own in a name.
const numbered = [_][]const u8{ "__anon_", "__struct_", "__func_", "__enum_", "__union_", "__opaque_" };

/// `name` as its family has it. A C++ name stays as it is: it says its types in another way.
fn familyOf(arena: Allocator, name: []const u8) Allocator.Error![]const u8 {
    if (std.mem.startsWith(u8, name, "_Z")) return name;
    var out: std.ArrayList(u8) = .empty;
    const whole = if (std.mem.endsWith(u8, name, ".cold")) name[0 .. name.len - ".cold".len] else name;
    var depth: usize = 0;
    var i: usize = 0;
    outer: while (i < whole.len) {
        for (numbered) |kind| if (std.mem.startsWith(u8, whole[i..], kind)) {
            var end = i + kind.len;
            while (end < whole.len and std.ascii.isDigit(whole[end])) end += 1;
            if (end == i + kind.len) break;
            i = end;
            continue :outer;
        };
        const c = whole[i];
        i += 1;
        if (c == ')') depth -|= 1;
        if (depth == 0) try out.append(arena, c);
        if (c == '(') depth += 1;
    }
    return out.items;
}

/// The families of the program at `path`.
fn familiesOf(arena: Allocator, io: Io, path: []const u8) !Families {
    var families: Families = .empty;
    const program: Program = try .load(arena, io, path, builtin.cpu.arch);
    switch (program.file) {
        .elf => |elf| {
            const symbols: []align(1) const std.elf.Elf64_Sym = @ptrCast((elf.symtab orelse return error.NoSymbols).bytes);
            const names = elf.strtab orelse return error.NoSymbols;
            for (symbols) |symbol| {
                const name = std.mem.sliceTo(names[symbol.st_name..], 0);
                // LLVM gives the cold half of a function a symbol, and does not say what it is.
                if (symbol.st_info & 0xf != std.elf.STT_FUNC and !std.mem.endsWith(u8, name, ".cold")) continue;
                if (symbol.st_size > 0) try add(arena, &families, name, symbol.st_size);
            }
        },
        // A Mach-O symbol has no size: a function ends where the next begins, and one of two
        // names of a function has nothing.
        .macho => |macho| for (macho.symbols, 0..) |symbol, i| {
            if (i + 1 == macho.symbols.len) break;
            const name = std.mem.sliceTo(macho.strings[symbol.strx..], 0);
            const bytes = macho.symbols[i + 1].addr - symbol.addr;
            if (bytes > 0) try add(arena, &families, if (std.mem.startsWith(u8, name, "_")) name[1..] else name, bytes);
        },
    }
    if (families.count() == 0) return error.NoSymbols;
    const Order = struct {
        values: []const Family,
        pub fn lessThan(order: @This(), a: usize, b: usize) bool {
            return order.values[a].bytes > order.values[b].bytes;
        }
    };
    families.sort(Order{ .values = families.values() });
    return families;
}

fn add(arena: Allocator, families: *Families, name: []const u8, bytes: u64) Allocator.Error!void {
    const family = try families.getOrPut(arena, try familyOf(arena, name));
    if (!family.found_existing) family.value_ptr.* = .{};
    family.value_ptr.bytes += bytes;
    family.value_ptr.functions += 1;
}

/// How many families have more than `most` bytes; the largest stand first.
fn over(families: *const Families, most: u64) usize {
    for (families.values(), 0..) |family, i| if (family.bytes <= most) return i;
    return families.count();
}

fn usage() noreturn {
    std.debug.print("usage: zig build code-families -- [--most=<bytes> [--name=<build>]] <program>\n", .{});
    std.process.exit(2);
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    var most: ?u64 = null;
    var name: ?[]const u8 = null;
    var path: ?[]const u8 = null;
    var args = try init.minimal.args.iterateAllocator(arena);
    _ = args.next();
    while (args.next()) |arg| {
        if (std.mem.startsWith(u8, arg, "--most=")) {
            most = std.fmt.parseInt(u64, arg["--most=".len..], 10) catch usage();
        } else if (std.mem.startsWith(u8, arg, "--name=")) {
            name = arg["--name=".len..];
        } else if (std.mem.startsWith(u8, arg, "--") or path != null) usage() else path = arg;
    }
    const program = path orelse usage();
    const families = familiesOf(arena, init.io, program) catch |err| switch (err) {
        error.NoSymbols => {
            std.debug.print("code_families: {s} has no names: build it with -Dstrip-programs=false\n", .{program});
            std.process.exit(1);
        },
        else => return err,
    };
    const shown = if (most) |limit| over(&families, limit) else @min(40, families.count());
    if (shown == 0) return;
    if (most) |limit| std.debug.print("code_families: {s}: no function of the source may take more than {d} KB of machine code, all that is made of it together. It is copied into its callers, or carries what it calls with it; most often one of the two should be `noinline`:\n", .{ name orelse program, limit / 1000 });
    for (families.keys()[0..shown], families.values()[0..shown]) |family, of| std.debug.print("  {d: >8} KB in {d: >6} functions  {s}\n", .{ of.bytes / 1000, of.functions, family });
    if (most != null) std.process.exit(1);
}

const testing = std.testing;

test "familyOf: what one function of the source became has one name" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    for ([_][2][]const u8{
        .{ "interface_bindings.interfaceObjectMaker__struct_35923.make", "interface_bindings.interfaceObjectMaker.make" },
        .{ "interface_bindings.interfaceObjectMaker__struct_36252.make.cold", "interface_bindings.interfaceObjectMaker.make" },
        .{ "interface.V8Interface(Element.Element).MethodCallback(\"call_closest\"[0..12]).invoke", "interface.V8Interface().MethodCallback().invoke" },
        .{ "node_holds.ElementTask(node.Payload(u8)).queue__anon_12", "node_holds.ElementTask().queue" },
        .{ "json.static.parseFromValueLeaky__anon_3", "json.static.parseFromValueLeaky" },
        .{ "a__struct_.b", "a__struct_.b" },
        .{ "_ZN2v88internal4HeapIiE3addEv", "_ZN2v88internal4HeapIiE3addEv" },
        .{ "curl_easy_perform", "curl_easy_perform" },
    }) |case| try testing.expectEqualStrings(case[1], try familyOf(arena_state.allocator(), case[0]));
}

test "familiesOf: the functions that one was made into are counted together, the largest family first" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const families = try familiesOf(arena_state.allocator(), testing.io, @import("code_families_fixture").path);
    const made = families.get("code_families_fixture.Maker().make") orelse return error.NoSuchFamily;
    try testing.expectEqual(@as(u64, 5), made.functions);
    try testing.expect(made.bytes >= 5);
    const values = families.values();
    for (values[0 .. values.len - 1], values[1..]) |a, b| try testing.expect(a.bytes >= b.bytes);
    // A family at the limit is within it.
    const largest = values[0].bytes;
    try testing.expectEqual(@as(usize, 0), over(&families, largest));
    try testing.expect(over(&families, largest - 1) > 0);
    try testing.expectEqual(families.count(), over(&families, 0));
}
