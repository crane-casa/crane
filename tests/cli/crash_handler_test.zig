const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const crash_handler = @import("crash_handler");
const give_up = @import("give_up");
const cli_fixtures = @import("cli_fixtures");

/// Where the banner sends a report (the user, 2026-12-17): Crane takes bug
/// reports in GitHub Discussions, and the Crane team opens each issue from a
/// discussion, so the banner names the discussions, a search of the issues
/// and the Bugs category's new-discussion form - never issues/new.
const discussions = "https://github.com/crane-casa/crane/discussions";
const issues_search = "https://github.com/crane-casa/crane/issues?q=is%3Aissue";
const new_discussion = "https://github.com/crane-casa/crane/discussions/new?category=bugs";

/// `n` copies of `c`, comptime (Zig 0.17 has no `**`).
fn rep(comptime c: u8, comptime n: usize) *const [n]u8 {
    const a: [n]u8 = comptime @splat(c);
    return &a;
}

test "crash_handler: formats panic header with version, sha, build info, and message" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();

    const info: crash_handler.BuildInfo = .{
        .version = "9.8.7",
        .git_sha = "8e14eb4dc",
        .build_mode = "ReleaseSafe",
        .os = "macos",
        .arch = "aarch64",
        .zig_version = "0.17.1-dev",
        .command = "crane --mcp-port=9223 https://example.com",
    };

    try crash_handler.writeHeader(&out.writer, info, .{ .panic = "index out of bounds" });
    const text = out.written();

    try testing.expect(std.mem.indexOf(u8, text, "Crane crashed") != null);
    try testing.expect(std.mem.indexOf(u8, text, "9.8.7") != null);
    try testing.expect(std.mem.indexOf(u8, text, "8e14eb4dc") != null);
    try testing.expect(std.mem.indexOf(u8, text, "ReleaseSafe") != null);
    try testing.expect(std.mem.indexOf(u8, text, "macos") != null);
    try testing.expect(std.mem.indexOf(u8, text, "aarch64") != null);
    try testing.expect(std.mem.indexOf(u8, text, "0.17.1-dev") != null);
    try testing.expect(std.mem.indexOf(u8, text, "Command:    crane --mcp-port=9223 https://example.com") != null);
    try testing.expect(std.mem.indexOf(u8, text, "index out of bounds") != null);
    try testing.expect(std.mem.indexOf(u8, text, "Stack trace:") != null);
}

test "crash_handler: formatCommandLine strips argv0 path, quotes shell chars, redacts secrets, and truncates" {
    var buf: [256]u8 = undefined;

    const basic = crash_handler.formatCommandLine(&buf, &.{
        "/Users/dev/bin/crane",
        "--mcp-port=9223",
        "data:text/html,<script>console.log(\"ran\", 6*7)</script>",
    });
    try testing.expectEqualStrings(
        "crane --mcp-port=9223 'data:text/html,<script>console.log(\"ran\", 6*7)</script>'",
        basic,
    );

    const redacted = crash_handler.formatCommandLine(&buf, &.{
        "/opt/crane",
        "--mcp-token=supersecret",
        "--password",
        "hunter2",
        "--proxy-server=http://alice:pw@proxy.local:8080",
        "https://bob:topsecret@example.com/page",
    });
    try testing.expect(std.mem.indexOf(u8, redacted, "supersecret") == null);
    try testing.expect(std.mem.indexOf(u8, redacted, "hunter2") == null);
    try testing.expect(std.mem.indexOf(u8, redacted, "alice:pw") == null);
    try testing.expect(std.mem.indexOf(u8, redacted, "bob:topsecret") == null);
    try testing.expect(std.mem.indexOf(u8, redacted, "--mcp-token=<redacted>") != null);
    try testing.expect(std.mem.indexOf(u8, redacted, "--password <redacted>") != null);
    try testing.expect(std.mem.indexOf(u8, redacted, "http://<redacted>@proxy.local:8080") != null);
    try testing.expect(std.mem.indexOf(u8, redacted, "https://<redacted>@example.com/page") != null);

    var small: [24]u8 = undefined;
    const trunc = crash_handler.formatCommandLine(&small, &.{
        "/usr/local/bin/crane",
        "--remote-debugging-port=9222",
        "--mcp-port=9223",
    });
    try testing.expect(trunc.len <= small.len);
    try testing.expect(std.mem.endsWith(u8, trunc, " ..."));
}

test "crash_handler: formatCommandLine redacts secret values in a URL's query and fragment" {
    var buf: [1024]u8 = undefined;
    const out = crash_handler.formatCommandLine(&buf, &.{
        "/opt/crane",
        "https://example.com/cb?token=tok123&page=2&access_token=at456&api_key=ak789#id_token=idt000&state=keepme",
        "--url=https://s3.example.com/b/o?X-Amz-Signature=sig111&X-Amz-Credential=cred222&sig=sig333&code=oauth444&key=k555&x=1",
        "http://example.com/plain?a=1&b=2#frag",
    });
    inline for (.{ "tok123", "at456", "ak789", "idt000", "sig111", "cred222", "sig333", "oauth444", "k555" }) |secret| {
        try testing.expect(std.mem.indexOf(u8, out, secret) == null);
    }
    // Names and the rest of the URL stay.
    try testing.expect(std.mem.indexOf(u8, out, "token=<redacted>") != null);
    try testing.expect(std.mem.indexOf(u8, out, "access_token=<redacted>") != null);
    try testing.expect(std.mem.indexOf(u8, out, "#id_token=<redacted>&state=keepme") != null);
    try testing.expect(std.mem.indexOf(u8, out, "page=2") != null);
    try testing.expect(std.mem.indexOf(u8, out, "X-Amz-Signature=<redacted>") != null);
    try testing.expect(std.mem.indexOf(u8, out, "&x=1") != null);
    // A URL with nothing sensitive is untouched.
    try testing.expect(std.mem.indexOf(u8, out, "'http://example.com/plain?a=1&b=2#frag'") != null);
}

test "crash_handler: real SIGTRAP subprocess prints the SIGTRAP banner and GitHub issue URL" {
    const res = try std.process.run(testing.allocator, testing.io, .{
        .argv = &.{ cli_fixtures.crash_fixture, "trap" },
    });
    defer testing.allocator.free(res.stdout);
    defer testing.allocator.free(res.stderr);
    errdefer std.debug.print("\ntrap stderr:\n{s}\n", .{res.stderr});

    try testing.expect(res.term == .signal);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "Crane crashed") != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "SIGTRAP") != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, new_discussion) != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "issues/new") == null);
}

test "crash_handler: real SIGILL subprocess prints the SIGILL banner and GitHub issue URL" {
    const res = try std.process.run(testing.allocator, testing.io, .{
        .argv = &.{ cli_fixtures.crash_fixture, "ill" },
    });
    defer testing.allocator.free(res.stdout);
    defer testing.allocator.free(res.stderr);
    errdefer std.debug.print("\nill stderr:\n{s}\n", .{res.stderr});

    try testing.expect(res.term == .signal);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "Crane crashed") != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "SIGILL") != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, new_discussion) != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "issues/new") == null);
}

test "crash_handler: formats signal header with address and without address" {
    var out1: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out1.deinit();

    const info: crash_handler.BuildInfo = .{
        .version = "9.8.7",
        .git_sha = "abc1234",
        .build_mode = "ReleaseSafe",
        .os = "linux",
        .arch = "x86_64",
        .zig_version = "0.17.1-dev",
    };

    try crash_handler.writeHeader(&out1.writer, info, .{ .signal = .{ .name = "SIGSEGV (Segmentation fault)", .addr = 0x1234 } });
    const text1 = out1.written();
    try testing.expect(std.mem.indexOf(u8, text1, "SIGSEGV (Segmentation fault)") != null);
    try testing.expect(std.mem.indexOf(u8, text1, "0x1234") != null);

    var out2: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out2.deinit();
    try crash_handler.writeHeader(&out2.writer, info, .{ .signal = .{ .name = "SIGABRT (Aborted)", .addr = null } });
    const text2 = out2.written();
    try testing.expect(std.mem.indexOf(u8, text2, "SIGABRT (Aborted)") != null);
    try testing.expect(std.mem.indexOf(u8, text2, "0x") == null);
}

