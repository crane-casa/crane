//! `--process-per-tab` (GitHub #691): every tab in a process of its own, by Chrome's name for
//! it (content_switches.cc kProcessPerTab). What it does with a page is tested where the
//! processes are (tests/devtools/page_process_test.zig), what a dump prints with it beside
//! the dump's tests (md1_dump_run_test.zig), and the whole program by the release smoke
//! (tools/release/smoke.zig).

const std = @import("std");
const testing = std.testing;
const crane = @import("crane");
const cli = crane.browser_cli;

test "--process-per-tab: off unless it is given, and refused where the platform starts no processes" {
    var bad: []const u8 = "";
    try testing.expect(!(try crane.parseOptions(&.{}, &bad)).process_per_tab);
    const given = crane.parseOptions(&.{ "--process-per-tab", "--remote-debugging-port=0" }, &bad);
    if (comptime cli.page_processes_built_in) try testing.expect((try given).process_per_tab) else try testing.expectError(error.RefusedOption, given);
}

test "--process-per-tab: a Crane that is built with one process for every page says so as it refuses" {
    // (In any build: the words are the same, whoever asks for them.)
    var buffer: [512]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try cli.writeOptionsError(&writer, "crane", error.RefusedOption, "--process-per-tab", "");
    try testing.expect(std.mem.indexOf(u8, writer.buffered(), "crane: --process-per-tab: not supported (this Crane is built to have every page in its one process)") != null);
}

test "pages that are processes of their own share a Profile, whatever the renderer limit says" {
    if (comptime !cli.page_processes_built_in) return error.SkipZigTest;
    var bad: []const u8 = "";
    const options = try crane.parseOptions(&.{ "--process-per-tab", "--renderer-process-limit=1" }, &bad);
    const profile = (try cli.defaultProfile(testing.allocator, options)).?;
    defer profile.release();
    try testing.expectEqual(profile, cli.browserConfigWith(options, null, profile).profile);
}

test "the first process that the program starts is the one that is kept ready, where the system copies it for each tab, and in a run that prints a page the page's own (GitHub #2330)" {
    if (comptime !cli.page_processes_built_in) return error.SkipZigTest;
    for ([_][]const []const u8{ &.{}, &.{"--mcp"}, &.{ "--dump-dom", "about:blank" } }, [_]bool{ true, true, false }) |words, is_kept| {
        var bad: []const u8 = "";
        const options = try crane.parseOptions(words, &bad);
        const program = cli.pageProgram(&options);
        try testing.expectEqual(is_kept, program.keeps_one_ready);
        const process = try program.startFirst();
        defer @TypeOf(program).endProcess(process);
        try testing.expectEqual(is_kept and @import("devtools").remote_renderer.has_copies, process.copier.handle >= 0);
    }
}
