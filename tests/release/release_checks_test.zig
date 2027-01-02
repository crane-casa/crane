//! tools/release/release_checks.zig: what a release's steps ask of a host, and
//! what the answers mean (GitHub #1506). The scripts run on pool hosts and in
//! containers; the one for the engine's archives runs here too.

const std = @import("std");
const testing = std.testing;
const checks = @import("release_checks");
const fixtures = @import("release_fixtures");

const version: checks.Version = .{ .version = "9.8.7", .short = "a200f851b", .previous = "9.8.6" };

test "silence is not \"ok\": each thing that a script did not come to is named" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const wanted = [_][]const u8{ "install", "page", "files" };
    try testing.expectEqual(@as(usize, 0), (try checks.problems(a, "a line of apt\nok install\r\nok files\nok page\n", &wanted)).len);
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "page: no answer", "files: SHA256SUMS.txt differs" }), try checks.problems(a, "ok install\nnot files: SHA256SUMS.txt differs\n", &wanted));
    // Another word that begins like it, and an "ok" with more behind it.
    try testing.expectEqual(@as(usize, 3), (try checks.problems(a, "ok installed\nok page 2\nnot filesystem: full\n", &wanted)).len);
    try testing.expectEqual(@as(usize, 3), (try checks.problems(a, "", &wanted)).len);
}

/// `home` may have programs of its own, in its bin/.
fn bash(a: std.mem.Allocator, argv: []const []const u8, home: ?[]const u8) !std.process.RunResult {
    var env = std.process.Environ.Map.init(a);
    const path = "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin";
    try env.put("PATH", if (home) |h| try std.fmt.allocPrint(a, "{s}/bin:{s}", .{ h, path }) else path);
    if (home) |h| try env.put("HOME", h);
    return std.process.run(a, testing.io, .{ .argv = argv, .environ_map = &env });
}

test "every script is one that bash reads, with nothing left to fill in" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var first = version;
    first.previous = null;
    for ([_][]const u8{
        try checks.linuxScript(a, .container, version),
        try checks.linuxScript(a, .container, first),
        try checks.linuxScript(a, .home, version),
        try checks.macScript(a, version),
        try checks.engineScript(a, "15.7.1", &.{.{ .target = "linux-arm64", .sum = "00" }}),
    }) |script| {
        errdefer std.debug.print("{s}\n", .{script});
        const read = try bash(a, &.{ "bash", "-n", "-c", script }, null);
        try testing.expectEqualStrings("", read.stderr);
        try testing.expect(read.term.success());
        for ([_][]const u8{ "@VERSION@", "@SHORT@", "@PREVIOUS@" }) |left| try testing.expect(std.mem.indexOf(u8, script, left) == null);
    }
    // Whatever a script is asked for, it has a line that says so.
    for ([_]checks.Linux{ .container, .home }) |where| {
        const linux = try checks.linuxScript(a, where, version);
        for (checks.linuxAnswers(version)) |what| try testing.expect(std.mem.indexOf(u8, linux, try std.fmt.allocPrint(a, "ok {s}", .{what})) != null);
        // A container's packages are its own; on a host nothing is installed.
        try testing.expectEqual(where == .container, std.mem.indexOf(u8, linux, "apt-get") != null);
        try testing.expectEqual(where == .home, std.mem.indexOf(u8, linux, "HOME=$(mktemp -d)") != null);
    }
    const mac = try checks.macScript(a, version);
    for (checks.mac_answers) |what| try testing.expect(std.mem.indexOf(u8, mac, try std.fmt.allocPrint(a, "ok {s}", .{what})) != null);
    // The first release has none before it to come from.
    try testing.expectEqual(checks.linuxAnswers(version).len, checks.linuxAnswers(first).len + 3);
}

/// podman of a host that has the image as long as $HOME/image is there, and
/// knows it by its name once a container was made of it by that name. It runs a
/// container's command on the host.
const fake_podman =
    \\#!/bin/bash
    \\echo "$*" >> "$HOME/podman.log"
    \\case "$1 $2" in
    \\  "images -a") [ ! -f "$HOME/image" ] || echo sha256:0123 ;;
    \\  "image inspect") [ -f "$HOME/name" ] && echo 0123 ;;
    \\  "run --rm") touch "$HOME/image" "$HOME/name"; shift 3; exec "$@" ;;
    \\  "rmi 0123") rm "$HOME/image" ;;
    \\  *) exit 2 ;;
    \\esac
    \\
;

test "a container's image goes again after the check, unless it was there before" {
    // One that was there may have lost its name, so its name tells nothing.
    for ([_]bool{ false, true }) |there| {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        var tmp = testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.createDirPath(testing.io, "bin");
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "bin/podman", .data = fake_podman, .flags = .{ .permissions = .executable_file } });
        if (there) try tmp.dir.writeFile(testing.io, .{ .sub_path = "image", .data = "" });
        const said = try bash(a, &.{ "bash", "-c", try checks.inContainer(a, "'echo ok page; exit 3'") }, try tmp.dir.realPathFileAlloc(testing.io, ".", a));
        try testing.expectEqualStrings("ok page\n", said.stdout);
        if (there) try tmp.dir.access(testing.io, "image", .{}) else try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "image", .{}));
        const log = try tmp.dir.readFileAlloc(testing.io, "podman.log", a, .limited(1 << 16));
        try testing.expect(std.mem.indexOf(u8, log, "run --rm " ++ checks.image ++ " bash -c echo ok page; exit 3\n") != null);
    }
    // An image is what its digest says, whoever moves its name.
    try testing.expect(std.mem.indexOf(u8, checks.image, "@sha256:") != null);
}

