//! Names that a build gives out once each (GitHub #2036).
//!
//! A build step that runs each time writes its files where the words of its command say (std.Build.Step.Run with
//! `has_side_effects`), and a file that the command names is no word of it, whatever it says. The suites inside source files
//! are all called "test", and what tells one from another stands in such files. So the patched programs of two of them had
//! one place, the later took it from the earlier while that one's tests ran, and each test after that was another suite's
//! test of the same number, or none at all. A name of its own among the words gives each a place of its own.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const GivenOnce = struct {
    times: std.array_hash_map.String(usize) = .empty,

    /// `name`, or that with a number behind it when somebody has it: the same in each build of the same programs. In `gpa` for good.
    pub fn give(self: *GivenOnce, gpa: Allocator, name: []const u8) error{OutOfMemory}![]const u8 {
        var number = try self.asked(gpa, name);
        if (number == 1) return name;
        while (true) : (number += 1) {
            const said = try std.fmt.allocPrint(gpa, "{s}, {d}", .{ name, number });
            if (try self.asked(gpa, said) == 1) return said;
        }
    }

    /// How often `name` has been asked for, with this time.
    fn asked(self: *GivenOnce, gpa: Allocator, name: []const u8) error{OutOfMemory}!usize {
        const times = try self.times.getOrPutValue(gpa, name, 0);
        times.value_ptr.* += 1;
        return times.value_ptr.*;
    }
};

test "each of two programs with one name has a name of its own" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var names: GivenOnce = .{};
    try std.testing.expectEqualStrings("src/html/root.zig", try names.give(arena.allocator(), "src/html/root.zig"));
    try std.testing.expectEqualStrings("tests-html", try names.give(arena.allocator(), "tests-html"));
    try std.testing.expectEqualStrings("src/html/root.zig, 2", try names.give(arena.allocator(), "src/html/root.zig"));
    try std.testing.expectEqualStrings("src/html/root.zig, 3", try names.give(arena.allocator(), "src/html/root.zig"));
    // Somebody may have the name that a number makes.
    try std.testing.expectEqualStrings("tests-html, 2", try names.give(arena.allocator(), "tests-html, 2"));
    const third = try names.give(arena.allocator(), "tests-html");
    try std.testing.expect(!std.mem.eql(u8, third, "tests-html, 2") and !std.mem.eql(u8, third, "tests-html"));
}
