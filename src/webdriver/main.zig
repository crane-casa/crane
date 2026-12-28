//! Crane WebDriver Browser
//!
//! Command-line browser that implements WebDriver protocol for WPT testing.
//!
//! ## Usage
//!
//! ```bash
//! # Start WebDriver server on default port (9515)
//! crane
//!
//! # Start on custom port
//! crane --port 4444
//!
//! # Verbose logging
//! crane --verbose
//! ```
//!
//! ## WPT Integration
//!
//! This binary is controlled by wptrunner via WebDriver:
//!
//! ```bash
//! cd tests/wpt
//! ./wpt run crane /url/url-constructor.html
//! ```

const std = @import("std");

// No thread-local signal stack: Zig std's default (`signal_stack_size`,
// 1 << 18) is a 256 KB thread-local array, which every thread that touches
// any thread-local pays for - V8's worker threads included, which never use
// it. The platform maps each thread's alternate stack instead
// (platform.attachSignalStack, src/platform/kit/posix/signal_stack.zig);
// build.zig's thread-local block check (tools/thread_local_size.zig) holds it.
// And a trace without debug information too (-Dstrip-programs): tools/crane.zig.
pub const std_options: std.Options = .{ .signal_stack_size = null, .allow_stack_tracing = true };
const engine = @import("engine");
const host = @import("host");
// The server through the `webdriver` module, not by relative path: server.zig
// is that module's file, and one file cannot belong to two modules of a compile.
const webdriver = @import("webdriver");
const devtools = @import("devtools");
const Server = webdriver.Server;
const Config = webdriver.Config;

/// Zig 0.16 removed std.heap.GeneralPurposeAllocator and std.process.argsAlloc:
/// std.process.Init carries the gpa (std.start's DebugAllocator in Debug builds,
/// which reports leaks when main returns, as the GPA's deinit did), the argument
/// vector and the process Io.
pub fn main(init: std.process.Init) !void {
    // A session is a client of the DevTools server (session.zig).
    if (comptime !devtools.enabled) {
        std.debug.print("crane-webdriver: {s}\n", .{devtools.unavailable_message});
        std.process.exit(1);
    }
    // The main thread's alternate signal stack, for the life of the process
    // (platform 6.4): std_options sets std's own off.
    _ = @import("platform").attachSignalStack();
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const rest = args[@min(1, args.len)..];
    // The platform's part of the process start before any thread: what a
    // thread takes when it first runs - glibc's one shared malloc arena -
    // before the engine's step below starts the engine's workers
    // (docs/platform-protocol.md 6.1).
    @import("platform").initializeBeforeThreadCreation();
    // First, before any thread exists: the engine's per-process state that
    // only threads created after it inherit (V8's thread isolation key on
    // x86-64 Linux; docs/engine-protocol.md 4.1).
    // (A browser whose pages are other processes has no engine.)
    const page_processes = comptime @import("platform").capabilities.page_processes != .unsupported;
    if (!page_processes or !has(rest, "--process-per-tab")) engine.initializeBeforeThreadCreation();
    // This program again, as a window's process: it ends with its session, or with its page.
    if (comptime page_processes) if (rest.len == 1 and std.mem.eql(u8, rest[0], devtools.renderer_process.argument)) {
        // direct-allocator: a page's process has one page, whose memory is the system's when it ends; init's gpa in a Debug build has one lock for all of its threads
        devtools.renderer_process.main(std.heap.c_allocator, .{}) catch |err| {
            std.debug.print("crane-webdriver: {s} is for crane-webdriver itself to start: {t}\n", .{ devtools.renderer_process.argument, err });
            std.process.exit(2);
        };
    };
    // Adopt the Io std.start built rather than letting host.io() build a second
    // one (src/platform/host.zig: one Io.Threaded per process).
    host.adopt(init.io);
    const allocator = init.gpa;

    const config: Config = switch (Config.parse(rest)) {
        .run => |c| c,
        .help => {
            try printUsage();
            return;
        },
        .missing_value => {
            try printUsage();
            return;
        },
        .bad_port => |value| {
            std.debug.print("Invalid port number: {s}\n", .{value});
            return;
        },
        .unknown => |arg| {
            std.debug.print("Unknown argument: {s}\n", .{arg});
            try printUsage();
            return;
        },
    };

    // Print banner
    std.debug.print(
        \\
        \\  ██████╗██████╗  █████╗ ███╗   ██╗███████╗
        \\ ██╔════╝██╔══██╗██╔══██╗████╗  ██║██╔════╝
        \\ ██║     ██████╔╝███████║██╔██╗ ██║█████╗
        \\ ██║     ██╔══██╗██╔══██║██║╚██╗██║██╔══╝
        \\ ╚██████╗██║  ██║██║  ██║██║ ╚████║███████╗
        \\  ╚═════╝╚═╝  ╚═╝╚═╝  ╚═╝╚═╝  ╚═══╝╚══════╝
        \\
        \\ Crane WebDriver Browser v{s}
        \\ WebDriver endpoint: http://{s}:{d}
        \\
        \\
    , .{ webdriver.crane_version, config.host, config.port });

    // Start server
    var server = Server.init(allocator, config);
    defer server.deinit();

    // Set up signal handler for graceful shutdown
    const handler = struct {
        // process-wide: a signal handler takes no context argument, so the one server this WebDriver executable runs is reached through it; set once by main before the handler can run, on main's thread, and only read after
        var server_ptr: *Server = undefined;

        fn handle(_: c_int) callconv(.C) void {
            std.debug.print("\nShutting down...\n", .{});
            server_ptr.stop();
        }
    };
    handler.server_ptr = &server;

    // Note: Signal handling may need platform-specific implementation
    // For now, Ctrl+C will still work via default behavior

    try server.run();
}

fn has(args: []const [:0]const u8, wanted: []const u8) bool {
    for (args) |arg| if (std.mem.eql(u8, arg, wanted)) return true;
    return false;
}

fn printUsage() !void {
    std.debug.print("{s}", .{Config.usage});
}
