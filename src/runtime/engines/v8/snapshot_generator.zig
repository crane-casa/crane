//! V8 Snapshot Generator: writes Crane's startup snapshot (crane_snapshot.bin).
//!
//! A build-time tool, run once by each build. What the snapshot holds and how it
//! is made is snapshot_maker.zig's.
//!
//! ## Usage
//!
//! ```bash
//! zig build snapshot
//! ```
//!
//! Loaded at run time by snapshot_loader / protocol_agents.createAgent
//! (v8_Isolate_NewFromSnapshot), the Window context by
//! protocol_realms.createWindowRealm (v8_Context_NewFromSnapshot).

const std = @import("std");
const v8 = @import("v8");

/// This program has no interface's steps in it: it names the callbacks that the
/// snapshot's three templates have, and runs none of them. The compiler refuses one
/// that comes in all the same (src/runtime/vtable_builder.zig), because it brings
/// the whole browser with it. Then a callback that the snapshot names is without
/// its first line (external_references.zig `names_only`), or a constant that the
/// templates are made by refers to a function: take what is asked of it apart
/// from the function.
pub const has_no_interfaces = true;

/// Default output file for the snapshot blob
const DEFAULT_OUTPUT_PATH = "crane_snapshot.bin";

/// The generator's progress log: kept while it works, then written to stdout
/// when it succeeded and to stderr when it failed (snapshot_generator_log.zig
/// says why: a passing build step must write nothing to stderr).
const Log = v8.snapshot_maker.Log;

/// Entry point
///
/// Zig 0.16 removed std.process.argsAlloc and moved the filesystem onto std.Io;
/// std.process.Init supplies the argument vector, a gpa and the process Io.
pub fn main(init: std.process.Init) !void {
    // First, before any thread exists: V8's platform, and with it the key of
    // its thread isolation on x86-64 Linux, which only threads created after
    // it inherit - the engine protocol's initializeBeforeThreadCreation, as
    // every Crane process's main makes it (protocol.zig).
    v8.ffi.v8_Platform_InitializeBeforeThreadCreation();
    const io = init.io;

    var log: Log = .init(init.gpa);
    defer log.deinit();
    var stdout_buf: [4096]u8 = undefined;
    var stdout_writer = std.Io.File.stdout().writerStreaming(io, &stdout_buf);
    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = std.Io.File.stderr().writerStreaming(io, &stderr_buf);
    generate(init, &log) catch |err| {
        log.print("snapshot generator failed: {t}\n", .{err});
        log.finish(.failed, &stdout_writer.interface, &stderr_writer.interface) catch {};
        return err;
    };
    try log.finish(.succeeded, &stdout_writer.interface, &stderr_writer.interface);
}

fn generate(init: std.process.Init, log: *Log) !void {
    // `toSlice` may point into the argument vector, so it is given the
    // process-lifetime arena rather than the gpa.
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const output_path = if (args.len > 1) args[1] else DEFAULT_OUTPUT_PATH;

    // The flags that make the same snapshot every time (--hash-seed=0,
    // --predictable) are set before V8's platform starts, or not at all: one
    // v8_Platform_Start does both.
    v8.snapshot_loader.initializePlatformForSnapshots();

    const snapshot = try v8.snapshot_maker.make(init.gpa, log);
    defer init.gpa.free(snapshot);
    const file = try std.Io.Dir.cwd().createFile(init.io, output_path, .{});
    defer file.close(init.io);
    try file.writeStreamingAll(init.io, snapshot);
    log.print("Wrote {d} bytes to {s}\n", .{ snapshot.len, output_path });
}
