//! The reference tests: two pages are drawn and their pictures compared (GitHub #2442).
//!
//! A count of their own beside the script tests', and in no other number: a reference test has one answer for a
//! page, a script test has one for each of its subtests, so the two cannot be added up.
//!
//! What draws them is the check `reference` behind a landing (tests/wpt_reference_guard.txt, docs/wpt-update.md): all of
//! the suite's, and it leaves `<results>/reference-tests/newest.tsv`:
//!
//!     # Crane <commit>, web-platform-tests <commit>, <date>
//!     /css/css-flexbox/a.html<TAB>PASS
//!
//! Two pages that both look empty are alike too, and say nothing of what Crane draws. The guard's list has the word
//! `empty` behind those (tests/wpt_runner/reference_list.zig), and here they are neither passed nor asked.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const file_name = "reference-tests/newest.tsv";

pub const Drawn = struct {
    commit: []const u8,
    wpt: []const u8,
    /// "2027-01-02".
    date: []const u8,
    passed: u64 = 0,
    /// All that were drawn, without `alike`.
    tests: u64 = 0,
    /// Of both pages nothing is to be seen: not counted.
    alike: u64 = 0,
};

/// `guard_text`: tests/wpt_reference_guard.txt. A file without its head, without a test or with one twice is refused.
pub fn parse(arena: Allocator, results: []const u8, guard_text: []const u8) !Drawn {
    var lines = std.mem.splitScalar(u8, results, '\n');
    const head = std.mem.cutPrefix(u8, lines.first(), "# Crane ") orelse return error.NoHead;
    var words = std.mem.splitSequence(u8, head, ", ");
    var out: Drawn = .{
        .commit = words.first(),
        .wpt = std.mem.cutPrefix(u8, words.next() orelse "", "web-platform-tests ") orelse return error.NoHead,
        .date = std.mem.trim(u8, words.rest(), " \r"),
    };
    if (out.commit.len == 0 or out.wpt.len == 0 or out.date.len == 0) return error.NoHead;

    var empty: std.StringHashMapUnmanaged(void) = .empty;
    var listed = std.mem.splitScalar(u8, guard_text, '\n');
    while (listed.next()) |line| if (std.mem.cutSuffix(u8, line, "\tempty")) |name| try empty.put(arena, name, {});

    var seen: std.StringHashMapUnmanaged(void) = .empty;
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const tab = std.mem.lastIndexOfScalar(u8, line, '\t') orelse return error.NoAnswer;
        if ((try seen.getOrPut(arena, line[0..tab])).found_existing) return error.Twice;
        if (empty.contains(line[0..tab])) {
            out.alike += 1;
            continue;
        }
        out.tests += 1;
        if (std.mem.eql(u8, line[tab + 1 ..], "PASS")) out.passed += 1;
    }
    if (out.tests == 0) return error.NoTests;
    return out;
}

const testing = std.testing;

test "reference tests: what passes of all that were drawn, without the pairs that look empty" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const guard = "# 3 tests; Crane 1\n/a.html\n/b.html\tempty\n/c.html?x\n";
    const head = "# Crane 70936174f, web-platform-tests 2358bd4, 2027-01-02\n";
    const d = try parse(arena, head ++ "/a.html\tPASS\n/b.html\tPASS\n/c.html?x\tFAIL\n/d.html\tPASS\n/e.html\tTIMEOUT\n", guard);
    try testing.expectEqualDeep(Drawn{ .commit = "70936174f", .wpt = "2358bd4", .date = "2027-01-02", .passed = 2, .tests = 4, .alike = 1 }, d);
    try testing.expectError(error.NoHead, parse(arena, "/a.html\tPASS\n", guard));
    try testing.expectError(error.NoTests, parse(arena, head ++ "/b.html\tPASS\n", guard));
    try testing.expectError(error.NoAnswer, parse(arena, head ++ "/a.html\n", guard));
    try testing.expectError(error.Twice, parse(arena, head ++ "/a.html\tPASS\n/a.html\tFAIL\n", guard));
}