test "crash_handler: the report addresses are the discussions, a search of the issues and the Bugs form" {
    try testing.expectEqualStrings(discussions, crash_handler.discussions_url);
    try testing.expectEqualStrings(issues_search, crash_handler.issues_search_url);
    try testing.expectEqualStrings(new_discussion, crash_handler.new_discussion_url);
}

test "crash_handler: footer sends a report to GitHub Discussions in four steps, never to a new issue or a pull request" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();

    try crash_handler.writeFooter(&out.writer);
    const text = out.written();

    try testing.expect(std.mem.indexOf(u8, text, "copy/paste") != null);
    try testing.expect(std.mem.indexOf(u8, text, "AI agent") != null);
    // First: where reports go, who opens issues, and what never to open.
    try testing.expect(std.mem.indexOf(u8, text, "bug reports in GitHub Discussions") != null);
    try testing.expect(std.mem.indexOf(u8, text, "opens each issue from a discussion") != null);
    try testing.expect(std.mem.indexOf(u8, text, "Do NOT open an issue or a pull request") != null);
    try testing.expect(std.mem.indexOf(u8, text, "Do NOT open an issue or a pull request").? < std.mem.indexOf(u8, text, "  1. ").?);
    // Step 1: search the discussions AND the issues, open and closed.
    try testing.expect(std.mem.indexOf(u8, text, "  1. Search the discussions AND the issues") != null);
    try testing.expect(std.mem.indexOf(u8, text, "open and closed") != null);
    try testing.expect(std.mem.indexOf(u8, text, "cause line") != null);
    try testing.expect(std.mem.indexOf(u8, text, discussions ++ "\n") != null);
    try testing.expect(std.mem.indexOf(u8, text, issues_search ++ "\n") != null);
    // Step 2: a matching closed issue (not planned, released -> upgrade, unreleased -> nightly).
    try testing.expect(std.mem.indexOf(u8, text, "  2. If a matching CLOSED issue") != null);
    try testing.expect(std.mem.indexOf(u8, text, "wontfix") != null);
    try testing.expect(std.mem.indexOf(u8, text, "not planned") != null);
    try testing.expect(std.mem.indexOf(u8, text, "upgrade Crane") != null);
    try testing.expect(std.mem.indexOf(u8, text, "nightly release channel") != null);
    // Step 3: a matching discussion or open issue gets a comment, not a new discussion.
    try testing.expect(std.mem.indexOf(u8, text, "  3. If a matching discussion or OPEN issue") != null);
    try testing.expect(std.mem.indexOf(u8, text, "Do NOT start a new discussion") != null);
    try testing.expect(std.mem.indexOf(u8, text, "comment on that discussion") != null);
    try testing.expect(std.mem.indexOf(u8, text, "an issue links to its discussion") != null);
    // Step 4: otherwise a new discussion in Bugs, with the details.
    try testing.expect(std.mem.indexOf(u8, text, "  4. Otherwise, start a new discussion in Bugs:") != null);
    try testing.expect(std.mem.indexOf(u8, text, new_discussion ++ "\n") != null);
    try testing.expect(std.mem.indexOf(u8, text, "version, build, command, cause") != null);
    try testing.expect(std.mem.indexOf(u8, text, "stack trace") != null);
    try testing.expect(std.mem.indexOf(u8, text, "URL/HTML") != null);
    // Never a new issue: no issues/new address, no "open a new issue".
    try testing.expect(std.mem.indexOf(u8, text, "issues/new") == null);
    try testing.expect(std.mem.indexOf(u8, text, "open a new issue") == null);
    try testing.expect(std.mem.indexOf(u8, text, "file a new issue") == null);
    // The banner's width: no line wider than its 72-column rules.
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        errdefer std.debug.print("line over 72 columns ({d}): '{s}'\n", .{ line.len, line });
        try testing.expect(line.len <= 72);
    }
}

test "crash_handler: real panic subprocess prints banner, version, command, stack trace, and GitHub issue URL" {
    const res = try std.process.run(testing.allocator, testing.io, .{
        .argv = &.{ cli_fixtures.crash_fixture, "panic", "--mcp-port=9223" },
    });
    defer testing.allocator.free(res.stdout);
    defer testing.allocator.free(res.stderr);
    errdefer std.debug.print("\npanic stderr:\n{s}\n", .{res.stderr});

    // Must terminate abnormally (signal or non-zero exit).
    switch (res.term) {
        .exited => |code| try testing.expect(code != 0),
        .signal => {},
        else => {},
    }

    try testing.expect(std.mem.indexOf(u8, res.stderr, "Crane crashed") != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "9.8.7-test") != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "deadbeef0") != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "ReleaseSafe") != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "Command:    cli_crash_fixture panic --mcp-port=9223") != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "intentional crash fixture panic") != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, discussions ++ "\n") != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, issues_search ++ "\n") != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, new_discussion) != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "issues/new") == null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "wontfix") != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "nightly release channel") != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "1.") != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "4.") != null);
    // Symbolized stack trace must reference triggerPanic or crash_fixture.zig.
    try testing.expect(std.mem.indexOf(u8, res.stderr, "triggerPanic") != null or
        std.mem.indexOf(u8, res.stderr, "crash_fixture.zig") != null);
}

test "crash_handler: real SIGABRT subprocess prints signal banner, command, stack trace, and GitHub issue URL" {
    const res = try std.process.run(testing.allocator, testing.io, .{
        .argv = &.{ cli_fixtures.crash_fixture, "abort", "--viewport=1280x720" },
    });
    defer testing.allocator.free(res.stdout);
    defer testing.allocator.free(res.stderr);
    errdefer std.debug.print("\nabort stderr:\n{s}\n", .{res.stderr});

    switch (res.term) {
        .exited => |code| try testing.expect(code != 0),
        .signal => {},
        else => {},
    }

    try testing.expect(std.mem.indexOf(u8, res.stderr, "Crane crashed") != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "9.8.7-test") != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "Command:    cli_crash_fixture abort --viewport=1280x720") != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "SIGABRT") != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, new_discussion) != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "issues/new") == null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "1.") != null);
    try testing.expect(std.mem.indexOf(u8, res.stderr, "4.") != null);
}

test "crash_handler: the Version line names the binary, so a nightly's report says crane-nightly" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try crash_handler.writeHeader(&out.writer, .{ .name = "crane-nightly", .version = "2026-12-03", .git_sha = "abc123def" }, .{ .panic = "x" });
    try testing.expect(std.mem.indexOf(u8, out.written(), "Version:    crane-nightly 2026-12-03 (abc123def)\n") != null);
    out.clearRetainingCapacity();
    try crash_handler.writeHeader(&out.writer, .{ .version = "9.8.7", .git_sha = "abc123def" }, .{ .panic = "x" });
    try testing.expect(std.mem.indexOf(u8, out.written(), "Version:    crane 9.8.7 (abc123def)\n") != null);
}

// ============================================================================
// Lane cli1 (GitHub #113): the crash log. A crash also appends one compact
// entry - a header line, the stack trace, a blank line - to one running log
// per channel, before the stderr banner, so a crash whose stderr nobody keeps
// (an MCP client's pipe) still leaves its record. No banner and no
// issue-reporting text in the log; the banner names the log.
// ============================================================================

