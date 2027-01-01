//! Zig std copies a program's log function for each line that the program may log, and into what logs it. So a
//! program with a function of its own has other code in every place that logs, and the browser in it is another
//! than the one in the next program. This function is the same in all of them: what a program does beside is
//! in two functions of one name, which are not copied (GitHub #2040).
//!
//! What ships has std's own, as ever. The programs of a build of kept parts (docs/building.md) have this one, and
//! the web tests' runner always, which wants to hear of the lines: its root file has `beforeLogLine` and
//! `afterLogLine`.

const std = @import("std");
const root = @import("root");

/// A program's `std_options.logFn`.
pub const logFn = if (@import("options").shared or @hasDecl(root, "beforeLogLine")) write else std.log.defaultLog;

fn write(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime format: []const u8, args: anytype) void {
    if (!before(level, @tagName(scope))) return;
    std.log.defaultLog(level, scope, format, args);
    after(level, @tagName(scope), format);
}

/// Whether the line is written.
noinline fn before(level: std.log.Level, scope: []const u8) bool {
    return if (@hasDecl(root, "beforeLogLine")) root.beforeLogLine(level, scope) else true;
}

noinline fn after(level: std.log.Level, scope: []const u8, format: []const u8) void {
    if (@hasDecl(root, "afterLogLine")) root.afterLogLine(level, scope, format);
}
