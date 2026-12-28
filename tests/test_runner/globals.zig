//! The global-state part of the digest (state.zig), made from
//! lint-global-state's own inventory, tools/global_state_baseline.txt: every
//! process-global and threadlocal variable in src/ by file and qualified name,
//! with its class (tmp/plans/instances-inventory.md). Nothing is listed by
//! hand - a variable the inventory gains or loses joins or leaves the digest
//! with it. build.zig writes those under the test executable's own module roots
//! into suite.zig (tools/runner_globals.zig), so that no test program reads
//! the inventory's text at compile time (GitHub #1939).
//!
//! A variable is read only where it can be: a pub path from its root to its
//! file, and a pub declaration - Zig gives no way to read a private one from
//! another file, and @hasDecl answers false for it. Files under
//! src/webidl/impls/ and src/runtime/engines/ are never read: only an impl's
//! own interface may name it, and only the engine adapter names V8 (the impls
//! and engine boundaries). The P-const class (built once, lazily, under a
//! once) and the D class (diagnostic counters that only rise) are not
//! compared; H and P-res are what the process start makes (`start`); the
//! rest must be unchanged by a test (`held`).
//!
//! For each hook module of the inventory - a file with a variable of class H
//! or P-res - whose pub `isInstalled()` can be read, `hook <file>` is whether
//! its slot is installed.
//!
//! Resolution is comptime: an entry that cannot be read costs nothing at run
//! time. `readable` and `given` count them, for the report.

const std = @import("std");
const suite = @import("suite.zig");
const state = @import("state.zig");

/// A file of the inventory under one of the executable's module roots, as
/// suite.zig has it.
pub const File = struct {
    path: []const u8,
    /// The deepest root above it, and the names from that root to the file.
    root: type,
    way: []const []const u8,
    /// Whether it is a hook module.
    hook: bool,
    variables: []const Variable,
};

pub const Variable = struct {
    name: []const u8,
    /// Its name by its parts: `Context.context_id_counter` is
    /// `context_id_counter` in the file's pub `Context`.
    parts: []const []const u8,
    compare: enum { never, start, held },
};

/// The container type of an entry's file, through a pub path from its root;
/// null where none reaches it.
fn containerOf(comptime file: File) ?type {
    comptime {
        var container = file.root;
        for (file.way) |segment| container = member(container, segment) orelse return null;
        return container;
    }
}

/// `container.name` if it is a pub declaration holding a container type.
fn member(comptime container: type, comptime name: []const u8) ?type {
    comptime {
        if (!isContainer(container) or !@hasDecl(container, name)) return null;
        const value = @field(container, name);
        if (@TypeOf(value) != type or !isContainer(value)) return null;
        return value;
    }
}

fn isContainer(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"struct", .@"union", .@"enum", .@"opaque" => true,
        else => false,
    };
}

/// The container in the file `file` that declares `variable`. Null where any
/// step to it is private or not there, or it is no variable the digest can read.
fn holderOf(comptime file: type, comptime variable: Variable) ?type {
    comptime {
        var container = file;
        const last = variable.parts.len - 1;
        for (variable.parts[0..last]) |part| container = member(container, part) orelse return null;
        const name = variable.parts[last];
        if (!isContainer(container) or !@hasDecl(container, name)) return null;
        // A pub `var`: a mutable pointer to it. A const of the same name
        // (or a function) is not a variable.
        const Ptr = @TypeOf(&@field(container, name));
        const info = @typeInfo(Ptr);
        if (info != .pointer or info.pointer.attrs.@"const") return null;
        if (!hashable(info.pointer.child)) return null;
        return container;
    }
}

fn hashable(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .@"opaque", .type, .comptime_int, .comptime_float, .@"fn", .noreturn, .void, .null, .undefined, .enum_literal => false,
        else => @sizeOf(T) > 0,
    };
}

/// How many of the inventory's variables lie under the executable's roots,
/// and how many of those it can read.
pub const given: usize = count(false);
pub const readable: usize = count(true);

fn count(comptime only_readable: bool) usize {
    @setEvalBranchQuota(1_000_000);
    comptime {
        var n: usize = 0;
        for (suite.globals) |file| {
            const container = containerOf(file);
            for (file.variables) |variable| {
                if (!only_readable or (container != null and holderOf(container.?, variable) != null)) n += 1;
            }
        }
        return n;
    }
}

/// The hook module `file`, if it can be read and has a pub
/// `isInstalled() bool`.
fn hookModule(comptime file: File) ?type {
    comptime {
        if (!file.hook) return null;
        const container = containerOf(file) orelse return null;
        if (!@hasDecl(container, "isInstalled")) return null;
        if (@TypeOf(container.isInstalled) != fn () bool) return null;
        return container;
    }
}

/// Put every readable variable and hook slot into `d`.
pub fn take(d: *state.Digest) void {
    @setEvalBranchQuota(1_000_000);
    inline for (suite.globals) |file| {
        if (comptime containerOf(file)) |container| inline for (file.variables) |variable| {
            const kind: state.Kind = switch (variable.compare) {
                .never => continue,
                .start => .start,
                .held => .held,
            };
            if (comptime holderOf(container, variable)) |holder| {
                d.put("global " ++ file.path ++ " " ++ variable.name, kind, valueOf(&@field(holder, variable.parts[variable.parts.len - 1])));
            }
        };
    }
    inline for (suite.globals) |file| {
        if (comptime hookModule(file)) |module| {
            d.put("hook " ++ file.path, .start, .{ .int = @intFromBool(module.isInstalled()) });
        }
    }
}

/// A scalar by its value; anything else by a hash of its bytes - a pointer,
/// a length or a count in it that changed changes the hash.
fn valueOf(ptr: anytype) state.Value {
    const T = @TypeOf(ptr.*);
    return switch (@typeInfo(T)) {
        .bool => .{ .int = @intFromBool(ptr.*) },
        .int => |info| if (info.bits > 64)
            .{ .hash = std.hash.Wyhash.hash(0, std.mem.asBytes(ptr)) }
        else if (info.signedness == .signed)
            .{ .int = ptr.* }
        else
            .{ .int = @bitCast(@as(u64, ptr.*)) },
        .@"enum" => |info| if (info.mode == .exhaustive) .{ .text = @tagName(ptr.*) } else .{ .hash = std.hash.Wyhash.hash(0, std.mem.asBytes(ptr)) },
        else => .{ .hash = std.hash.Wyhash.hash(0, std.mem.asBytes(ptr)) },
    };
}
