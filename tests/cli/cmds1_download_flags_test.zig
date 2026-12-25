//! `--download-path`, `--max-downloads` and `--max-download-bytes` (GitHub #707): where what
//! the pages download goes, for every client that gives no folder of its own.

const std = @import("std");
const testing = std.testing;
const crane = @import("crane");
const cli = crane.browser_cli;

fn parsed(args: []const []const u8) !cli.Options {
    var bad: []const u8 = "";
    return cli.parse(args, &bad);
}

test "a folder on the command line is the browser's, and the MCP server's" {
    const none = try parsed(&.{});
    try testing.expectEqual(null, cli.browserConfig(none, null).downloads);
    // An MCP client's pages have one in the temporary directory then.
    try testing.expectEqual(null, none.mcpOptions().downloads.path);
    try testing.expectEqual(100, none.mcpOptions().downloads.max_files);
    try testing.expectEqual(1 << 30, none.mcpOptions().downloads.max_bytes);
    for ([_][]const []const u8{
        &.{ "--download-path=/srv/files", "--max-downloads=7", "--max-download-bytes=9" },
        &.{ "--download-path", "/srv/files", "--max-downloads", "7", "--max-download-bytes", "9" },
    }) |args| {
        const options = try parsed(args);
        const own = cli.browserConfig(options, null).downloads.?;
        try testing.expectEqualStrings("/srv/files", own.folder.?);
        try testing.expectEqual(7, own.max_files);
        try testing.expectEqual(9, own.max_bytes);
        const mcp = options.mcpOptions().downloads;
        try testing.expectEqualStrings("/srv/files", mcp.path.?);
        try testing.expectEqual(7, mcp.max_files);
        try testing.expectEqual(9, mcp.max_bytes);
    }
    // No download at all.
    try testing.expectEqual(0, (try parsed(&.{"--max-downloads=0"})).max_downloads);
}

test "a limit that is no number is refused" {
    try testing.expectError(error.InvalidMaxDownloads, parsed(&.{"--max-downloads=-1"}));
    try testing.expectError(error.InvalidMaxDownloads, parsed(&.{"--max-downloads=many"}));
    try testing.expectError(error.InvalidMaxBytes, parsed(&.{"--max-download-bytes=0"}));
    try testing.expectError(error.InvalidMaxBytes, parsed(&.{"--max-download-bytes=1G"}));
    try testing.expectError(error.MissingValue, parsed(&.{"--download-path"}));
}