const cli1_info: crash_handler.BuildInfo = .{
    .name = "crane-nightly",
    .version = "2026-12-03",
    .git_sha = "4248b0462",
    .build_mode = "ReleaseSafe",
    .os = "macos",
    .arch = "aarch64",
};

test "crash log: a panic's header line names time (UTC), pid, binary, version, commit, build, OS-arch and the message" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    // 2026-12-04T04:31:07Z
    try crash_handler.writeLogHeader(&out.writer, cli1_info, .{ .panic = "index out of bounds: index 5, len 3" }, 1796358667, 48211);
    try testing.expectEqualStrings(
        "2026-12-04T04:31:07Z pid=48211 crane-nightly 2026-12-03 (4248b0462) ReleaseSafe macos-aarch64 panic: index out of bounds: index 5, len 3\n",
        out.written(),
    );
}

test "crash log: a signal's header line names the signal and its address, or no address" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var info = cli1_info;
    info.name = "crane";
    info.os = "linux";
    info.arch = "x86_64";
    try crash_handler.writeLogHeader(&out.writer, info, .{ .signal = .{ .name = "SIGSEGV (Segmentation fault)", .addr = 0x10 } }, 0, 7);
    try testing.expectEqualStrings("1970-01-01T00:00:00Z pid=7 crane 2026-12-03 (4248b0462) ReleaseSafe linux-x86_64 signal: SIGSEGV (Segmentation fault) at 0x10\n", out.written());
    out.clearRetainingCapacity();
    try crash_handler.writeLogHeader(&out.writer, info, .{ .signal = .{ .name = "SIGABRT (Aborted)" } }, 951782400, 7);
    try testing.expectEqualStrings("2000-02-29T00:00:00Z pid=7 crane 2026-12-03 (4248b0462) ReleaseSafe linux-x86_64 signal: SIGABRT (Aborted)\n", out.written());
}

test "crash log: a header stays one line - a panic's later lines follow it indented, each control character a space, and it is capped" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    // Queue 270: an invariant panic's line 2 is its free text (`what`): the
    // header keeps line 1, the log keeps the rest under it, indented - never
    // a line the reporter reads.
    try crash_handler.writeLogHeader(&out.writer, cli1_info, .{ .panic = "line one\nline two\ttab\r\nline three" }, 0, 1);
    try testing.expectStringEndsWith(out.written(), "panic: line one\n    line two tab \n    line three\n");
    try testing.expectEqual(@as(usize, 3), std.mem.count(u8, out.written(), "\n"));

    out.clearRetainingCapacity();
    const long = rep('x', crash_handler.max_log_message_len + 100);
    try crash_handler.writeLogHeader(&out.writer, cli1_info, .{ .panic = long }, 0, 1);
    const tail = out.written()[std.mem.indexOf(u8, out.written(), "panic: ").? + "panic: ".len ..];
    try testing.expectEqual(crash_handler.max_log_message_len + 1, tail.len);
}

/// A log of `count` entries, each a header (a second apart) and `body_lines`
/// trace lines, then a blank line.
fn buildLog(allocator: std.mem.Allocator, count: usize, body_lines: usize) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    errdefer out.deinit();
    for (0..count) |i| {
        try crash_handler.writeLogHeader(&out.writer, cli1_info, .{ .panic = "p" }, @intCast(1796358667 + i), @intCast(i));
        for (0..body_lines) |line| try out.writer.print("/src/x.zig:{d}:1: 0x1234 in frame{d} (crane)\n", .{ line, i });
        try out.writer.writeByte('\n');
    }
    return out.toOwnedSlice();
}

test "crash log: under the cap, the start-up trim keeps everything" {
    const log = try buildLog(testing.allocator, 3, 4);
    defer testing.allocator.free(log);
    try testing.expectEqual(log.len, crash_handler.trimLog(log, crash_handler.log_keep_bytes).len);
}

test "crash log: over the cap, the trim keeps the newest whole entries that fit, cut at a header line" {
    // About 10 KiB an entry: well over 1 MiB in all.
    const log = try buildLog(testing.allocator, 150, 200);
    defer testing.allocator.free(log);
    try testing.expect(log.len > crash_handler.log_size_cap);
    const kept = crash_handler.trimLog(log, crash_handler.log_keep_bytes);
    try testing.expect(kept.len <= crash_handler.log_keep_bytes);
    // It is a suffix that starts at an entry's header...
    try testing.expect(std.mem.endsWith(u8, log, kept));
    try testing.expectStringStartsWith(kept, "2026-12-0");
    try testing.expect(log[log.len - kept.len - 1] == '\n' and log[log.len - kept.len - 2] == '\n');
    // ...holding the newest entry (pid=149), and as many whole entries as
    // fit: one more would not.
    try testing.expect(std.mem.indexOf(u8, kept, "pid=149 ") != null);
    const entries = std.mem.count(u8, kept, " pid=");
    const entry_len = kept.len / entries;
    try testing.expect(kept.len + entry_len > crash_handler.log_keep_bytes);
}

test "crash log: an entry longer than what is kept is kept alone; a log with no entry is emptied" {
    const log = try buildLog(testing.allocator, 2, 13000);
    defer testing.allocator.free(log);
    try testing.expect(log.len > crash_handler.log_size_cap);
    const kept = crash_handler.trimLog(log, 1024);
    try testing.expectStringStartsWith(kept, "2026-12-0");
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, kept, " pid="));
    try testing.expect(std.mem.indexOf(u8, kept, "pid=1 ") != null);

    const junk = try testing.allocator.alloc(u8, crash_handler.log_size_cap + 1);
    defer testing.allocator.free(junk);
    @memset(junk, 'j');
    try testing.expectEqual(@as(usize, 0), crash_handler.trimLog(junk, 1024).len);
}

test "crash log: setCrashLog takes a path once, refuses an empty or too long one" {
    // The process-wide path is the crash handler's; this test leaves it as
    // it found it (none) - no crash happens here.
    try testing.expectEqual(@as(?[]const u8, null), crash_handler.crashLogPath());
    try testing.expect(!crash_handler.setCrashLog(""));
    try testing.expect(!crash_handler.setCrashLog(rep('x', crash_handler.max_log_path_len + 1)));
    try testing.expectEqual(@as(?[]const u8, null), crash_handler.crashLogPath());
}

/// A scratch directory's absolute path, OWNED; `tmp` holds it.
fn scratchPath(tmp: *std.testing.TmpDir) ![:0]u8 {
    return tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
}

fn readLog(path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(testing.io, path, testing.allocator, .limited(1 << 22));
}

/// The log entries' header lines, in order.
fn expectEntry(entry: []const u8, kind: []const u8) !void {
    const header_end = std.mem.indexOfScalar(u8, entry, '\n').?;
    const header = entry[0..header_end];
    try testing.expect(std.mem.indexOf(u8, header, " pid=") == "YYYY-MM-DDTHH:MM:SSZ".len);
    try testing.expect(std.mem.indexOf(u8, header, " cli_crash_fixture 9.8.7-test (deadbeef0) ReleaseSafe ") != null or
        std.mem.indexOf(u8, header, " crane 9.8.7-test (deadbeef0) ReleaseSafe ") != null);
    try testing.expect(std.mem.indexOf(u8, header, kind) != null);
    // The frames follow, as offsets in their modules, and no name of one: those are read when the entry is whole.
    const body = entry[header_end + 1 ..];
    try testing.expect(std.mem.indexOf(u8, body, "\nImages:\n  0 ") != null);
    try testing.expect(std.mem.indexOf(u8, body, "\nFrames:\n  ") != null);
    try testing.expect(std.mem.indexOf(u8, body, "crash_fixture") == null);
    // No empty line inside an entry: a blank line only ever ends one.
    try testing.expect(std.mem.indexOf(u8, body, "\n\n") == null);
    // No banner and no issue-reporting text.
    try testing.expect(std.mem.indexOf(u8, entry, "Crane crashed") == null);
    try testing.expect(std.mem.indexOf(u8, entry, "=====") == null);
    try testing.expect(std.mem.indexOf(u8, entry, "github.com") == null);
    try testing.expect(std.mem.indexOf(u8, entry, "Command:") == null);
}

