//! WebDriver HTTP Server
//!
//! Listens for WebDriver protocol requests and routes them to command handlers.

const std = @import("std");
const Allocator = std.mem.Allocator;
// Zig 0.16 moved networking onto std.Io: std.net became std.Io.net, and every
// socket call takes the Io. This server uses the process Io (src/platform/host.zig),
// which main adopts from std.start.
const net = std.Io.net;
const host = @import("host");
const platform = @import("platform");
const protocol = @import("webdriver_wire").protocol;
const commands = @import("commands.zig");
const SessionManager = @import("session.zig").SessionManager;
const Starter = @import("browser.zig").Starter;

/// The largest request head this server reads before giving up.
const max_head_bytes = 8192;
/// The largest request body it accepts; a larger Content-Length gets a 413.
const max_body_bytes = 65536;

/// WebDriver Server Configuration
pub const Config = struct {
    /// Port to listen on (default: 9515)
    port: u16 = 9515,
    /// Host to bind to (default: 127.0.0.1)
    host: []const u8 = "127.0.0.1",
    /// `--enable-test-utils` (GitHub #601): each session's Browser exposes
    /// the testing APIs - the TestUtils Standard's TestUtils namespace,
    /// TestUtils.gc() - which a shipping configuration must not (the
    /// Standard's section 3), so they are off without it
    /// (BrowserConfig.enable_test_utils). For a WPT run through wptrunner,
    /// which passes its product's webdriver_args on this command line, as
    /// Chromium's passes --js-flags=--expose-gc to Chrome.
    enable_test_utils: bool = false,
    /// `--no-system-fonts`: as `crane` has it (browser process.zig Options.system_fonts), for tests whose pictures are compared.
    system_fonts: bool = true,
    /// `--ca-bundle=<pem>`, as `crane` has it: certificates that every session trusts beside the system's (BrowserConfig.ca_bundle_path), for a server of one's own that no authority has signed.
    ca_bundle: ?[]const u8 = null,
    /// `--process-per-tab` (Chrome's switch, GitHub #691): every window is a process of its own, so
    /// that one that ends takes no other window's with it, nor another session's.
    process_per_tab: bool = false,
    /// `--crane=<path>`: the browser that each session gets one of. A name without a folder is the program that lies beside this one.
    crane: []const u8 = "crane",

    /// What of the command line is the browser's, as `crane` has it. They stand in `arena`.
    pub fn browserArguments(self: *const Config, arena: Allocator) Allocator.Error![]const []const u8 {
        var all: std.ArrayList([]const u8) = .empty;
        if (self.enable_test_utils) try all.append(arena, "--enable-test-utils");
        if (!self.system_fonts) try all.append(arena, "--no-system-fonts");
        if (self.process_per_tab) try all.append(arena, "--process-per-tab");
        if (self.ca_bundle) |path| try all.append(arena, try std.fmt.allocPrint(arena, "--ca-bundle={s}", .{path}));
        return all.items;
    }

    /// What `parse` makes of a command line.
    pub const Parsed = union(enum) {
        /// Start the server with this configuration.
        run: Config,
        /// --help: print `usage`.
        help,
        /// An option that takes a value was given none.
        missing_value: []const u8,
        /// --port's value is no port number.
        bad_port: []const u8,
        /// An argument this server does not know.
        unknown: []const u8,
    };

    /// The configuration `args` (without the program name) ask for. Every
    /// slice is borrowed from `args`.
    pub fn parse(args: []const []const u8) Parsed {
        var config: Config = .{};
        var i: usize = 0;
        while (i < args.len) : (i += 1) {
            const arg = args[i];
            if (std.mem.eql(u8, arg, "--port") or std.mem.eql(u8, arg, "-p")) {
                i += 1;
                if (i >= args.len) return .{ .missing_value = arg };
                config.port = std.fmt.parseInt(u16, args[i], 10) catch return .{ .bad_port = args[i] };
            } else if (std.mem.eql(u8, arg, "--host") or std.mem.eql(u8, arg, "-h")) {
                i += 1;
                if (i >= args.len) return .{ .missing_value = arg };
                config.host = args[i];
            } else if (std.mem.eql(u8, arg, "--verbose") or std.mem.eql(u8, arg, "-v")) {
                // Verbose mode: would need build-time configuration in Zig 0.15+
            } else if (std.mem.eql(u8, arg, "--enable-test-utils")) {
                config.enable_test_utils = true;
            } else if (std.mem.eql(u8, arg, "--no-system-fonts")) {
                config.system_fonts = false;
            } else if (std.mem.startsWith(u8, arg, "--ca-bundle=")) {
                config.ca_bundle = arg["--ca-bundle=".len..];
            } else if (std.mem.startsWith(u8, arg, "--crane=")) {
                config.crane = arg["--crane=".len..];
            } else if (platform.capabilities.page_processes != .unsupported and std.mem.eql(u8, arg, "--process-per-tab")) {
                config.process_per_tab = true;
            } else if (std.mem.eql(u8, arg, "--help")) {
                return .help;
            } else return .{ .unknown = arg };
        }
        return .{ .run = config };
    }

    pub const usage =
        \\Usage: crane-webdriver [OPTIONS]
        \\
        \\Crane's WebDriver server: W3C WebDriver over HTTP, with a crane started for each session
        \\
        \\Options:
        \\  -p, --port PORT        Port to listen on (default: 9515)
        \\  -h, --host HOST        Host to bind to (default: 127.0.0.1)
        \\  -v, --verbose          Enable verbose logging
        \\      --crane=<path>     The browser (default: the crane that lies beside this program)
        \\      --enable-test-utils
        \\                         Expose the TestUtils namespace (TestUtils.gc()) in
        \\                         every session's windows and workers, for running
        \\                         tests; off by default
        \\      --no-system-fonts  Draw with the page's fonts and Crane's own only
        \\      --ca-bundle=<pem>  Trust these certificates beside the system's
        \\      --process-per-tab  Every window is a process of its own: one that ends takes
        \\                         no other window with it, nor another session
        \\      --help             Show this help message
        \\
        \\Examples:
        \\  crane-webdriver                    Start with defaults
        \\  crane-webdriver --port 4444        Start on port 4444
        \\
        \\WPT Usage:
        \\  cd tests/wpt
        \\  ./wpt run crane /url/url-constructor.html
        \\
    ;
};