test "the example that a check builds says what it waits for" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ try checks.linuxScript(a, .container, version), try checks.macScript(a, version) }) |script| {
        try testing.expect(std.mem.indexOf(u8, script, "/v$v/examples/c-consumer/main.c") != null);
        try testing.expect(std.mem.indexOf(u8, script, "*\"libcrane $v\"*'ran 42'*") != null);
    }
    const example = try std.Io.Dir.cwd().readFileAlloc(testing.io, fixtures.c_consumer, a, .limited(1 << 20));
    try testing.expect(std.mem.indexOf(u8, example, "\"libcrane %s\\n\", version") != null);
    try testing.expect(std.mem.indexOf(u8, example, "\\\"ran \\\" + (6 * 7)") != null);
}

test "the engine's archives on a host are the published ones, every file whole" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const home = try tmp.dir.realPathFileAlloc(testing.io, ".", a);
    // One target's archive as the build of the engine leaves it.
    const made = try bash(a, &.{
        "bash", "-c",
        \\set -e; sum() { if command -v sha256sum > /dev/null 2>&1; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
        \\mkdir -p "$HOME/crane-release-assets/v8/15.7.1/tarballs"; cd "$HOME/crane-release-assets/v8/15.7.1"
        \\d=v8-15.7.1-linux-arm64-static; mkdir $d; echo a > $d/libv8.a; echo b > $d/args.gn; (cd $d && sum args.gn libv8.a > SHA256SUMS)
        \\tar -czf tarballs/$d.tar.gz $d; mv $d linux-arm64-static; sum < tarballs/$d.tar.gz | cut -d ' ' -f 1
    }, home);
    try testing.expect(made.term.success());
    const sum = std.mem.trim(u8, made.stdout, " \n");
    const published = try checks.publishedArchives(a, "15.7.1", &.{"linux-arm64"}, try std.fmt.allocPrint(a, "SHA256SUMS sha256:00\nv8-15.7.1-linux-arm64-static.tar.gz sha256:{s}\n", .{sum}));
    const script = try checks.engineScript(a, "15.7.1", published);
    const wanted = [_][]const u8{"linux-arm64"};
    try testing.expectEqual(@as(usize, 0), (try checks.problems(a, (try bash(a, &.{ "bash", "-c", script }, home)).stdout, &wanted)).len);

    const Fault = struct { breaks: []const u8, says: []const u8 };
    for ([_]Fault{
        .{ .breaks = "echo c > linux-arm64-static/libv8.a", .says = "linux-arm64: a file of linux-arm64-static does not have its sum" },
        .{ .breaks = "(cd linux-arm64-static && echo c > d && sum d >> SHA256SUMS)", .says = "linux-arm64: linux-arm64-static is not what tarballs/v8-15.7.1-linux-arm64-static.tar.gz has" },
        .{ .breaks = "echo c >> tarballs/v8-15.7.1-linux-arm64-static.tar.gz", .says = "linux-arm64: tarballs/v8-15.7.1-linux-arm64-static.tar.gz is not the published one" },
        .{ .breaks = "rm tarballs/v8-15.7.1-linux-arm64-static.tar.gz", .says = "linux-arm64: no tarballs/v8-15.7.1-linux-arm64-static.tar.gz here" },
    }) |fault| {
        const broke = try bash(a, &.{ "bash", "-c", try std.fmt.allocPrint(a, "sum() {{ shasum -a 256 \"$@\" 2> /dev/null || sha256sum \"$@\"; }}; cd \"$HOME/crane-release-assets/v8/15.7.1\" && {s}", .{fault.breaks}) }, home);
        try testing.expect(broke.term.success());
        const found = try checks.problems(a, (try bash(a, &.{ "bash", "-c", script }, home)).stdout, &wanted);
        try testing.expectEqual(@as(usize, 1), found.len);
        try testing.expectEqualStrings(fault.says, found[0]);
    }
    // Nothing of the engine there at all.
    const none = try checks.engineScript(a, "16.0.1", published);
    try testing.expectEqualDeep(@as([]const []const u8, &.{"linux-arm64: no answer"}), try checks.problems(a, (try bash(a, &.{ "bash", "-c", none }, home)).stdout, &wanted));
}

test "a target whose archive is not published has none to compare with" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectError(error.NoArchive, checks.publishedArchives(a, "15.7.1", &.{"linux-arm64"}, "v8-15.7.1-linux-arm64-dynamic.tar.gz sha256:" ++ &@as([64]u8, @splat('0')) ++ "\n"));
    try testing.expectError(error.NoArchive, checks.publishedArchives(a, "15.7.1", &.{"linux-arm64"}, "v8-15.7.1-linux-arm64-static.tar.gz sha256:\n"));
}

test "a program holds the startup data that its generator writes when it runs again, or is not released" {
    const anew = try testing.allocator.alloc(u8, 100_000);
    defer testing.allocator.free(anew);
    for (anew, 0..) |*byte, i| byte.* = @truncate(i *% 31 >> 3);
    const program = try std.mem.concat(testing.allocator, u8, &.{ "before", anew, "after" });
    defer testing.allocator.free(program);
    try testing.expectEqual(null, checks.startupDataProblem(program, anew));
    program[6 + 50_000] +%= 1;
    try testing.expect(std.mem.containsAtLeast(u8, checks.startupDataProblem(program, anew).?, 1, "cannot be repeated"));
    try testing.expect(std.mem.containsAtLeast(u8, checks.startupDataProblem(program, "").?, 1, "no startup data"));
}
