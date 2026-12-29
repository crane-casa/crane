//! V8 makes some ten random number generators of its own for each isolate: for the places of its pointer tables, the identity hashes, each context's
//! Math.random. Each asks for a seed of eight bytes, and Crane gives it the platform's randomness (src/runtime/engines/v8/entropy.zig). Without an answer V8
//! on Linux opens /dev/urandom for each and reads a page of it through a buffered file: a tenth of what a new browser context cost there.

const builtin = @import("builtin");
const std = @import("std");
const test_process = @import("test_process.zig");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");

fn createGlobal(realm: runtime.Context, _: runtime.JSValue, _: ?*anyopaque) ?*runtime.Instance {
    return interfaces.Window.init(realm.allocator, realm) catch null;
}
fn report(_: ?*anyopaque, _: *const engine.ErrorInfo) void {}
const hooks: engine.HostHooks = .{};

/// What a new agent's first realm says of its random numbers, OWNED.
fn randoms() ![]u8 {
    const own_runtime = test_process.OwnRuntime.begin(std.testing.allocator);
    defer own_runtime.end();
    const agent = try engine.createAgent(.{ .can_block = false, .from_snapshot = false, .hooks = &hooks, .allocator = std.testing.allocator });
    defer engine.destroyAgent(agent);
    const realm = try engine.createWindowRealm(&.{ .agent_cluster_cross_origin_isolated = true, .agent = agent, .allocator = std.testing.allocator, .from_snapshot = false, .timer = null, .origin = "https://entropy.test", .create_global_object = createGlobal });
    defer engine.destroyWindowRealm(realm, .global_detached);
    return engine.evaluateClassicScriptToString(realm, .{ .utf8 = "JSON.stringify(Array.from({ length: 8 }, () => Math.random()))" }, "entropy.js", null, std.testing.allocator, .{ .report = report });
}

/// The bytes that this thread has read from files so far, as Linux counts them.
fn bytesRead() !u64 {
    var path: [64]u8 = undefined;
    var buffer: [512]u8 = undefined;
    const file = try std.Io.Dir.openFileAbsolute(std.testing.io, try std.fmt.bufPrint(&path, "/proc/self/task/{d}/io", .{std.os.linux.gettid()}), .{});
    defer file.close(std.testing.io);
    const text = buffer[0..try file.readPositionalAll(std.testing.io, &buffer, 0)];
    const start = "rchar: ".len + (std.mem.indexOf(u8, text, "rchar: ") orelse return error.NoCount);
    return std.fmt.parseInt(u64, text[start..std.mem.indexOfScalarPos(u8, text, start, '\n').?], 10);
}

test "each new agent has random numbers of its own" {
    test_process.start();
    const one = try randoms();
    defer std.testing.allocator.free(one);
    const other = try randoms();
    defer std.testing.allocator.free(other);
    try std.testing.expect(!std.mem.eql(u8, one, other));
}

test "a new agent reads no file for the seeds of V8's generators" {
    if (builtin.os.tag != .linux) return error.SkipZigTest; // V8 asks the system itself elsewhere
    test_process.start();
    std.testing.allocator.free(try randoms());
    const before = try bytesRead();
    std.testing.allocator.free(try randoms());
    const read = try bytesRead() - before;
    // With V8's own way it was more than 30,000. (Reading the count is a read of some hundred bytes itself, and a thread checker reads up to 3,000 more.)
    if (read > 10_000) {
        std.debug.print("{d} bytes read from files for one agent\n", .{read});
        return error.ReadsFiles;
    }
}
