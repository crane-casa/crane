//! What a process has printed when it ended before its time, made a few words: for one end to be told from another (tools/damaged_pictures.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Why a process ended, by what it has printed: a panic's word, or that of a check of C's, which is in the name of what trapped: " (integer overflow)", or nothing.
pub fn reasonIn(gpa: Allocator, text: []const u8) ![]const u8 {
    const rest = if (std.mem.find(u8, text, "panic: ")) |at| text[at + "panic: ".len ..] else trap: {
        const at = std.mem.find(u8, text, "Undefined Behavior Sanitizer$") orelse return "";
        break :trap text[at + "Undefined Behavior Sanitizer$".len ..];
    };
    return std.fmt.allocPrint(gpa, " ({s})", .{std.mem.trimEnd(u8, rest[0..@min(80, std.mem.findAny(u8, rest, "(\n") orelse rest.len)], " ")});
}

/// Where in the readers and the libraries a process was when it ended, from the trace that it has printed: " in a (file:line), b (file:line)", or nothing.
pub fn whereIn(gpa: Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var count: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        // "<file>:<line>:<column>: 0x<address> in <function> (<object>)"
        const address = std.mem.find(u8, line, ": 0x") orelse continue;
        const in = std.mem.findPos(u8, line, address, " in ") orelse continue;
        const place = line[0..address];
        if (std.mem.find(u8, place, "/std/") != null or std.mem.startsWith(u8, place, "???") or std.mem.find(u8, place, "/libc/") != null) continue;
        const file = place[0 .. std.mem.findScalarLast(u8, place, ':') orelse continue];
        const rest = line[in + 4 ..];
        const name = rest[0 .. std.mem.findAny(u8, rest, " ($") orelse rest.len];
        try out.appendSlice(gpa, if (count == 0) " in " else ", ");
        if (!std.mem.startsWith(u8, name, "__")) try out.print(gpa, "{s} ", .{name});
        try out.print(gpa, "({s})", .{std.fs.path.basename(file)});
        count += 1;
        if (count == 2) break;
    }
    return out.items;
}