/// WebDriver HTTP Server
pub const Server = struct {
    allocator: Allocator,
    config: Config,
    sessions: SessionManager,
    server: ?net.Server = null,
    is_stopping: std.atomic.Value(bool) = .init(false),
    /// The threads that answer clients beside the one that called `take`, and how many of them all
    /// wait for a client now.
    lock: std.Io.Mutex = .init,
    others: std.ArrayList(platform.Thread) = .empty,
    waiting: usize = 0,

    /// `starter` starts the browser of each session.
    pub fn init(allocator: Allocator, config: Config, starter: Starter) Server {
        return .{ .allocator = allocator, .config = config, .sessions = .init(allocator, starter) };
    }

    /// The end of a server that has stopped (`stop`), or never ran.
    pub fn deinit(self: *Server) void {
        self.sessions.deinit();
        self.others.deinit(self.allocator);
        if (self.server) |*server| server.deinit(host.io());
    }

    /// Listen on the port that was asked for, and answer clients until `stop`.
    pub fn run(self: *Server) !void {
        try self.listen();
        try self.take();
    }

    /// Port 0 is one that the system has free (`port`).
    pub fn listen(self: *Server) !void {
        const address = try net.IpAddress.parseIp4(self.config.host, self.config.port);
        self.server = try address.listen(host.io(), .{ .reuse_address = true });
        std.log.info("WebDriver server listening on {s}:{d}", .{ self.config.host, self.port() });
    }

    pub fn port(self: *const Server) u16 {
        return self.server.?.socket.address.getPort();
    }

    /// Answer clients until `stop`. A command takes as long as a script or a page's load may: while
    /// this thread has one, another waits for the next client, so that no command waits for another
    /// session's (GitHub #1858). Those of one session have their turns (commands.zig).
    pub fn take(self: *Server) !void {
        defer while (self.oneOfTheOthers()) |thread| platform.joinThread(thread);
        try self.answerClients();
    }

    fn oneOfTheOthers(self: *Server) ?platform.Thread {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        return self.others.pop();
    }

    fn answerClientsBeside(context: ?*anyopaque) callconv(.c) void {
        const self: *Server = @ptrCast(@alignCast(context.?));
        self.answerClients() catch |err| std.log.err("A thread for clients: {}", .{err});
    }

    fn answerClients(self: *Server) !void {
        const io = host.io();
        // One buffer for the whole request: the head, then its body.
        const buffer = try self.allocator.alloc(u8, max_head_bytes + max_body_bytes);
        defer self.allocator.free(buffer);
        while (self.next(io)) |stream| {
            defer stream.close(io);
            self.handleConnection(io, stream, buffer) catch |err| std.log.err("Request handling error: {}", .{err});
        }
    }

    /// The next client; null once the server stops.
    fn next(self: *Server, io: std.Io) ?net.Stream {
        self.count(.waits);
        defer self.count(.goes);
        while (!self.is_stopping.load(.acquire)) {
            const stream = self.server.?.accept(io) catch |err| {
                std.log.err("Accept error: {}", .{err});
                continue;
            };
            if (!self.is_stopping.load(.acquire)) return stream;
            stream.close(io);
            // Who else waits is woken as this one was (`stop`).
            self.wake();
        }
        return null;
    }

    /// This thread waits for a client, or goes to answer one, and where it was the last that
    /// waited there is one more. (Without the memory for that the next client waits for this one.)
    fn count(self: *Server, what: enum { waits, goes }) void {
        std.Io.Threaded.mutexLockUncancelable(&self.lock);
        defer std.Io.Threaded.mutexUnlock(&self.lock);
        if (what == .waits) {
            self.waiting += 1;
            return;
        }
        self.waiting -= 1;
        if (self.waiting != 0 or self.is_stopping.load(.acquire)) return;
        self.others.ensureUnusedCapacity(self.allocator, 1) catch return;
        self.others.appendAssumeCapacity(platform.spawnThread(.{ .name = .from("webdriver-client") }, answerClientsBeside, self) catch |err| {
            std.log.warn("no thread for the next client: {}", .{err});
            return;
        });
    }

    /// No client is answered from now on: `take` returns.
    pub fn stop(self: *Server) void {
        self.is_stopping.store(true, .release);
        self.wake();
    }

    /// One who waits for a client has one: a connection of the server's own.
    fn wake(self: *Server) void {
        const io = host.io();
        const stream = self.server.?.socket.address.connect(io, .{ .mode = .stream }) catch return;
        stream.close(io);
    }

    /// Handle a single HTTP connection
    fn handleConnection(self: *Server, io: std.Io, stream: net.Stream, buffer: []u8) !void {
        // Nothing is consumed from the buffer, so the reader never moves what it
        // holds and the slices parseHttpRequest returns stay valid.
        var reader = stream.reader(io, buffer);

        // Read until the end of the request head.
        while (std.mem.indexOf(u8, reader.interface.buffered(), "\r\n\r\n") == null) {
            if (reader.interface.bufferedLen() >= max_head_bytes) {
                std.log.warn("Request head larger than {d} bytes", .{max_head_bytes});
                return;
            }
            reader.interface.fillMore() catch |err| {
                // EndOfStream before a complete head: the client went away.
                if (err != error.EndOfStream) std.log.warn("Failed to read request: {}", .{err});
                return;
            };
        }

        // Parse HTTP request line and headers
        const parsed = parseHttpRequest(reader.interface.buffered()) orelse {
            std.log.warn("Failed to parse HTTP request", .{});
            return;
        };

        // Read body if Content-Length header present
        var body: []const u8 = "";
        if (parsed.content_length) |len| {
            if (len > max_body_bytes) {
                try self.sendRawResponse(io, stream, 413, "Request too large");
                return;
            }
            // The body may be partly or wholly in what was read with the head.
            reader.interface.fill(parsed.header_end + len) catch |err| {
                std.log.warn("Failed to read body: {}", .{err});
                return;
            };
            body = reader.interface.buffered()[parsed.header_end..][0..len];
        }

        // Log request
        std.log.debug("{s} {s}", .{ @tagName(parsed.method), parsed.path });

        // Route to command handler
        const result = commands.handleCommand(.{
            .allocator = self.allocator,
            .sessions = &self.sessions,
            .method = parsed.method,
            .path = parsed.path,
            .body = body,
        }) catch |err| {
            std.log.err("Command handler error: {}", .{err});
            try self.sendRawResponse(io, stream, 500, "{\"value\":{\"error\":\"unknown error\",\"message\":\"Internal error\"}}");
            return;
        };
        defer self.allocator.free(result.body);

        // Send response
        try self.sendRawResponse(io, stream, @backingInt(result.status), result.body);
    }

    /// Parse HTTP request (simple implementation)
    fn parseHttpRequest(data: []const u8) ?struct {
        method: std.http.Method,
        path: []const u8,
        content_length: ?usize,
        header_end: usize,
    } {
        // Find end of headers
        const header_end_marker = "\r\n\r\n";
        const header_end_pos = std.mem.indexOf(u8, data, header_end_marker) orelse return null;
        const header_end = header_end_pos + header_end_marker.len;

        // Parse request line
        const first_line_end = std.mem.indexOf(u8, data, "\r\n") orelse return null;
        const request_line = data[0..first_line_end];

        // Split request line: "METHOD PATH HTTP/1.1"
        var parts = std.mem.splitScalar(u8, request_line, ' ');
        const method_str = parts.next() orelse return null;
        const path = parts.next() orelse return null;

        // Parse method
        const method: std.http.Method = if (std.mem.eql(u8, method_str, "GET"))
            .GET
        else if (std.mem.eql(u8, method_str, "POST"))
            .POST
        else if (std.mem.eql(u8, method_str, "DELETE"))
            .DELETE
        else if (std.mem.eql(u8, method_str, "PUT"))
            .PUT
        else
            return null;

        // Parse Content-Length header
        var content_length: ?usize = null;
        const headers = data[first_line_end + 2 .. header_end_pos];
        var header_lines = std.mem.splitSequence(u8, headers, "\r\n");
        while (header_lines.next()) |line| {
            if (std.ascii.startsWithIgnoreCase(line, "content-length:")) {
                const value = std.mem.trim(u8, line["content-length:".len..], " ");
                content_length = std.fmt.parseInt(usize, value, 10) catch null;
                break;
            }
        }

        return .{
            .method = method,
            .path = path,
            .content_length = content_length,
            .header_end = header_end,
        };
    }

    /// Send raw HTTP response
    fn sendRawResponse(self: *Server, io: std.Io, stream: net.Stream, status_code: u16, body: []const u8) !void {
        _ = self;
        var response_buf: [256]u8 = undefined;
        var writer = stream.writer(io, &response_buf);
        // A client that has gone away gets nothing more; that is not an error
        // of this server's.
        writeResponse(&writer.interface, status_code, body) catch return;
        writer.interface.flush() catch return;
    }
};