/// `names` is the second entry of the crash of `entry`: the names of its frames.
fn expectNames(names: []const u8, entry: []const u8) !void {
    try testing.expectEqualStrings(keyOf(entry), keyOf(names));
    try testing.expect(isNames(names));
    try testing.expect(std.mem.indexOf(u8, names, "crash_fixture.zig") != null or std.mem.indexOf(u8, names, "cli_crash_fixture") != null);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, names, " pid="));
}

/// An entry's time and process.
fn keyOf(entry: []const u8) []const u8 {
    const pid = std.mem.indexOf(u8, entry, " pid=") orelse return "";
    return std.mem.sliceTo(entry, '\n')[0 .. std.mem.indexOfAnyPos(u8, entry, pid + 1, " \n") orelse entry.len];
}

fn isNames(entry: []const u8) bool {
    return std.mem.startsWith(u8, entry[keyOf(entry).len..], " trace: ");
}

/// The log's entries: split at the blank lines that end them.
fn entriesOf(allocator: std.mem.Allocator, log: []const u8) ![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    errdefer list.deinit(allocator);
    try testing.expect(std.mem.endsWith(u8, log, "\n\n"));
    var it = std.mem.splitSequence(u8, log[0 .. log.len - 2], "\n\n");
    while (it.next()) |e| try list.append(allocator, e);
    return list.toOwnedSlice(allocator);
}

test "crash log: a real panic and a real SIGABRT each append one entry, and the banner names the log" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try scratchPath(&tmp);
    defer testing.allocator.free(dir);
    const log_path = try std.fs.path.join(testing.allocator, &.{ dir, "crashes.log" });
    defer testing.allocator.free(log_path);
    const flag = try std.fmt.allocPrint(testing.allocator, "--crash-log={s}", .{log_path});
    defer testing.allocator.free(flag);

    for ([_][]const u8{ "panic", "abort" }) |mode| {
        const res = try std.process.run(testing.allocator, testing.io, .{ .argv = &.{ cli_fixtures.crash_fixture, mode, flag } });
        defer testing.allocator.free(res.stdout);
        defer testing.allocator.free(res.stderr);
        errdefer std.debug.print("\n{s} stderr:\n{s}\n", .{ mode, res.stderr });
        try testing.expect(std.mem.indexOf(u8, res.stderr, "Crane crashed") != null);
        const line = try std.fmt.allocPrint(testing.allocator, "Crash log:  {s}\n", .{log_path});
        defer testing.allocator.free(line);
        try testing.expect(std.mem.indexOf(u8, res.stderr, line) != null);
    }

    const log = try readLog(log_path);
    defer testing.allocator.free(log);
    errdefer std.debug.print("\nlog:\n{s}\n", .{log});
    const entries = try entriesOf(testing.allocator, log);
    defer testing.allocator.free(entries);
    try testing.expectEqual(@as(usize, 4), entries.len);
    try expectEntry(entries[0], "panic: intentional crash fixture panic");
    try expectNames(entries[1], entries[0]);
    try expectEntry(entries[2], "signal: SIGABRT (Aborted)");
    try expectNames(entries[3], entries[2]);

    // The file is its owner's alone.
    const st = try std.Io.Dir.cwd().statFile(testing.io, log_path, .{});
    try testing.expectEqual(@as(u32, 0o600), @as(u32, @intCast(st.permissions.toMode() & 0o777)));
}

test "crash log: a crash with stderr closed still writes its entry" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try scratchPath(&tmp);
    defer testing.allocator.free(dir);
    const log_path = try std.fs.path.join(testing.allocator, &.{ dir, "crashes.log" });
    defer testing.allocator.free(log_path);
    const flag = try std.fmt.allocPrint(testing.allocator, "--crash-log={s}", .{log_path});
    defer testing.allocator.free(flag);

    const res = try std.process.run(testing.allocator, testing.io, .{ .argv = &.{ cli_fixtures.crash_fixture, "panic-stderr-closed", flag } });
    defer testing.allocator.free(res.stdout);
    defer testing.allocator.free(res.stderr);
    try testing.expect(res.term != .exited or res.term.exited != 0);
    try testing.expectEqual(@as(usize, 0), res.stderr.len);

    const log = try readLog(log_path);
    defer testing.allocator.free(log);
    errdefer std.debug.print("\nlog:\n{s}\n", .{log});
    const entries = try entriesOf(testing.allocator, log);
    defer testing.allocator.free(entries);
    try testing.expectEqual(@as(usize, 2), entries.len);
    try expectEntry(entries[0], "panic: intentional crash fixture panic");
    try expectNames(entries[1], entries[0]);
}

test "crash log: a crash whose stderr pipe's reader has gone (an MCP client that exited) still writes its entry" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try scratchPath(&tmp);
    defer testing.allocator.free(dir);
    const log_path = try std.fs.path.join(testing.allocator, &.{ dir, "crashes.log" });
    defer testing.allocator.free(log_path);
    const flag = try std.fmt.allocPrint(testing.allocator, "--crash-log={s}", .{log_path});
    defer testing.allocator.free(flag);

    var child = try std.process.spawn(testing.io, .{
        .argv = &.{ cli_fixtures.crash_fixture, "panic-after-stdin", flag },
        .stdin = .pipe,
        .stdout = .ignore,
        .stderr = .pipe,
    });
    // The reader goes first; then the fixture is told to crash.
    child.stderr.?.close(testing.io);
    child.stderr = null;
    child.stdin.?.close(testing.io);
    child.stdin = null;
    const term = try child.wait(testing.io);
    try testing.expect(term != .exited or term.exited != 0);

    const log = try readLog(log_path);
    defer testing.allocator.free(log);
    errdefer std.debug.print("\nlog:\n{s}\n", .{log});
    const entries = try entriesOf(testing.allocator, log);
    defer testing.allocator.free(entries);
    try testing.expectEqual(@as(usize, 2), entries.len);
    try expectEntry(entries[0], "panic: intentional crash fixture panic");
    try expectNames(entries[1], entries[0]);
}

// ============================================================================
// Chrome's crash model (queue 268a, 270; [ruling infra1-6], -7, -8)
// ============================================================================

test "crash_handler (268a): the banner names the program's build ID" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var info = cli1_info;
    info.build_id = "4c4c44c2555531441a2e1234567890ab";
    try crash_handler.writeHeader(&out.writer, info, .{ .panic = "p" });
    try testing.expect(std.mem.indexOf(u8, out.written(), "\nBuild ID:   4c4c44c2555531441a2e1234567890ab\n") != null);
}

/// A build ID of `len` bytes counting up from `first`.
fn testImage(start: usize, size: usize, first: u8, len: u8, crane: bool) crash_handler.Image {
    var image: crash_handler.Image = .{ .start = start, .size = size, .format = .macho, .crane = crane, .build_id_len = len };
    for (0..len) |i| image.build_id[i] = first +% @as(u8, @intCast(i));
    return image;
}

