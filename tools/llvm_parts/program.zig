//! The modules of a program as build.zig describes them (program_in_parts.zig), and
//! the arguments that the build system would give the compiler for them.
//!
//! A program of Crane's has 1,400 modules with 130,000 imports, and almost all of them
//! are in every other program too. As arguments of a build step they would be forty
//! times what the build keeps of itself. So the step gets two files: the modules that
//! many programs share, once, and those that this one has beside them.
//!
//! A line of such a file, its fields separated by tabs:
//!   flags <argument>...                a module's own arguments
//!   imports (<name> <module>)...       what a module imports: `12` of the same file,
//!                                      `s12` of the shared one
//!   module <flags> <imports> <file>    a module; its root file, `-` for none, or
//!                                      nothing for the next file that the build makes
//! Each kind is numbered from 0 in its order. The program's root is the first module of
//! its own file.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Module = struct {
    flags: []const []const u8,
    /// Null: C alone.
    file: ?[]const u8,
    imports: []const Import = &.{},

    pub const Import = struct { name: []const u8, module: *Module };
};

pub const Error = error{Malformed} || Allocator.Error;

/// The modules of one file. `made`: the root files that the build makes, in the order
/// of the modules without one. `shared`: the modules of the shared file.
pub fn parse(arena: Allocator, text: []const u8, made: []const []const u8, shared: []const *Module) Error![]const *Module {
    var flags: std.ArrayList([]const []const u8) = .empty;
    var imports: std.ArrayList([]const []const u8) = .empty;
    var modules: std.ArrayList(*Module) = .empty;
    var imported: std.ArrayList(usize) = .empty;
    var next_made: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        var fields: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, line, '\t');
        while (it.next()) |field| try fields.append(arena, field);
        const f = fields.items;
        if (std.mem.eql(u8, f[0], "flags")) {
            try flags.append(arena, f[1..]);
        } else if (std.mem.eql(u8, f[0], "imports") and f.len % 2 == 1) {
            try imports.append(arena, f[1..]);
        } else if (std.mem.eql(u8, f[0], "module") and f.len == 4) {
            const own_flags = number(f[1]) orelse return error.Malformed;
            if (own_flags >= flags.items.len) return error.Malformed;
            var file: []const u8 = f[3];
            if (file.len == 0) {
                if (next_made >= made.len) return error.Malformed;
                file = made[next_made];
                next_made += 1;
            }
            const module = try arena.create(Module);
            module.* = .{ .flags = flags.items[own_flags], .file = if (std.mem.eql(u8, file, "-")) null else file };
            try modules.append(arena, module);
            try imported.append(arena, number(f[2]) orelse return error.Malformed);
        } else return error.Malformed;
    }
    if (next_made != made.len) return error.Malformed;
    // Now that every module has its number.
    const sets = try arena.alloc([]const Module.Import, imports.items.len);
    for (sets, imports.items) |*set, f| {
        const list = try arena.alloc(Module.Import, f.len / 2);
        for (list, 0..) |*import, i| {
            const which = f[2 * i + 1];
            const is_shared = std.mem.startsWith(u8, which, "s");
            const from = if (is_shared) shared else modules.items;
            const n = number(if (is_shared) which[1..] else which) orelse return error.Malformed;
            if (n >= from.len) return error.Malformed;
            import.* = .{ .name = f[2 * i], .module = from[n] };
        }
        set.* = list;
    }
    for (modules.items, imported.items) |module, set| {
        if (set >= sets.len) return error.Malformed;
        module.imports = sets[set];
    }
    return modules.items;
}

fn number(text: []const u8) ?usize {
    return std.fmt.parseInt(usize, text, 10) catch null;
}

