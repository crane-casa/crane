//! A run of `crane --html-dump` in a test: `runDump` with the command line's own parser, in
//! each of the two forms that it has - every page in one process, or each in one of its
//! own (`--process-per-tab`, GitHub #691; tools/dump_client.zig). What it prints is the same.

const std = @import("std");
const testing = std.testing;
const cli = @import("crane").browser_cli;

pub const Processes = enum { one_process, a_process_each };
pub const both_ways: []const Processes = if (cli.page_processes_built_in) &.{ .one_process, .a_process_each } else &.{.one_process};

pub const Run = struct {
    code: u8,
    out: std.Io.Writer.Allocating,
    err: std.Io.Writer.Allocating,

    pub fn deinit(self: *Run) void {
        self.out.deinit();
        self.err.deinit();
    }
};

pub fn runDump(processes: Processes, args: []const []const u8) !Run {
    return runDumpWith(processes, args, .{});
}

/// What the pages of a program may have: BrowserConfig.picture_memory_limit and print_file_limit.
pub const Limits = struct { memory: ?usize = null, file: ?u64 = null };

pub fn runDumpWith(processes: Processes, args: []const []const u8, limits: Limits) !Run {
    var bad: []const u8 = "";
    var options = try cli.parse(args, &bad);
    options.picture_memory_limit = limits.memory;
    options.print_file_limit = limits.file;
    options.process_per_tab = processes == .a_process_each;
    var run: Run = .{ .code = 0, .out = .init(testing.allocator), .err = .init(testing.allocator) };
    errdefer run.deinit();
    run.code = try cli.runDump(testing.allocator, "crane", options, &run.out.writer, &run.err.writer);
    return run;
}