test "crash log (268a): Images lists the modules the frames reach, re-indexed in the order they are reached; Frames gives each frame's module and offset inside it, never an address" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    const images = [_]crash_handler.Image{
        testImage(0x1000_0000, 0x4000, 0xa0, 16, false), // reached by no frame
        testImage(0x2000_0000, 0x10000, 0x01, 16, true),
        testImage(0x3000_0000, 0x2000, 0xf0, 16, false),
    };
    try crash_handler.writeModuleSections(&out.writer, &images, "aarch64", &.{ 0x2000_0010, 0x3000_0020, 0x2000_0030, 0x5 });
    try testing.expectEqualStrings(
        \\Images:
        \\  0 macho aarch64 0102030405060708090a0b0c0d0e0f10 0x10000 crane
        \\  1 macho aarch64 f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff 0x2000 system
        \\Frames:
        \\  0 0x10
        \\  1 0x20
        \\  0 0x30
        \\  - ?
        \\
    , out.written());
    // An ELF image's 20-byte build ID is written whole.
    out.clearRetainingCapacity();
    var elf = testImage(0x40_0000, 0x1000, 0x10, 20, true);
    elf.format = .elf;
    try crash_handler.writeModuleSections(&out.writer, &.{elf}, "x86_64", &.{0x40_0ff0});
    try testing.expectEqualStrings("Images:\n  0 elf x86_64 101112131415161718191a1b1c1d1e1f20212223 0x1000 crane\nFrames:\n  0 0xff0\n", out.written());
}

test "crash log (270): the Context line's thread is a role from an allowlist, never the thread's own name" {
    const cases = [_]struct { []const u8, bool, []const u8 }{
        .{ "crane-browser", false, "browser" },
        .{ "crane-network", false, "network" },
        .{ "crane-storage", false, "storage" },
        .{ "devtools", false, "devtools" },
        .{ "devtools-read", false, "devtools" },
        .{ "mcp-http-conn", false, "devtools" },
        .{ "crane-worker", false, "worker" },
        .{ "crane-nightly", true, "main" },
        .{ "crane-browser", true, "main" },
        .{ "crane-browserX", false, "other" },
        .{ "alice-secret", false, "other" },
        .{ "", false, "other" },
    };
    for (cases) |case| try testing.expectEqualStrings(case[2], crash_handler.roleOfThreadName(case[0], case[1]));
}

test "crash log (270): uptime and open tabs are sent as buckets" {
    const s = std.time.ns_per_s;
    const uptimes = [_]struct { u64, []const u8 }{
        .{ 0, "lt10s" },        .{ 10 * s - 1, "lt10s" },     .{ 10 * s, "lt1m" },   .{ 59 * s, "lt1m" },
        .{ 60 * s, "lt10m" },   .{ 3599 * s, "lt1h" },        .{ 3600 * s, "lt1d" }, .{ 86399 * s, "lt1d" },
        .{ 86400 * s, "ge1d" }, .{ 400 * 86400 * s, "ge1d" },
    };
    for (uptimes) |u| try testing.expectEqualStrings(u[1], crash_handler.uptimeBucket(u[0]));
    const tabs = [_]struct { u32, []const u8 }{ .{ 0, "0" }, .{ 1, "1" }, .{ 2, "2-4" }, .{ 4, "2-4" }, .{ 5, "5-9" }, .{ 9, "5-9" }, .{ 10, "10+" }, .{ 4000, "10+" } };
    for (tabs) |t| try testing.expectEqualStrings(t[1], crash_handler.tabsBucket(t[0]));
}

test "crash log (270): the Context line" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try crash_handler.writeContextLine(&out.writer, .{ .entry = .cli, .thread = "main", .uptime_ns = 5 * std.time.ns_per_s, .tabs = 3 });
    try testing.expectEqualStrings("Context: entry=cli thread=main uptime=lt10s tabs=2-4\n", out.written());
    out.clearRetainingCapacity();
    // A process whose front end set no entry (a test fixture) says none.
    try crash_handler.writeContextLine(&out.writer, .{ .thread = "worker", .uptime_ns = 2 * 86400 * std.time.ns_per_s, .tabs = 12 });
    try testing.expectEqualStrings("Context: thread=worker uptime=ge1d tabs=10+\n", out.written());
}

/// The build ID a program file carries, lower-case hex: a Mach-O's LC_UUID
/// or an ELF's NT_GNU_BUILD_ID note, read from the file on disk (the handler
/// reads the image mapped in memory). OWNED; null when it has none.
fn fileBuildId(allocator: std.mem.Allocator, bytes: []const u8) !?[]u8 {
    const le = std.builtin.Endian.little;
    if (bytes.len >= 32 and std.mem.readInt(u32, bytes[0..4], le) == 0xfeedfacf) {
        const ncmds = std.mem.readInt(u32, bytes[16..20], le);
        var off: usize = 32;
        for (0..ncmds) |_| {
            const cmd = std.mem.readInt(u32, bytes[off..][0..4], le);
            const size = std.mem.readInt(u32, bytes[off + 4 ..][0..4], le);
            if (cmd == 0x1b) return try std.fmt.allocPrint(allocator, "{x}", .{bytes[off + 8 .. off + 24]});
            off += size;
        }
        return null;
    }
    if (bytes.len >= 64 and std.mem.eql(u8, bytes[0..4], "\x7fELF") and bytes[4] == 2) {
        const phoff: usize = @intCast(std.mem.readInt(u64, bytes[32..40], le));
        const phentsize = std.mem.readInt(u16, bytes[54..56], le);
        const phnum = std.mem.readInt(u16, bytes[56..58], le);
        for (0..phnum) |i| {
            const ph = bytes[phoff + i * phentsize ..];
            if (std.mem.readInt(u32, ph[0..4], le) != 4) continue; // PT_NOTE
            const offset: usize = @intCast(std.mem.readInt(u64, ph[8..16], le));
            const filesz: usize = @intCast(std.mem.readInt(u64, ph[32..40], le));
            var n = offset;
            while (n + 12 <= offset + filesz) {
                const namesz = std.mem.readInt(u32, bytes[n..][0..4], le);
                const descsz = std.mem.readInt(u32, bytes[n + 4 ..][0..4], le);
                const kind = std.mem.readInt(u32, bytes[n + 8 ..][0..4], le);
                const name_at = n + 12;
                const desc_at = name_at + std.mem.alignForward(usize, namesz, 4);
                if (kind == 3 and namesz == 4 and std.mem.eql(u8, bytes[name_at .. name_at + 4], "GNU\x00")) {
                    return try std.fmt.allocPrint(allocator, "{x}", .{bytes[desc_at .. desc_at + descsz]});
                }
                n = desc_at + std.mem.alignForward(usize, descsz, 4);
            }
        }
    }
    return null;
}

/// The lines of an entry's section (`Images:`, `Frames:`): each indented
/// line after its heading, without the indent.
fn sectionLines(allocator: std.mem.Allocator, entry: []const u8, heading: []const u8) ![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    errdefer list.deinit(allocator);
    var lines = std.mem.splitScalar(u8, entry, '\n');
    var inside = false;
    while (lines.next()) |l| {
        if (inside) {
            if (!std.mem.startsWith(u8, l, "  ")) break;
            try list.append(allocator, l[2..]);
        } else if (std.mem.eql(u8, l, heading)) inside = true;
    }
    return list.toOwnedSlice(allocator);
}

/// Run the crash fixture in `mode` with its crash log at `log_path`.
fn runFixture(mode: []const u8, log_path: []const u8) !std.process.RunResult {
    const flag = try std.fmt.allocPrint(testing.allocator, "--crash-log={s}", .{log_path});
    defer testing.allocator.free(flag);
    return std.process.run(testing.allocator, testing.io, .{ .argv = &.{ cli_fixtures.crash_fixture, mode, flag } });
}

