//! crane-webdriver: Crane's WebDriver server, which wptrunner and every WebDriver client start.
//!
//! No browser is in it (GitHub #2610): it starts the `crane` beside it, or the one of `--crane=<path>`, for each session and drives it over its DevTools
//! pipe (child.zig), as chromedriver, geckodriver and safaridriver drive theirs. Built for a system that lets no program start another one, and with
//! every page in one process (`-Dplatform-without=page_processes`), it has the browser in it (in_process.zig).
//!
//! ```bash
//! crane-webdriver               # listens on 127.0.0.1:9515
//! crane-webdriver --port 4444
//! ```

const std = @import("std");
const builtin = @import("builtin");

// No thread-local signal stack: Zig std's default (`signal_stack_size`,
// 1 << 18) is a 256 KB thread-local array, which every thread that touches
// any thread-local pays for - V8's worker threads included, which never use
// it. The platform maps each thread's alternate stack instead
// (platform.attachSignalStack, src/platform/kit/posix/signal_stack.zig);
// build.zig's thread-local block check (tools/thread_local_size.zig) holds it.
// And a trace without debug information too (-Dstrip-programs): tools/crane.zig.
pub const std_options: std.Options = .{ .signal_stack_size = null, .allow_stack_tracing = true };
const host = @import("host");
const platform = @import("platform");
// The server through the `webdriver` module, not by relative path: server.zig
// is that module's file, and one file cannot belong to two modules of a compile.
const webdriver = @import("webdriver");
const Server = webdriver.Server;
const Config = webdriver.Config;
/// The browser is in this program: no other one may be started.
const has_browser = platform.capabilities.page_processes == .unsupported;
const in_process = if (has_browser) @import("webdriver_in_process") else struct {};

/// Zig 0.16 removed std.heap.GeneralPurposeAllocator and std.process.argsAlloc:
/// std.process.Init carries the gpa (std.start's allocator of a safe build,
/// which reports leaks when main returns, as the GPA's deinit did), the argument
/// vector and the process Io.
pub fn main(init: std.process.Init) !void {
    // A session is a client of a DevTools server.
    if (comptime platform.capabilities.devtools_transport == .unsupported) {
        std.debug.print("crane-webdriver: this Crane was built without CDP support (-Dcdp=false), by which a browser is driven\n", .{});
        std.process.exit(1);
    }
    // The main thread's alternate signal stack, for the life of the process
    // (platform 6.4): std_options sets std's own off.
    _ = platform.attachSignalStack();
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const rest = args[@min(1, args.len)..];
    // The platform's part of the process start before any thread (docs/platform-protocol.md 6.1).
    platform.initializeBeforeThreadCreation();
    if (comptime has_browser) in_process.initializeBeforeThreadCreation();
    // Adopt the Io std.start built rather than letting host.io() build a second
    // one (src/platform/host.zig: one Io.Threaded per process).
    host.adopt(init.io);
    // direct-allocator: the program's own, as `crane` has it (tools/crane.zig); init's gpa, which checks each use of its memory in a safe release too, is a Debug build's, and finds its leaks
    const allocator = if (builtin.mode == .debug) init.gpa else std.heap.c_allocator;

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
        \\ Crane WebDriver v{s}
        \\ WebDriver endpoint: http://{s}:{d}
        \\
        \\
    , .{ webdriver.crane_version, config.host, config.port });

    const crane = if (comptime has_browser) in_process.Options{ .enable_test_utils = config.enable_test_utils, .ca_bundle = config.ca_bundle } else webdriver.child.Options{ .program = config.crane, .arguments = try config.browserArguments(init.arena.allocator()) };
    if (comptime has_browser) try in_process.startProcess(config.system_fonts);
    var server: Server = .init(allocator, config, crane.starter());
    defer server.deinit();

    // A signal ends the program by the system's own doing.
    try server.run();
}

fn printUsage() !void {
    std.debug.print("{s}", .{Config.usage});
}