/// The arguments of the program whose root is `root`: for each module its flags, its
/// imports and itself. The modules are in the order and under the names that the build
/// system gives them (Zig 0.17.1, lib/compiler/Maker/Step/Compile.zig `getModuleList`,
/// `CliNamedModules`): the root, then what it imports, then what those import. A name
/// is in the program: `@src().module`.
pub fn arguments(arena: Allocator, root: *Module) Error![]const []const u8 {
    // Each module at the place where it is met first, under the name that it is met
    // under last, as the build system's own map has it.
    var met: std.array_hash_map.Auto(*Module, []const u8) = .empty;
    try met.put(arena, root, "root");
    var at: usize = 0;
    while (at < met.count()) : (at += 1) {
        for (met.keys()[at].imports) |import| try met.put(arena, import.module, import.name);
    }
    var names: std.array_hash_map.Auto(*Module, []const u8) = .empty;
    var taken: std.array_hash_map.String(void) = .empty;
    for (met.keys(), met.values(), 0..) |module, wanted, i| {
        const first = if (i == 0) "root" else wanted;
        var name = first;
        var n: usize = 0;
        while ((try taken.getOrPut(arena, name)).found_existing) : (n += 1) name = try std.fmt.allocPrint(arena, "{s}{d}", .{ first, n });
        try names.put(arena, module, name);
    }
    var out: std.ArrayList([]const u8) = .empty;
    for (names.keys(), names.values()) |module, name| {
        // One without a root file is C alone: the link's, and nobody can import it.
        const file = module.file orelse continue;
        try out.appendSlice(arena, module.flags);
        for (module.imports) |import| {
            if (import.module.file == null) continue;
            const known = names.get(import.module).?;
            try out.append(arena, "--dep");
            try out.append(arena, if (std.mem.eql(u8, import.name, known)) known else try std.fmt.allocPrint(arena, "{s}={s}", .{ import.name, known }));
        }
        try out.append(arena, try std.fmt.allocPrint(arena, "-M{s}={s}", .{ name, file }));
    }
    return out.items;
}

const testing = std.testing;

/// `text` with a tab for each `|`: no literal can hold one.
fn tabs(arena: Allocator, text: []const u8) ![]const u8 {
    return std.mem.replaceOwned(u8, arena, text, "|", "\t");
}

test "a program's modules: shared ones and its own, in the build system's order and under its names" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const shared = try parse(arena, try tabs(arena,
        \\flags|-Odebug|-fstrip
        \\imports|infra|1|options|2|guards|3
        \\module|0|0|/c/src/dom.zig
        \\imports
        \\module|0|1|/c/src/infra.zig
        \\module|0|1|
        \\module|0|1|-
        \\
    ), &.{"/cache/o/1/options.zig"}, &.{});
    const own = try parse(arena, try tabs(arena,
        \\flags|-Odebug
        \\flags|-Osafe|-lc
        \\imports|dom|s0|options|1|base|s1
        \\module|1|0|/c/tools/crane.zig
        \\imports|root|0
        \\module|0|1|/c/tools/own_options.zig
        \\
    ), &.{}, shared);
    const got = try std.mem.join(arena, " ", try arguments(arena, own[0]));
    try testing.expectEqualStrings("-Osafe -lc --dep dom --dep options --dep base=infra -Mroot=/c/tools/crane.zig " ++
        "-Odebug -fstrip --dep infra --dep options=options0 -Mdom=/c/src/dom.zig " ++
        "-Odebug --dep root -Moptions=/c/tools/own_options.zig " ++
        "-Odebug -fstrip -Minfra=/c/src/infra.zig " ++
        "-Odebug -fstrip -Moptions0=/cache/o/1/options.zig", got);
    // No flags, no imports, no file that the build makes, no such module, half an import.
    for ([_][]const u8{ "imports\nmodule|0|0|/x.zig", "flags\nmodule|0|0|/x.zig", "flags\nimports\nmodule|0|0|", "flags\nimports|a|7\nmodule|0|0|/x.zig", "flags\nimports|a|s0\nmodule|0|0|/x.zig", "imports|a", "what" }) |text| {
        try testing.expectError(error.Malformed, parse(arena, try tabs(arena, text), &.{}, &.{}));
    }
}