test "crash log (268a): an entry lists the fixture's own module with the build ID its file carries, and its frames as offsets inside it" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try scratchPath(&tmp);
    defer testing.allocator.free(dir);
    const log_path = try std.fs.path.join(testing.allocator, &.{ dir, "crashes.log" });
    defer testing.allocator.free(log_path);
    const res = try runFixture("panic", log_path);
    testing.allocator.free(res.stdout);
    testing.allocator.free(res.stderr);

    const log = try readLog(log_path);
    defer testing.allocator.free(log);
    errdefer std.debug.print("\nlog:\n{s}\n", .{log});
    const images = try sectionLines(testing.allocator, log, "Images:");
    defer testing.allocator.free(images);
    const frames = try sectionLines(testing.allocator, log, "Frames:");
    defer testing.allocator.free(frames);
    // The fixture's own module: its build ID is the one its file carries.
    const file = try std.Io.Dir.cwd().readFileAlloc(testing.io, cli_fixtures.crash_fixture, testing.allocator, .limited(512 << 20));
    defer testing.allocator.free(file);
    const want_id = (try fileBuildId(testing.allocator, file)) orelse return error.FixtureHasNoBuildId;
    defer testing.allocator.free(want_id);
    var crane_index: ?[]const u8 = null;
    var crane_size: u64 = 0;
    for (images) |line| {
        var words = std.mem.splitScalar(u8, line, ' ');
        const index = words.next().?;
        const format = words.next().?;
        const arch = words.next().?;
        const id = words.next().?;
        const size = words.next().?;
        const owner = words.next().?;
        if (!std.mem.eql(u8, owner, "crane")) continue;
        try testing.expectEqualStrings(if (builtin.os.tag.isDarwin()) "macho" else "elf", format);
        try testing.expectEqualStrings(@tagName(builtin.cpu.arch), arch);
        try testing.expectEqualStrings(want_id, id);
        crane_index = index;
        crane_size = try std.fmt.parseInt(u64, size[2..], 16);
    }
    const ci = crane_index orelse return error.NoCraneImage;
    // Its frames: offsets inside it (the panicking function's, at least).
    var inside: usize = 0;
    for (frames) |line| {
        var words = std.mem.splitScalar(u8, line, ' ');
        if (!std.mem.eql(u8, words.next().?, ci)) continue;
        const offset = try std.fmt.parseInt(u64, words.next().?[2..], 16);
        try testing.expect(offset < crane_size);
        inside += 1;
    }
    try testing.expect(inside >= 2);
    // The sections come before the symbolized trace, which stays as it was.
    try testing.expect(std.mem.indexOf(u8, log, "Frames:").? < std.mem.indexOf(u8, log, "crash_fixture.zig").?);
}

test "a crash in the system's memcpy: the log and the trace name the function that asked for the copy, right behind it (GitHub #1220)" {
    for ([_][]const u8{ "copy-few", "copy-many" }) |mode| {
        errdefer std.debug.print("{s}\n", .{mode});
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        const dir = try scratchPath(&tmp);
        defer testing.allocator.free(dir);
        const log_path = try std.fs.path.join(testing.allocator, &.{ dir, "crashes.log" });
        defer testing.allocator.free(log_path);
        const res = try runFixture(mode, log_path);
        defer testing.allocator.free(res.stdout);
        defer testing.allocator.free(res.stderr);
        const log = try readLog(log_path);
        defer testing.allocator.free(log);
        errdefer std.debug.print("\nlog:\n{s}\nstderr:\n{s}\n", .{ log, res.stderr });
        const images = try sectionLines(testing.allocator, log, "Images:");
        defer testing.allocator.free(images);
        const frames = try sectionLines(testing.allocator, log, "Frames:");
        defer testing.allocator.free(frames);
        const own = for (images) |line| {
            if (std.mem.endsWith(u8, line, " crane")) break line[0..std.mem.indexOfScalar(u8, line, ' ').?];
        } else return error.NoCraneImage;
        // The fault is not in the program: it has no memcpy.
        try testing.expect(frames.len >= 2);
        try testing.expect(!std.mem.eql(u8, own, std.mem.sliceTo(frames[0], ' ')));
        try testing.expectEqualStrings(own, std.mem.sliceTo(frames[1], ' '));
        for ([_][]const u8{ log, res.stderr }) |text| try testing.expect(std.mem.indexOf(u8, text, "copyToNowhere") != null);
    }
}

test "a program without debug information (1453): its trace says which program it is of and where that was loaded" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try scratchPath(&tmp);
    defer testing.allocator.free(dir);
    const log_path = try std.fs.path.join(testing.allocator, &.{ dir, "crashes.log" });
    defer testing.allocator.free(log_path);
    const file = try std.Io.Dir.cwd().readFileAlloc(testing.io, cli_fixtures.stripped_crash_fixture, testing.allocator, .limited(512 << 20));
    defer testing.allocator.free(file);
    const id = (try fileBuildId(testing.allocator, file)) orelse return error.FixtureHasNoBuildId;
    defer testing.allocator.free(id);

    // How long its image is: the entry of a crash of it says so.
    const size = size: {
        // Who reads the trace is told how to have names in it; a program that has them
        // says nothing of it.
        const named = try runFixture("panic", log_path);
        defer testing.allocator.free(named.stdout);
        defer testing.allocator.free(named.stderr);
        try testing.expect(std.mem.indexOf(u8, named.stderr, option_for_names) == null);
        try tmp.dir.deleteFile(testing.io, "crashes.log");
        const crash = try runStripped("panic", log_path);
        defer testing.allocator.free(crash.stdout);
        defer testing.allocator.free(crash.stderr);
        try testing.expect(std.mem.indexOf(u8, crash.stderr, option_for_names) != null);
        const log = try readLog(log_path);
        defer testing.allocator.free(log);
        const images = try sectionLines(testing.allocator, log, "Images:");
        defer testing.allocator.free(images);
        for (images) |line| if (std.mem.endsWith(u8, line, " crane")) {
            const words = line[0 .. line.len - " crane".len];
            break :size try std.fmt.parseInt(u64, words[std.mem.findLast(u8, words, " 0x").? + 3 ..], 16);
        };
        return error.NoCraneImage;
    };
    for ([_][]const u8{ "tool-fault", "tool-panic" }) |mode| {
        const crash = try runStripped(mode, log_path);
        defer testing.allocator.free(crash.stdout);
        defer testing.allocator.free(crash.stderr);
        errdefer std.debug.print("\n{s}:\n{s}\n", .{ mode, crash.stderr });
        try testing.expect(std.mem.indexOf(u8, crash.stderr, option_for_names) != null);
        const start = std.mem.indexOf(u8, crash.stderr, "Program: ") orelse return error.NoSuchLine;
        const line = std.mem.sliceTo(crash.stderr[start..], '\n');
        const says = try std.fmt.allocPrint(testing.allocator, "Program: {s} {t} {s} loaded at 0x", .{ if (builtin.os.tag.isDarwin()) "macho" else "elf", builtin.cpu.arch, id });
        defer testing.allocator.free(says);
        try testing.expectStringStartsWith(line, says);
        const loaded_at = try std.fmt.parseInt(u64, line[says.len..], 16);
        // The trace after it: the function that crashed and main are frames inside the program.
        var inside: usize = 0;
        var lines = std.mem.splitScalar(u8, crash.stderr[start..], '\n');
        while (lines.next()) |frame| {
            const at = std.mem.indexOf(u8, frame, ": 0x") orelse continue;
            const address = std.fmt.parseInt(u64, std.mem.sliceTo(frame[at + 4 ..], ' '), 16) catch continue;
            if (address >= loaded_at and address - loaded_at < size) inside += 1;
        }
        try testing.expect(inside >= 2);
    }
}

const option_for_names = "-Dstrip-programs=false";

fn runStripped(mode: []const u8, log_path: []const u8) !std.process.RunResult {
    const log_flag = try std.fmt.allocPrint(testing.allocator, "--crash-log={s}", .{log_path});
    defer testing.allocator.free(log_flag);
    return std.process.run(testing.allocator, testing.io, .{ .argv = &.{ cli_fixtures.stripped_crash_fixture, mode, log_flag } });
}

