//! The units in which the C and C++ files of a library are compiled (kit_build.zig `inUnits`).
//!
//!   c_units --root=<directory> (--unit=<file to write> <file>...)...
//!
//! A unit is a file that includes the files after it, by their names below the root, and is
//! compiled as one: the headers that they have in common are read once.
//!
//! A file that says to the headers what it wants of them, by a macro of theirs before its
//! first one, is refused: in a unit they have been read by then, and the file would get
//! something else than it asks for, without a word. glibc's `fopen` is `fopen64` for a file
//! that says `_FILE_OFFSET_BITS 64`, and its `signal` the one of System V for one that says
//! `_XOPEN_SOURCE`; BoringSSL's own header forbids its `malloc` to a file that says
//! `_BORINGSSL_PROHIBIT_OPENSSL_MALLOC`. Such a file stands alone, in the list that the
//! library gives `inUnits`.
//!
//! Exit status: 1 when a file is refused, with its name and the macro's.

const std = @import("std");
const Io = std.Io;
const testing = std.testing;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    var root: []const u8 = ".";
    var unit: ?[]const u8 = null;
    var text: std.ArrayList(u8) = .empty;
    var refused: u8 = 0;
    for (args[1..]) |a| {
        if (std.mem.cutPrefix(u8, a, "--root=")) |path| {
            root = path;
        } else if (std.mem.cutPrefix(u8, a, "--unit=")) |path| {
            if (unit) |last| try Io.Dir.cwd().writeFile(io, .{ .sub_path = last, .data = text.items });
            text.clearRetainingCapacity();
            unit = path;
        } else {
            if (unit == null) {
                std.debug.print("usage: c_units --root=<directory> (--unit=<file to write> <file>...)...\n", .{});
                return 2;
            }
            const source = try Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(arena, &.{ root, a }), arena, .limited(64 << 20));
            if (asks(source)) |macro| {
                std.debug.print("c_units: {s} sets {s} before its first header, which a file before it in the unit has read: it stands alone (the list that its library gives kit_build.zig inUnits)\n", .{ a, macro });
                refused = 1;
            }
            try text.print(arena, "#include \"{s}\"\n", .{a});
        }
    }
    if (unit) |last| try Io.Dir.cwd().writeFile(io, .{ .sub_path = last, .data = text.items });
    return refused;
}

/// The macro of the headers' that a C file sets before its first one; null: none. Such a name
/// begins with an underscore, which C keeps for the system, and a library for its own headers.
pub fn asks(source: []const u8) ?[]const u8 {
    var i: usize = 0;
    var line_begins = true;
    while (i < source.len) {
        const c = source[i];
        if (std.mem.startsWith(u8, source[i..], "/*")) {
            i = (std.mem.indexOfPos(u8, source, i + 2, "*/") orelse return null) + 2;
        } else if (std.mem.startsWith(u8, source[i..], "//")) {
            i = std.mem.indexOfScalarPos(u8, source, i, '\n') orelse return null;
        } else if (c == '#' and line_begins) {
            const end = std.mem.indexOfScalarPos(u8, source, i, '\n') orelse source.len;
            var words = std.mem.tokenizeAny(u8, source[i + 1 .. end], " \t\r");
            const what = words.next() orelse "";
            if (std.mem.startsWith(u8, what, "include")) return null;
            if (std.mem.eql(u8, what, "define")) {
                const name = words.next() orelse "";
                if (name.len > 1 and name[0] == '_') return name[0 .. std.mem.indexOfScalar(u8, name, '(') orelse name.len];
            }
            i = end;
        } else {
            if (c == '\n') line_begins = true else if (!std.ascii.isWhitespace(c)) line_begins = false;
            i += 1;
        }
    }
    return null;
}

test asks {
    // crypto/bio/file.cc and net_sockets.c, as they begin.
    try testing.expectEqualStrings("_FILE_OFFSET_BITS", asks(
        \\// Copyright
        \\/* #include <none.h> */
        \\#if defined(__linux) || defined(__sun)
        \\// Following definition aliases fopen to fopen64
        \\#define _FILE_OFFSET_BITS 64
        \\#endif
        \\#include <openssl/bio.h>
    ).?);
    try testing.expectEqualStrings("_POSIX_C_SOURCE", asks("#ifndef _POSIX_C_SOURCE\n#  define _POSIX_C_SOURCE 200112L\n#endif\n#include \"common.h\"\n").?);
    try testing.expectEqual(null, asks("#include <stdio.h>\n#define _GNU_SOURCE\n"));
    try testing.expectEqual(null, asks("#define SSL_INTERNAL 1\n#include <stdio.h>\n"));
    try testing.expectEqual(null, asks("/* no end"));
    try testing.expectEqual(null, asks(""));
}
