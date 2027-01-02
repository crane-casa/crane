//! What the runner knows of a page of the web tests, whichever browser has it, one in this program (wpt_browser.zig) or one that is a program of its own
//! (driven_adapter.zig): how large its window is, which scripts of wptrunner's read it, and how its results are written.

const std = @import("std");
const clock = @import("clock");
const host = @import("host");
const test_harness = @import("test_harness.zig");

const log = std.log.scoped(.wpt_browser);

/// WPT's ports `http-local`, `http-public` and their https ones
/// (tests/wpt/config.json), all of this machine, play the local network and
/// the public web for Local Network Access: crane's
/// --ip-address-space-overrides, which wptrunner passes to Chrome
/// (tools/wptrunner/wptrunner/browsers/chrome.py) and sets in Firefox's
/// profile (firefox.py `_get_address_space_override_prefs`) as WPT's RFC on
/// address space overrides asks.
pub const address_spaces = "127.0.0.1:8002=local,127.0.0.1:8003=public,127.0.0.1:8445=local,127.0.0.1:8446=public";

/// The inner size of WPT's test window, CSS px (`sizeTestWindow`).
pub const window_width = 800;
pub const window_height = 600;

/// WPT's own certificate authority, for the Browser to trust: its path
/// (OWNED), or null if the checkout has none.
///
/// Only adds a CA; it does not relax verification. A `.https.` test served
/// with a certificate this CA did not sign should still fail, because that
/// is a real defect in the server, not in the test.
pub fn certificateAuthority(allocator: std.mem.Allocator, wpt_root: []const u8) !?[]u8 {
    const ca = try std.fs.path.join(allocator, &.{ wpt_root, "tools/certs/cacert.pem" });
    host.cwd().access(host.io(), ca, .{}) catch |err| {
        // Not fatal: a run that touches no `.https.` test never needs it.
        log.warn("no WPT certificate authority at {s} ({}); .https. tests will fail to connect", .{ ca, err });
        allocator.free(ca);
        return null;
    };
    return ca;
}

/// wptrunner's test-wait.js, as its crashtest executor formats it
/// (`f.read() % {"classname": "test-wait"}`). OWNED.
pub fn loadTestWait(allocator: std.mem.Allocator, wpt_root: []const u8) ![]const u8 {
    const source = try loadScript(allocator, wpt_root, "tools/wptrunner/wptrunner/executors/test-wait.js");
    defer allocator.free(source);
    return std.mem.replaceOwned(u8, allocator, source, "%(classname)s", "test-wait");
}

/// Load a script from WPT root
pub fn loadScript(allocator: std.mem.Allocator, wpt_root: []const u8, relative_path: []const u8) ![]const u8 {
    const full_path = try std.fs.path.join(allocator, &.{ wpt_root, relative_path });
    defer allocator.free(full_path);

    // Use cwd-relative open since wpt_root may not be absolute
    const io = host.io();
    const script_file = host.cwd().openFile(io, full_path, .{}) catch |err| {
        log.warn("failed to open WPT script {s}: {}", .{ full_path, err });
        return err;
    };
    defer script_file.close(io);

    const stat = try script_file.stat(io);
    const content = try allocator.alloc(u8, stat.size);
    errdefer allocator.free(content);

    const bytes_read = try script_file.readPositionalAll(io, content, 0);
    if (bytes_read != stat.size) {
        return error.IncompleteRead;
    }

    return content;
}

/// The harness's results in the page, as `parseResults` reads them: "=" and the JSON text, or "" when there is none (JSON.stringify(undefined) is undefined).
pub const results_script =
    \\(function () { var s = JSON.stringify(window.__wpt_results); return typeof s === 'string' ? '=' + s : ''; })()
;

/// The same once the harness has completed, and a promise of it until then, which is settled as the task that completes it ends: a page that closes itself
/// has no later one. Said ahead of the page's scripts it waits for testharness.js, whose function works once that script has run to its end, and nothing of it is left in
/// the page then. (A callback of the harness:
/// another runner's server, whose testharnessreport.js is another one, does as well.)
pub const completed_script =
    \\(function () {
    \\  var said = function () { var s = JSON.stringify(window.__wpt_results); return typeof s === 'string' ? '=' + s : ''; };
    \\  if (window.__wpt_complete === true) return said();
    \\  var name = 'add_completion_callback';
    \\  return new Promise(function (done) {
    \\    if (typeof window[name] === 'function') return window[name](function () { done(); });
    \\    Object.defineProperty(window, name, { configurable: true, enumerable: true, set: function (add) {
    \\      Object.defineProperty(window, name, { configurable: true, enumerable: true, writable: true, value: add });
    \\      Promise.resolve().then(function () { add(function () { done(); }); });
    \\    } });
    \\  }).then(said);
    \\})()