test "a program without debug information (1453): one with it names the frames of its crash log entry and of its trace, if the two have the same code, and else says so" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try scratchPath(&tmp);
    defer testing.allocator.free(dir);
    const log_path = try std.fs.path.join(testing.allocator, &.{ dir, "crashes.log" });
    defer testing.allocator.free(log_path);
    const trace_path = try std.fs.path.join(testing.allocator, &.{ dir, "trace.txt" });
    defer testing.allocator.free(trace_path);
    const crashed_flag = try std.fmt.allocPrint(testing.allocator, "--crashed={s}", .{cli_fixtures.stripped_crash_fixture});
    defer testing.allocator.free(crashed_flag);

    // The CLI's crash, by its log; the pool tools' fault and panic, by what they write.
    const Case = struct { mode: []const u8, function: []const u8, by_log: bool = false };
    for ([_]Case{
        .{ .mode = "panic", .function = "triggerPanic", .by_log = true },
        .{ .mode = "tool-fault", .function = "triggerNullRead" },
        .{ .mode = "tool-panic", .function = "triggerToolPanic" },
    }) |case| {
        const crash = try runStripped(case.mode, log_path);
        defer testing.allocator.free(crash.stdout);
        defer testing.allocator.free(crash.stderr);
        errdefer std.debug.print("\n{s}:\n{s}\n", .{ case.mode, crash.stderr });
        try testing.expect(std.mem.indexOf(u8, crash.stderr, case.function) == null);
        if (!case.by_log) try tmp.dir.writeFile(testing.io, .{ .sub_path = "trace.txt", .data = crash.stderr });

        const told = try std.process.run(testing.allocator, testing.io, .{ .argv = &.{ cli_fixtures.crash_lines, cli_fixtures.crash_fixture, crashed_flag, if (case.by_log) log_path else trace_path } });
        defer testing.allocator.free(told.stdout);
        defer testing.allocator.free(told.stderr);
        errdefer std.debug.print("\ncrash_lines:\n{s}{s}\n", .{ told.stdout, told.stderr });
        // The compiler gives its optimizer other code to start from where there is
        // no debug information to write. x86-64 Linux's two fixtures come out the
        // same all the same, those of macOS and of arm64 Linux do not: then no name
        // is right, and none is given.
        const other_code = std.mem.indexOf(u8, told.stderr, "crash-symbols: the machine code of ") != null;
        if (builtin.os.tag == .linux and builtin.cpu.arch == .x86_64) try testing.expect(!other_code);
        if (other_code) {
            try testing.expectEqualStrings("", told.stdout);
            continue;
        }
        try testing.expect(std.mem.indexOf(u8, told.stdout, case.function) != null);
        try testing.expect(std.mem.indexOf(u8, told.stdout, "crash_fixture.zig:") != null);

        // Of another program's crash it says nothing: the program with the names alone is none that crashed.
        const refused = try std.process.run(testing.allocator, testing.io, .{ .argv = &.{ cli_fixtures.crash_lines, cli_fixtures.crash_fixture, if (case.by_log) log_path else trace_path } });
        defer testing.allocator.free(refused.stdout);
        defer testing.allocator.free(refused.stderr);
        try testing.expectEqualStrings("", refused.stdout);
        try testing.expect(std.mem.indexOf(u8, refused.stderr, "--crashed=") != null);
    }
}

test "crash log (51): a frame that repeats is said once, with how often, and the frames below it are there" {
    // V8's build 2 had no unwind table on arm64 Macs: a trace that met it
    // said one frame ten thousand times, on stderr and in the log.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try scratchPath(&tmp);
    defer testing.allocator.free(dir);
    const log_path = try std.fs.path.join(testing.allocator, &.{ dir, "crashes.log" });
    defer testing.allocator.free(log_path);
    const res = try runFixture("recursion", log_path);
    defer testing.allocator.free(res.stdout);
    defer testing.allocator.free(res.stderr);
    const log = try readLog(log_path);
    defer testing.allocator.free(log);
    errdefer std.debug.print("\nstderr:\n{s}\nlog:\n{s}\n", .{ res.stderr, log });

    for ([_][]const u8{ res.stderr, log }) |text| {
        const trace = text[std.mem.indexOf(u8, text, "Stack trace:") orelse 0 ..];
        // The first call, and the call that all the others are.
        try testing.expect(std.mem.count(u8, trace, " in recurse (") <= 3);
        try testing.expect(std.mem.indexOf(u8, trace, "(the frame above 29") != null);
        const last = std.mem.findLast(u8, trace, " in recurse (") orelse return error.NoFrameOfIt;
        try testing.expect(std.mem.indexOfPos(u8, trace, last, " in main (") != null);
    }
    // The two lists of offsets, for the reader of an entry and for a person.
    const frames = try sectionLines(testing.allocator, log, "Frames:");
    defer testing.allocator.free(frames);
    const offsets = try sectionLines(testing.allocator, res.stderr, "Module offsets:");
    defer testing.allocator.free(offsets);
    for ([_][]const []const u8{ frames, offsets }) |lines| {
        try testing.expect(lines.len > 4);
        for (lines[2..], 2..) |line, i| try testing.expect(!std.mem.eql(u8, line, lines[i - 1]) or !std.mem.eql(u8, line, lines[i - 2]));
    }
}

test "crash_handler (51): the banner says which check of the engine's failed, before the trace" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try scratchPath(&tmp);
    defer testing.allocator.free(dir);
    // The list lies beside the program, so the program is a copy.
    const program = try std.fs.path.join(testing.allocator, &.{ dir, "fixture" });
    defer testing.allocator.free(program);
    try std.Io.Dir.cwd().copyFile(cli_fixtures.crash_fixture, tmp.dir, "fixture", testing.io, .{});
    const symbol = if (builtin.os.tag.isDarwin()) "_crane_fixture_check" else "crane_fixture_check";
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "v8-checks.tsv", .data = symbol ++ "\t4\n\t0x0\tsrc/some/file.cc:51\tCHECK(the_engine_is_well);\t\n" });

    const res = try std.process.run(testing.allocator, testing.io, .{ .argv = &.{ program, "check" } });
    defer testing.allocator.free(res.stdout);
    defer testing.allocator.free(res.stderr);
    errdefer std.debug.print("\nstderr:\n{s}\n", .{res.stderr});
    const said = std.mem.indexOf(u8, res.stderr, "A check of the JavaScript engine's failed: src/some/file.cc:51: CHECK(the_engine_is_well);") orelse return error.NoSuchLine;
    try testing.expect(said < (std.mem.indexOf(u8, res.stderr, "Stack trace:") orelse return error.NoTrace));
}

test "crash log (270): an entry's Context line names how the process started, its thread, its uptime and its open tabs" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try scratchPath(&tmp);
    defer testing.allocator.free(dir);
    const log_path = try std.fs.path.join(testing.allocator, &.{ dir, "crashes.log" });
    defer testing.allocator.free(log_path);
    // The fixture says it is the CLI and opens three tabs, then panics on
    // its main thread, and a second time on a thread named crane-network.
    for ([_][]const u8{ "panic-context", "panic-network-thread" }) |mode| {
        const res = try runFixture(mode, log_path);
        testing.allocator.free(res.stdout);
        testing.allocator.free(res.stderr);
    }
    const log = try readLog(log_path);
    defer testing.allocator.free(log);
    errdefer std.debug.print("\nlog:\n{s}\n", .{log});
    const entries = try entriesOf(testing.allocator, log);
    defer testing.allocator.free(entries);
    try testing.expectEqual(@as(usize, 4), entries.len);
    try testing.expect(std.mem.indexOf(u8, entries[0], "\nContext: entry=cli thread=main uptime=lt10s tabs=2-4\n") != null);
    try testing.expect(std.mem.indexOf(u8, entries[2], "\nContext: entry=cli thread=network uptime=lt10s tabs=0\n") != null);
}