/// WebDriver 6.3, "send a response".
fn writeResponse(out: *std.Io.Writer, status_code: u16, body: []const u8) std.Io.Writer.Error!void {
    const status_text = switch (status_code) {
        200 => "OK",
        400 => "Bad Request",
        404 => "Not Found",
        413 => "Payload Too Large",
        500 => "Internal Server Error",
        else => "Unknown",
    };
    try out.print("HTTP/1.1 {d} {s}\r\nContent-Type: application/json; charset=utf-8\r\nCache-Control: no-cache\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{ status_code, status_text, body.len });
    try out.writeAll(body);
}

test "an answer is JSON that nobody keeps" {
    var buffer: [512]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buffer);
    try writeResponse(&out, 200, "{\"value\":null}");
    const text = out.buffered();
    try std.testing.expect(std.mem.startsWith(u8, text, "HTTP/1.1 200 OK\r\n"));
    for ([_][]const u8{ "\r\nContent-Type: application/json; charset=utf-8\r\n", "\r\nCache-Control: no-cache\r\n", "\r\nContent-Length: 14\r\n" }) |line| try std.testing.expect(std.mem.indexOf(u8, text, line) != null);
    try std.testing.expect(std.mem.endsWith(u8, text, "\r\n\r\n{\"value\":null}"));
}
