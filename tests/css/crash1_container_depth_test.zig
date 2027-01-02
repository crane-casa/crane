//! Lane crash1: @container conditions nested 60,000 deep crashed the process
//! (SIGSEGV in container_queries.zig: query -> inParens -> query recursed
//! once per parenthesis, each level re-tokenizing its contents). The media
//! query parser beside it has bounded the same <query-in-parens> grammar at
//! 128 levels since lane mq (media_queries.zig max_nesting: deeper is a
//! syntax error); container conditions now share that bound - deeper makes
//! the condition invalid, so the @container rule is dropped, as Firefox 159
//! drops it at 10,000 (its 75-block bound; Chrome 156 keeps it at 10,000 and
//! crashes at 60,000, probe tmp/crash1/probe/results-*2.jsonl).
const std = @import("std");
const css = @import("css");
const testing = std.testing;

/// Runs `body` on a thread whose stack is a sixteenth of a default one's, where a sixteenth of the depth asks the same of a call for each level: a
/// condition 4,000 deep has 128 bytes for each (GitHub #2043; 60,000 took the 16 MiB, and 15 times the work).
fn onSmallStack(comptime body: fn () anyerror!void) !void {
    const Run = struct {
        failure: ?anyerror = null,

        fn run(self: *@This()) void {
            body() catch |err| {
                self.failure = err;
            };
        }
    };
    var run: Run = .{};
    const thread = try std.Thread.spawn(.{ .stack_size = 512 * 1024 }, Run.run, .{&run});
    thread.join();
    if (run.failure) |err| return err;
}

fn nested(a: std.mem.Allocator, extra: usize) ![]u8 {
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(a);
    try text.appendNTimes(a, '(', extra);
    try text.appendSlice(a, "(width > 0px)");
    try text.appendNTimes(a, ')', extra);
    return text.toOwnedSlice(a);
}

test "crash1: container conditions nest to media queries' 128 levels; deeper is invalid, not a crash" {
    try onSmallStack(toTheBound);
}

fn toTheBound() !void {
    const a = testing.allocator;
    for ([_]struct { extra: usize, valid: bool }{
        .{ .extra = 0, .valid = true },
        .{ .extra = 127, .valid = true },
        .{ .extra = 128, .valid = false },
        .{ .extra = 4_000, .valid = false },
    }) |case| {
        const text = try nested(a, case.extra);
        defer a.free(text);
        var list = try css.container_queries.parse(a, text);
        defer if (list) |*l| l.deinit();
        try testing.expectEqual(case.valid, list != null);
    }
}

test "crash1: a deep style() query is bounded the same way" {
    try onSmallStack(deepStyleQuery);
}

fn deepStyleQuery() !void {
    const a = testing.allocator;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(a);
    try text.appendSlice(a, "style(");
    try text.appendNTimes(a, '(', 4_000);
    try text.appendSlice(a, "--x: 1");
    try text.appendNTimes(a, ')', 4_001);
    var list = try css.container_queries.parse(a, text.items);
    defer if (list) |*l| l.deinit();
    try testing.expect(list == null);
}