test "crash log (270): eight crashes at once leave eight whole entries, none inside another" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try scratchPath(&tmp);
    defer testing.allocator.free(dir);
    const log_path = try std.fs.path.join(testing.allocator, &.{ dir, "crashes.log" });
    defer testing.allocator.free(log_path);
    const flag = try std.fmt.allocPrint(testing.allocator, "--crash-log={s}", .{log_path});
    defer testing.allocator.free(flag);
    var children: [8]std.process.Child = undefined;
    for (&children) |*child| {
        child.* = try std.process.spawn(testing.io, .{ .argv = &.{ cli_fixtures.crash_fixture, "panic", flag }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore });
    }
    for (&children) |*child| _ = try child.wait(testing.io);
    const log = try readLog(log_path);
    defer testing.allocator.free(log);
    errdefer std.debug.print("\nlog:\n{s}\n", .{log});
    const entries = try entriesOf(testing.allocator, log);
    defer testing.allocator.free(entries);
    // Each has its names somewhere behind it.
    try testing.expectEqual(@as(usize, 16), entries.len);
    var crashes: usize = 0;
    for (entries, 1..) |entry, after| {
        // One header per entry: another crash's never lands inside it.
        try testing.expectEqual(@as(usize, 1), std.mem.count(u8, entry, " pid="));
        if (isNames(entry)) continue;
        crashes += 1;
        try expectEntry(entry, "panic: intentional crash fixture panic");
        for (entries[after..]) |names| {
            if (!std.mem.eql(u8, keyOf(names), keyOf(entry))) continue;
            try expectNames(names, entry);
            break;
        } else return error.NoNames;
    }
    try testing.expectEqual(@as(usize, 8), crashes);
}

test "crash log (270): the wait for a locked log ends after 5 s in which it did not grow, and after 30 s whatever it does" {
    const pause = crash_handler.log_lock_retry_ms;
    // One that stands still with the lock, stopped in a debugger.
    var idle: crash_handler.LogWait = .{};
    var pauses: u32 = 0;
    while (!idle.isOver(1000)) pauses += 1;
    try testing.expectEqual(@as(u32, 5000 / pause), pauses);
    // One that writes now and then has 5 s more each time.
    var slow: crash_handler.LogWait = .{};
    pauses = 0;
    while (!slow.isOver(if (pauses < 4000 / pause) 1000 else 1001)) pauses += 1;
    try testing.expectEqual(@as(u32, 9000 / pause), pauses);
    // And one that never ends is not waited for without a bound.
    var busy: crash_handler.LogWait = .{};
    pauses = 0;
    while (!busy.isOver(pauses)) pauses += 1;
    try testing.expectEqual(@as(u32, 30_000 / pause), pauses);
}

test "crash log (270): a crash waits for another that is still writing its entry, however long that one has to share its processor" {
    // The entry's symbols are read under the lock: a tenth of a second of work, and a second or more of the clock on a
    // busy machine. Behind seven others the wait was over before its turn, and the entry went into another's middle.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try scratchPath(&tmp);
    defer testing.allocator.free(dir);
    const log_path = try std.fs.path.joinZ(testing.allocator, &.{ dir, "crashes.log" });
    defer testing.allocator.free(log_path);
    const flag = try std.fmt.allocPrint(testing.allocator, "--crash-log={s}", .{log_path});
    defer testing.allocator.free(flag);
    const fd = std.c.open(log_path, .{ .ACCMODE = .WRONLY, .APPEND = true, .CREAT = true, .CLOEXEC = true }, @as(c_uint, 0o600));
    try testing.expect(fd >= 0);
    var lock = std.mem.zeroes(std.c.Flock);
    lock.type = std.c.F.WRLCK;
    lock.whence = std.c.SEEK.SET;
    try testing.expectEqual(@as(c_int, 0), std.c.fcntl(fd, std.c.F.SETLK, &lock));

    var child = try std.process.spawn(testing.io, .{ .argv = &.{ cli_fixtures.crash_fixture, "panic", flag }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore });
    // This process is the other crash: a byte at a time, for more pauses than a crash waits for one that writes nothing.
    const pauses = 3 * crash_handler.log_lock_wait_ms / 2 / 100;
    for (0..pauses) |_| {
        try testing.expectEqual(@as(isize, 1), std.c.write(fd, "x", 1));
        const pause: std.c.timespec = .{ .sec = 0, .nsec = 100 * std.time.ns_per_ms };
        _ = std.c.nanosleep(&pause, null);
    }
    try testing.expectEqual(@as(isize, 2), std.c.write(fd, "\n\n", 2));
    _ = std.c.close(fd);
    _ = try child.wait(testing.io);

    const log = try readLog(log_path);
    defer testing.allocator.free(log);
    errdefer std.debug.print("\nlog:\n{s}\n", .{log});
    const entries = try entriesOf(testing.allocator, log);
    defer testing.allocator.free(entries);
    try testing.expectEqual(@as(usize, 3), entries.len);
    try testing.expectEqual(@as(usize, pauses), std.mem.count(u8, entries[0], "x"));
    try testing.expectEqual(@as(usize, pauses), entries[0].len);
    try expectEntry(entries[1], "panic: intentional crash fixture panic");
    try expectNames(entries[2], entries[1]);
}

test "crash log (2155): a trace that is longer than its room is cut at a line, and says so" {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    const key = "2026-12-31T12:00:00Z pid=7";
    try crash_handler.writeNames(&out.writer, key, "one.zig:1:2: 0x1 in one\n\ntwo.zig:3:4: 0x2 in t", true);
    try testing.expectEqualStrings(key ++ " trace: the names of its frames\none.zig:1:2: 0x1 in one\n(the trace is longer, and is cut here: the entry has all frames)\n", out.written());
    out.clearRetainingCapacity();
    try crash_handler.writeNames(&out.writer, key, "one.zig:1:2: 0x1 in one\n", false);
    try testing.expectEqualStrings(key ++ " trace: the names of its frames\none.zig:1:2: 0x1 in one\n", out.written());
}

test "crash log (270): a crash waits about 5 s for a crashes.log that another process holds locked and writes nothing to, never 30, then writes its entry" {
    // The bound is the handler's count of 50 ms tries (lockLog: `waited`
    // counts the tries, not the host's time), pinned here; the run below
    // shows the wait happened (a lower bound, which load cannot break) and
    // ended (a wait without a bound would hang the test to the launcher's
    // limit). An upper bound on the run's time would bet on how late a
    // loaded host wakes 100 nanosleeps (lane count1).
    try testing.expectEqual(@as(u32, 5000), crash_handler.log_lock_wait_ms);
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try scratchPath(&tmp);
    defer testing.allocator.free(dir);
    const log_path = try std.fs.path.joinZ(testing.allocator, &.{ dir, "crashes.log" });
    defer testing.allocator.free(log_path);
    const fd = std.c.open(log_path, .{ .ACCMODE = .RDWR, .CREAT = true, .CLOEXEC = true }, @as(c_uint, 0o600));
    try testing.expect(fd >= 0);
    defer _ = std.c.close(fd);
    var lock = std.mem.zeroes(std.c.Flock);
    lock.type = std.c.F.WRLCK;
    lock.whence = std.c.SEEK.SET;
    try testing.expectEqual(@as(c_int, 0), std.c.fcntl(fd, std.c.F.SETLK, &lock));

    const started: give_up.Elapsed = .start();
    const res = try runFixture("panic", log_path);
    testing.allocator.free(res.stdout);
    testing.allocator.free(res.stderr);
    try started.expectAtLeast(4500, "the crash's wait for the locked crash log");
    const log = try readLog(log_path);
    defer testing.allocator.free(log);
    const entries = try entriesOf(testing.allocator, log);
    defer testing.allocator.free(entries);
    try testing.expectEqual(@as(usize, 2), entries.len);
    try expectEntry(entries[0], "panic: intentional crash fixture panic");
    try expectNames(entries[1], entries[0]);
}