;

/// Milliseconds since the timer was last lapped, and reset it.
///
/// Null timers report zero rather than failing the run: losing a phase
/// breakdown is not worth losing a test result over.
pub fn lapMs(timer: *?clock.Timer) u64 {
    // Capture by pointer: `timer.* orelse ...` would lap a copy and the
    // next phase would be measured from the wrong origin.
    if (timer.*) |*t| return t.lap() / std.time.ns_per_ms;
    return 0;
}

/// strip_server: the URL's path, query and fragment.
pub fn stripServer(url: []const u8) []const u8 {
    const scheme = std.mem.indexOf(u8, url, "://") orelse return url;
    const path = std.mem.indexOfScalarPos(u8, url, scheme + 3, '/') orelse return "/";
    return url[path..];
}

/// Parse JSON test results into TestResult struct
pub fn parseResults(allocator: std.mem.Allocator, json_str: []const u8, duration: u64, test_path: []const u8) !test_harness.TestResult {
    // Parse JSON
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, json_str, .{}) catch {
        var result = try test_harness.TestResult.init(allocator, test_path);
        result.status = .@"error";
        result.message = try allocator.dupe(u8, "Failed to parse test results JSON");
        result.duration_ms = duration;
        return result;
    };
    defer parsed.deinit();

    const root = parsed.value;
    if (root != .object) {
        var result = try test_harness.TestResult.init(allocator, test_path);
        result.status = .@"error";
        result.message = try allocator.dupe(u8, "Invalid test results format");
        result.duration_ms = duration;
        return result;
    }

    // Get harness status
    const status_num = if (root.object.get("status")) |s| switch (s) {
        .integer => @as(i64, s.integer),
        .float => @as(i64, @intFromFloat(s.float)),
        else => 2, // Error
    } else 2;

    const harness_status: test_harness.HarnessStatus = switch (status_num) {
        0 => .ok,
        1 => .@"error",
        2 => .timeout,
        else => .@"error",
    };

    // Get message
    const message = if (root.object.get("message")) |m| switch (m) {
        .string => try allocator.dupe(u8, m.string),
        else => null,
    } else null;

    // Get subtests (Zig 0.15 ArrayList is unmanaged by default)
    // Note: We don't defer deinit here because ownership transfers to result
    var subtests: std.ArrayList(test_harness.SubtestResult) = .empty;
    errdefer subtests.deinit(allocator);

    if (root.object.get("tests")) |tests| {
        if (tests == .array) {
            for (tests.array.items) |test_item| {
                if (test_item == .object) {
                    const name = if (test_item.object.get("name")) |n| switch (n) {
                        .string => try allocator.dupe(u8, n.string),
                        else => try allocator.dupe(u8, "<unknown>"),
                    } else try allocator.dupe(u8, "<unknown>");

                    const test_status_num = if (test_item.object.get("status")) |s| switch (s) {
                        .integer => @as(i64, s.integer),
                        .float => @as(i64, @intFromFloat(s.float)),
                        else => 2,
                    } else 2;

                    const test_status: test_harness.TestStatus = switch (test_status_num) {
                        0 => .pass,
                        1 => .fail,
                        2 => .timeout,
                        3 => .notrun,
                        else => .fail,
                    };

                    const test_message = if (test_item.object.get("message")) |m| switch (m) {
                        .string => try allocator.dupe(u8, m.string),
                        else => null,
                    } else null;

                    try subtests.append(allocator, .{
                        .name = name,
                        .status = test_status,
                        .message = test_message,
                    });
                }
            }
        }
    }

    var result = try test_harness.TestResult.init(allocator, test_path);
    result.status = harness_status;
    result.message = message;
    result.subtests = subtests;
    result.duration_ms = duration;
    return result;
}
