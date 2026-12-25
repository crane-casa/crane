//! The nightly's debug information on Sentry (queue 268a, [ruling infra1-6]
//! Q2): crash reports send module-relative addresses and each module's
//! build ID (tools/crash_report.zig), and Sentry names the frames from the
//! debug files the nightly uploads before it publishes anything - a failed
//! upload publishes nothing. A dry run checks its own and sends none
//! (`delivery`). The upload is sentry-cli's `debug-files upload`, a pinned
//! release whose SHA-256 is checked before it runs; the auth token (an
//! organization token in ~/crane-release-assets/sentry-auth-token on the
//! release host) reaches it only through its environment, never its command
//! line or the log. std only.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The pinned sentry-cli: 3.8.2 (2026-10-22), the newest stable release more
/// than two weeks old on 12-06; the Linux x86_64 asset and the SHA-256
/// GitHub publishes for it.
pub const cli_version = "3.8.2";
pub const cli_asset = "sentry-cli-Linux-x86_64";
pub const cli_sha256 = "c958865f9d4000183509ea21b1f04925d5390de6d8d87386b9e69f2b305070c3";

/// Where the pinned asset is downloaded from.
pub fn downloadUrl(a: Allocator) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(a, "https://github.com/getsentry/sentry-cli/releases/download/{s}/{s}", .{ cli_version, cli_asset });
}

/// Whether `bytes` are the pinned asset (their SHA-256 is `cli_sha256`).
pub fn isPinned(bytes: []const u8) bool {
    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    const hex = std.fmt.bytesToHex(digest, .lower);
    return std.mem.eql(u8, &hex, cli_sha256);
}

/// The token file's token: its text trimmed; null when empty.
pub fn token(text: []const u8) ?[]const u8 {
    const t = std.mem.trim(u8, text, " \t\r\n");
    return if (t.len == 0) null else t;
}

pub const Project = struct { org: []const u8, project: []const u8 };

/// ~/crane-release-assets/sentry-project: `<org>/<project>`.
pub fn parseProject(text: []const u8) ?Project {
    const t = std.mem.trim(u8, text, " \t\r\n");
    const slash = std.mem.indexOfScalar(u8, t, '/') orelse return null;
    const org = t[0..slash];
    const project = t[slash + 1 ..];
    if (org.len == 0 or project.len == 0 or std.mem.indexOfScalar(u8, project, '/') != null) return null;
    return .{ .org = org, .project = project };
}

/// The environment variable sentry-cli reads the token from.
pub const token_variable = "SENTRY_AUTH_TOKEN";

/// `sentry-cli debug-files check --json <file>`: what the file holds.
pub fn checkArgv(a: Allocator, cli: []const u8, file: []const u8) Allocator.Error![]const []const u8 {
    return a.dupe([]const u8, &.{ cli, "debug-files", "check", "--json", file });
}

/// A target's debug file, unpacked and checked.
pub const DebugFile = struct { target: []const u8, path: []const u8, bytes: u64 };

/// `sentry-cli debug-files upload --org O --project P --wait <files...>`:
/// the upload, waiting until Sentry has processed every file. No token.
pub fn uploadArgv(a: Allocator, cli: []const u8, project: Project, files: []const DebugFile) Allocator.Error![]const []const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(a, &.{ cli, "debug-files", "upload", "--org", project.org, "--project", project.project, "--wait" });
    for (files) |f| try argv.append(a, f.path);
    return argv.items;
}

/// What a run does with its checked debug files.
pub const Delivery = union(enum) {
    /// A nightly, a release and `symbols-upload`: this command sends them.
    upload: []const []const u8,
    /// A dry run sends none (main, 2026-12-24): nothing published has its
    /// programs, so no crash report ever asks for them, and every file counts
    /// against the project's quota. These lines of its log say which ones a
    /// nightly would have sent, and where to.
    only_say: []const []const u8,
};

/// `Delivery` of `files`. Its strings are `a`'s, which is an arena.
pub fn delivery(a: Allocator, cli: []const u8, project: Project, files: []const DebugFile, dry_run: bool) Allocator.Error!Delivery {
    if (!dry_run) return .{ .upload = try uploadArgv(a, cli, project, files) };
    var lines: std.ArrayList([]const u8) = .empty;
    try lines.append(a, try std.fmt.allocPrint(a, "a dry run sends no debug file to Sentry; a nightly would have sent {d} to {s}/{s}:", .{ files.len, project.org, project.project }));
    for (files) |f| try lines.append(a, try std.fmt.allocPrint(a, "{s}: {s}, {d} MB", .{ f.target, f.path, f.bytes >> 20 }));
    return .{ .only_say = lines.items };
}
