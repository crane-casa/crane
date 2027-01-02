//! number_hunt: every number that a page can give, made extreme. A checked sum that does not fit, a float that is no whole number and a length that is none each end the program that ships, and a page has only to
//! say `1e300` in the right place (GitHub #2316, #2321).
//!
//!     zig build number-hunt
//!     ./zig-out/bin/number_hunt --crane=<binary> --out=<dir> [--sets=<set>,<set>] [--cases=<file>]... [--jobs=<n>] [--limit=<seconds>]
//!                               [--memory=<MB>] [--pairs=1] [--idl=<dir>,<dir>] [--protocol=<file>,<file>] [--webdriver=<binary>] [--only=<set>:<task>]
//!
//! What is asked, of which `calls`, `attributes` and `steps` without `--sets`:
//!
//! - `calls`: each operation, constructor and settable attribute of the IDL that a number can be given to, on an object of its interface, with each number at each place and in each member of a dictionary by itself.
//!   They are read from the IDL when it runs (number_hunt/model.zig), so a new member is asked with no line written for it.
//! - `attributes`: each content attribute that has a number in it on each element, laid out and read back.
//! - `steps`: what takes more than one call (number_hunt/steps.js, by hand).
//! - `worker` and `worker_steps`: the calls and the steps in a dedicated worker, where the same names have code of their own (timers, fetch, streams, canvases off the screen);
//!   `shared` and `shared_steps`, `service` and `service_steps`: in a shared worker and in a service worker.
//! - `client`: each command of the DevTools protocol that has a number in its parameters, read from the protocol's own description when it runs, to a page, a worker and the browser. A second crane, whose page is the
//!   client (number_hunt/client.js), sends them; the first one is asked, and it is what is watched.
//! - `webdriver`: each command of WebDriver that has a number in it (number_hunt/webdriver.js, by hand), to the program that `--webdriver` names.
//! - `mcp`: each number in the arguments of each tool of the MCP server, which says itself what it has (number_hunt/mcp.js). For both the client is a page in a second crane as well, and what it sends goes through this
//!   tool, for no page can speak to them.
//! - `--cases=<file>`: a line a case, a kind, a tab and a text with NUMBER in it (`Kind`; lines that begin with `#` say something). number_hunt/drawn.txt has styles, drawings and canvases.
//!
//! What the numbers bring is not looked at: a page that gives nonsense may have nonsense. A run asks that the crane goes on: that it does not end, that it has an answer within the limit, and that it does not take more
//! memory than one (on Linux). A page says each task before it does it, so the last one said is what ended it; another crane goes on behind it, and that task is asked again alone.
//!
//! `<out>/report.txt` has what did not come back, and what was not asked at all: the interfaces that the page cannot make an object of. **A clean run says nothing of those**. Two extreme numbers that are not the same are asked with
//! `--pairs=1`, which takes `calls`, the workers' too, and the cases: eleven numbers, each beside each other one, at each two places of a call, in each two members of a dictionary and by turns in a case. The exit status is 1 where anything did not come back.
const std = @import("std");
const codegen = @import("codegen");
const Model = @import("number_hunt_model").Model;

const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;

const Set = enum {
    calls,
    attributes,
    steps,
    cases,
    /// `calls` in a dedicated worker, with the interfaces that are there.
    worker,
    /// `steps` there.
    worker_steps,
    /// `calls` and `steps` in a shared worker, and in a service worker.
    shared,
    shared_steps,
    service,
    service_steps,
    /// The commands of a client of the DevTools protocol, which a second crane sends.
    client,
    /// Those of a client of WebDriver, to another program.
    webdriver,
    /// The tools of the MCP server.
    mcp,

    fn hasCalls(self: Set) bool {
        return switch (self) {
            .calls, .worker, .shared, .service => true,
            else => false,
        };
    }

    fn hasSteps(self: Set) bool {
        return switch (self) {
            .steps, .worker_steps, .shared_steps, .service_steps => true,
            else => false,
        };
    }

    /// The page is a client, and what it asks is another program than the one that it is in.
    fn asksAnother(self: Set) bool {
        return switch (self) {
            .client, .webdriver, .mcp => true,
            else => false,
        };
    }
};

/// What the text of a line in a file of cases is, and so what the page does with it.
const Kind = enum {
    /// Declarations, on an element among others, and on all of them.
    style,
    /// One declaration, as both ends of an animation, by itself and added to itself, and by the typed interface.
    motion,
    /// What is inside of an `<svg>`.
    svg,
    /// Statements with a 2D context `c`.
    canvas,
    /// Statements.
    script,
};

const Case = struct { kind: Kind, text: []const u8 };

fn parseCases(arena: Allocator, source: []const u8, cases: *std.ArrayList(Case), wrong: *usize) !void {
    var lines = std.mem.splitScalar(u8, source, '\n');
    var number: usize = 0;
    while (lines.next()) |raw| {
        number += 1;
        wrong.* = number;
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (line.len == 0 or line[0] == '#') continue;
        const tab = std.mem.indexOfScalar(u8, line, '\t') orelse return error.NoTab;
        const kind = std.meta.stringToEnum(Kind, line[0..tab]) orelse return error.UnknownKind;
        if (std.mem.indexOf(u8, line[tab + 1 ..], "NUMBER") == null) return error.NoNumber;
        try cases.append(arena, .{ .kind = kind, .text = line[tab + 1 ..] });
    }
}

const Options = struct {
    crane: []const u8 = "",
    out: []const u8 = "",
    sets: []const Set = &.{ .calls, .attributes, .steps },
    case_files: []const []const u8 = &.{},
    idl: []const []const u8 = &codegen.cli.default_sources,
    /// The description of the DevTools protocol, for `client`.
    protocol: []const []const u8 = &.{ "specs/devtools-protocol/browser_protocol.json", "specs/devtools-protocol/js_protocol.json" },
    /// The program that serves WebDriver, for `webdriver`.
    webdriver: []const u8 = "",
    jobs: u32 = 4,
    limit_s: u32 = 30,
    memory_mb: u32 = 4096,
    /// Two numbers that are not the same, each at a place of its own, in place of one at a time: of `calls` and of the cases.
    pairs: bool = false,
    /// One task of one set, by its number there.
    only: ?struct { Set, u32 } = null,
};

const usage =
    \\usage: number_hunt --crane=<binary> --out=<dir> [--sets=<set>,<set>] [--cases=<file>]... [--jobs=<n>] [--limit=<seconds>] [--memory=<MB>] [--pairs=1] [--idl=<dir>,<dir>] [--protocol=<file>,<file>] [--webdriver=<binary>] [--only=<set>:<task>]
    \\
;

fn parseOptions(arena: Allocator, args: []const []const u8) !Options {
    var options: Options = .{};
    var files: std.ArrayList([]const u8) = .empty;
    for (args) |arg| {
        const equals = std.mem.indexOfScalar(u8, arg, '=') orelse return error.UnknownOption;
        const name, const value = .{ arg[0..equals], arg[equals + 1 ..] };
        const which = std.meta.stringToEnum(enum { @"--crane", @"--out", @"--sets", @"--cases", @"--jobs", @"--limit", @"--memory", @"--idl", @"--only", @"--protocol", @"--webdriver", @"--pairs" }, name) orelse return error.UnknownOption;
        switch (which) {
            .@"--crane" => options.crane = value,
            .@"--out" => options.out = value,
            .@"--webdriver" => options.webdriver = value,
            .@"--pairs" => options.pairs = std.mem.eql(u8, value, "1"),
            .@"--cases" => try files.append(arena, value),
            .@"--jobs" => options.jobs = try std.fmt.parseInt(u32, value, 10),
            .@"--limit" => options.limit_s = try std.fmt.parseInt(u32, value, 10),
            .@"--memory" => options.memory_mb = try std.fmt.parseInt(u32, value, 10),
            .@"--only" => {
                const colon = std.mem.indexOfScalar(u8, value, ':') orelse return error.UnknownOption;
                options.only = .{ std.meta.stringToEnum(Set, value[0..colon]) orelse return error.UnknownSet, try std.fmt.parseInt(u32, value[colon + 1 ..], 10) };
            },
            .@"--idl", .@"--sets", .@"--protocol" => {
                var names = std.mem.tokenizeScalar(u8, value, ',');
                var dirs: std.ArrayList([]const u8) = .empty;
                var sets: std.ArrayList(Set) = .empty;
                while (names.next()) |one| if (which != .@"--sets") try dirs.append(arena, one) else try sets.append(arena, std.meta.stringToEnum(Set, one) orelse return error.UnknownSet);
                switch (which) {
                    .@"--idl" => options.idl = dirs.items,
                    .@"--protocol" => options.protocol = dirs.items,
                    else => options.sets = sets.items,
                }
            },
        }
    }
    if (options.crane.len == 0 or options.out.len == 0 or options.jobs == 0 or options.limit_s == 0) return error.OptionMissing;
    options.case_files = files.items;
    // (A file of cases is asked where it is named, with the sets that are.)
    if (files.items.len != 0 and std.mem.indexOfScalar(Set, options.sets, .cases) == null) options.sets = try std.mem.concat(arena, Set, &.{ options.sets, &.{.cases} });
    if (options.only) |only| options.sets = try arena.dupe(Set, &.{only[0]});
    if (options.webdriver.len == 0 and std.mem.indexOfScalar(Set, options.sets, .webdriver) != null) return error.OptionMissing;
    return options;
}

// ============================================================================
// The pages
// ============================================================================

const common = @embedFile("number_hunt/common.js");
const asked_script = @embedFile("number_hunt/asked.js");
const scripts = std.EnumArray(Set, []const u8).init(.{
    .calls = @embedFile("number_hunt/calls.js"),
    .attributes = @embedFile("number_hunt/attributes.js"),
    .steps = @embedFile("number_hunt/steps.js"),
    .cases = @embedFile("number_hunt/cases.js"),
    .worker = @embedFile("number_hunt/calls.js"),
    .worker_steps = @embedFile("number_hunt/steps.js"),
    .shared = @embedFile("number_hunt/calls.js"),
    .shared_steps = @embedFile("number_hunt/steps.js"),
    .service = @embedFile("number_hunt/calls.js"),
    .service_steps = @embedFile("number_hunt/steps.js"),
    .client = @embedFile("number_hunt/client.js"),
    .webdriver = @embedFile("number_hunt/webdriver.js"),
    .mcp = @embedFile("number_hunt/mcp.js"),
});

/// The page of set `set`.
fn pageOf(set: Set) []const u8 {
    return switch (set) {
        .calls, .attributes, .steps, .cases, .client, .webdriver, .mcp => "<!doctype html><meta charset=utf-8><title>number_hunt</title><body><script src=/hunt.js></script>",
        // (What the worker throws at its start is said, as a page's own is on its console.)
        .worker, .worker_steps => "<!doctype html><meta charset=utf-8><title>number_hunt</title><script>const w = new Worker('/hunt.js' + location.search); w.onerror = (e) => console.log(e.message);</script>",
        .shared, .shared_steps => "<!doctype html><meta charset=utf-8><title>number_hunt</title><script>const w = new SharedWorker('/hunt.js' + location.search); w.onerror = (e) => console.log(e.message);</script>",
        // (One that nobody says anything to for half a minute is ended.)
        .service, .service_steps => "<!doctype html><meta charset=utf-8><title>number_hunt</title><script>navigator.serviceWorker.register('/hunt.js' + location.search).then((r) => setInterval(() => (r.active ?? r.waiting ?? r.installing)?.postMessage(0), 1000), (e) => console.log(String(e)));</script>",
    };
}

/// The script of set `set`; `model` is the IDL's, or the protocol's for a client, `cases` those of the files.
fn scriptOf(arena: Allocator, set: Set, model: []const u8, cases: []const Case) Allocator.Error![]const u8 {
    var out: Io.Writer.Allocating = .init(arena);
    writeScript(&out.writer, set, model, cases) catch return error.OutOfMemory;
    return out.written();
}

fn writeScript(w: *Io.Writer, set: Set, model: []const u8, cases: []const Case) Io.Writer.Error!void {
    try w.writeAll(common);
    if (set.asksAnother()) try w.writeAll(asked_script);
    switch (set) {
        .calls, .worker, .shared, .service, .client => try w.writeAll(model),
        .cases => {
            try w.writeAll("const CASES = [");
            for (cases) |case| try w.print("[\"{t}\", {f}],\n", .{ case.kind, std.json.fmt(case.text, .{}) });
            try w.writeAll("];\n");
        },
        .attributes, .steps, .worker_steps, .shared_steps, .service_steps, .webdriver, .mcp => {},
    }
    try w.writeAll(scripts.get(set));
}

/// How what a page sends comes to the program that is asked, which no page can speak to: WebDriver is of another origin, and the MCP server reads its standard input.
const Relay = union(enum) {
    /// The port on which it answers HTTP.
    http: u16,
    lines: Lines,

    /// The child's own ends, OWNED: a thread that waits for an answer may outlast the child.
    const Lines = struct {
        in: Io.File,
        out: Io.File.Reader,
        buffer: []u8,
        mutex: Io.Mutex = .init,
    };

    fn ofChild(gpa: Allocator, io: Io, child: *std.process.Child) Allocator.Error!Relay {
        const buffer = try gpa.alloc(u8, 64 * 1024);
        defer {
            child.stdin = null;
            child.stdout = null;
        }
        return .{ .lines = .{ .in = child.stdin.?, .out = child.stdout.?.readerStreaming(io, buffer), .buffer = buffer } };
    }

    fn deinit(self: *Relay, gpa: Allocator, io: Io) void {
        if (self.* != .lines) return;
        self.lines.in.close(io);
        self.lines.out.file.close(io);
        gpa.free(self.lines.buffer);
    }

    /// `message` as a line, and the line that answers it, OWNED; "" where none is waited for.
    fn say(self: *Lines, gpa: Allocator, io: Io, message: []const u8, waits: bool) ![]u8 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        try self.in.writeStreamingAll(io, message);
        try self.in.writeStreamingAll(io, "\n");
        if (!waits) return gpa.alloc(u8, 0);
        while (true) {
            var line: Io.Writer.Allocating = .init(gpa);
            errdefer line.deinit();
            _ = try self.out.interface.streamDelimiter(&line.writer, '\n');
            self.out.interface.toss(1);
            if (isAnswer(gpa, line.written())) return line.toOwnedSlice();
            line.deinit();
        }
    }
};

const Answered = struct {
    /// OWNED; `body` is of it.
    whole: []u8,
    status: std.http.Status,
    body: []const u8,
};

/// The answer of a server that ends the connection behind each, as Crane's for WebDriver does. This end ends it at once too, with nothing left of it in the system: a hunt makes thousands in a second, and macOS, which
/// keeps each for half a minute, has 16,000 ports.
fn overHttp(gpa: Allocator, io: Io, port: u16, method: std.http.Method, path: []const u8, body: []const u8) !Answered {
    const address: Io.net.IpAddress = .{ .ip4 = Io.net.Ip4Address.loopback(port) };
    const stream = try address.connect(io, .{ .mode = .stream });
    defer stream.close(io);
    try std.posix.setsockopt(stream.socket.handle, std.posix.SOL.SOCKET, std.posix.SO.LINGER, std.mem.asBytes(&std.posix.linger{ .onoff = 1, .linger = 0 }));
    var out: [4096]u8 = undefined;
    var writer = stream.writer(io, &out);
    try writer.interface.print("{t} /{s} HTTP/1.1\r\nHost: 127.0.0.1:{d}\r\nContent-Type: application/json\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ method, path, port, body.len, body });
    try writer.interface.flush();
    var in: [4096]u8 = undefined;
    var reader = stream.reader(io, &in);
    const whole = reader.interface.allocRemaining(gpa, .unlimited) catch |err| return if (err == error.ReadFailed) error.HasEnded else err;
    errdefer gpa.free(whole);
    if (whole.len == 0) return error.HasEnded;
    const status, const at = try headOf(whole);
    return .{ .whole = whole, .status = status, .body = whole[at..] };
}

/// The status of an answer, and where its body begins.
fn headOf(whole: []const u8) error{NoAnswer}!struct { std.http.Status, usize } {
    const end = std.mem.indexOf(u8, whole, "\r\n\r\n") orelse return error.NoAnswer;
    var words = std.mem.splitScalar(u8, whole[0..end], ' ');
    if (!std.mem.startsWith(u8, words.first(), "HTTP/1.")) return error.NoAnswer;
    const code = std.fmt.parseInt(u10, std.mem.trimEnd(u8, words.next() orelse "", "\r\n"), 10) catch return error.NoAnswer;
    return .{ @fromBackingInt(code), end + 4 };
}

/// `line` of the MCP server answers what was asked, and asks or says nothing itself.
fn isAnswer(gpa: Allocator, line: []const u8) bool {
    const Head = struct { method: ?[]const u8 = null, id: std.json.Value };
    const head = std.json.parseFromSlice(Head, gpa, line, .{ .ignore_unknown_fields = true }) catch return false;
    defer head.deinit();
    return head.value.method == null;
}

/// The pages of one crane, on a port of its own, and what they say.
const Site = struct {
    gpa: Allocator,
    io: Io,
    page: []const u8,
    script: []const u8,
    listener: Io.net.Server,
    thread: ?std.Thread = null,
    stopping: std.atomic.Value(bool) = .init(false),
    active: std.atomic.Value(u32) = .init(0),
    mutex: Io.Mutex = .init,
    /// Each a line or a few, in their order. OWNED.
    said: std.ArrayList([]const u8) = .empty,
    /// Set before the page that uses it is there.
    relay: ?Relay = null,

    fn start(gpa: Allocator, io: Io, page: []const u8, script: []const u8) !*Site {
        const self = try gpa.create(Site);
        errdefer gpa.destroy(self);
        const address: Io.net.IpAddress = .{ .ip4 = Io.net.Ip4Address.loopback(0) };
        self.* = .{ .gpa = gpa, .io = io, .page = page, .script = script, .listener = try address.listen(io, .{ .reuse_address = true }) };
        errdefer self.listener.deinit(io);
        self.thread = try .spawn(.{}, accept, .{self});
        return self;
    }

    fn port(self: *const Site) u16 {
        return self.listener.socket.address.getPort();
    }

    /// A connection of its own wakes the accept. Called once the crane has ended, and its connections with it.
    fn stop(self: *Site) void {
        self.stopping.store(true, .release);
        const address: Io.net.IpAddress = .{ .ip4 = Io.net.Ip4Address.loopback(self.port()) };
        const wake: ?Io.net.Stream = address.connect(self.io, .{ .mode = .stream }) catch null;
        self.thread.?.join();
        self.listener.deinit(self.io);
        if (wake) |stream| stream.close(self.io);
        while (self.active.load(.acquire) != 0) std.Thread.yield() catch {};
        for (self.said.items) |line| self.gpa.free(line);
        self.said.deinit(self.gpa);
        if (self.relay) |*relay| relay.deinit(self.gpa, self.io);
        self.gpa.destroy(self);
    }

    fn accept(self: *Site) void {
        while (!self.stopping.load(.acquire)) {
            const stream = self.listener.accept(self.io) catch continue;
            if (self.stopping.load(.acquire)) return stream.close(self.io);
            _ = self.active.fetchAdd(1, .acq_rel);
            const thread = std.Thread.spawn(.{}, serve, .{ self, stream }) catch {
                _ = self.active.fetchSub(1, .acq_rel);
                stream.close(self.io);
                continue;
            };
            thread.detach();
        }
    }

    fn serve(self: *Site, stream: Io.net.Stream) void {
        defer _ = self.active.fetchSub(1, .acq_rel);
        defer stream.close(self.io);
        var in: [16 * 1024]u8 = undefined;
        var out: [16 * 1024]u8 = undefined;
        var reader = stream.reader(self.io, &in);
        var writer = stream.writer(self.io, &out);
        var server: std.http.Server = .init(&reader.interface, &writer.interface);
        while (!self.stopping.load(.acquire)) {
            var request = server.receiveHead() catch return;
            const keep = request.head.keep_alive;
            self.answer(&request) catch return;
            if (!keep) return;
        }
    }

    fn answer(self: *Site, request: *std.http.Server.Request) !void {
        const path = request.head.target[0 .. std.mem.indexOfScalar(u8, request.head.target, '?') orelse request.head.target.len];
        if (request.head.method == .POST and std.mem.eql(u8, path, "/said")) {
            var buffer: [4096]u8 = undefined;
            const line = try request.readerExpectNone(&buffer).allocRemaining(self.gpa, .limited(1 << 20));
            {
                self.mutex.lockUncancelable(self.io);
                defer self.mutex.unlock(self.io);
                self.said.append(self.gpa, line) catch |err| {
                    self.gpa.free(line);
                    return err;
                };
            }
            return request.respond("", .{});
        }
        const is_told = std.mem.eql(u8, path, "/tell");
        if (is_told or std.mem.eql(u8, path, "/ask") or std.mem.startsWith(u8, path, "/ask/")) return self.pass(request, !is_told);
        const kind: []const u8, const bytes: []const u8 = if (std.mem.eql(u8, path, "/hunt")) .{ "text/html; charset=utf-8", self.page } //
            else if (std.mem.eql(u8, path, "/hunt.js")) .{ "text/javascript; charset=utf-8", self.script } //
            // (A service worker that does nothing, and the page and the worker that a client asks.)
            else if (std.mem.eql(u8, path, "/sw.js")) .{ "text/javascript; charset=utf-8", "" } //
            else if (std.mem.eql(u8, path, "/asked")) .{ "text/html; charset=utf-8", "<!doctype html><meta charset=utf-8><title>asked</title><body>" } //
            else if (std.mem.eql(u8, path, "/w.js")) .{ "text/javascript; charset=utf-8", "onmessage = (e) => postMessage(e.data); setInterval(() => {}, 1000);" } //
            else return request.respond("", .{ .status = .not_found });
        return request.respond(bytes, .{ .extra_headers = &.{.{ .name = "content-type", .value = kind }} });
    }

    /// `request` goes on to the program that is asked, and its answer back; 502 where it has none to give any more.
    fn pass(self: *Site, request: *std.http.Server.Request, waits: bool) !void {
        const gpa = self.gpa;
        const method = request.head.method;
        // (What the head has is gone once the body is read.)
        const rest = try gpa.dupe(u8, request.head.target[@min("/ask/".len, request.head.target.len)..]);
        defer gpa.free(rest);
        var buffer: [4096]u8 = undefined;
        const body = try request.readerExpectNone(&buffer).allocRemaining(gpa, .limited(1 << 20));
        defer gpa.free(body);
        const relay = if (self.relay) |*relay| relay else return request.respond("", .{ .status = .bad_gateway });
        switch (relay.*) {
            .lines => |*lines| {
                const line = Relay.say(lines, gpa, self.io, body, waits) catch return request.respond("", .{ .status = .bad_gateway });
                defer gpa.free(line);
                return request.respond(line, .{});
            },
            .http => |port_of_it| {
                const answered = overHttp(gpa, self.io, port_of_it, method, rest, body) catch |err| {
                    // (One that ends says nothing more, and the hunt sees by itself that it ended, or ended it.)
                    if (err != error.HasEnded) std.debug.print("number_hunt: no answer for {s}: {t}\n", .{ rest, err });
                    return request.respond("", .{ .status = .bad_gateway });
                };
                defer gpa.free(answered.whole);
                return request.respond(answered.body, .{ .status = answered.status });
            },
        }
    }

    /// How many lines there are, and copies in `arena` of those from `from` on.
    fn linesFrom(self: *Site, arena: Allocator, from: usize) ![]const []const u8 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const out = try arena.alloc([]const u8, self.said.items.len - from);
        for (out, self.said.items[from..]) |*to, line| to.* = try arena.dupe(u8, line);
        return out;
    }
};

// ============================================================================
// The hunt
// ============================================================================

const End = union(enum) {
    /// Every task of its share was done.
    done,
    /// What ended the crane: the line that says it, or the signal.
    ended: []const u8,
    hangs,
    /// It took more than `Options.memory_mb`.
    memory,
};

const Task = struct { number: u32, name: []const u8 };

const Finding = struct { set: Set, task: ?Task, end: End, again: ?End = null };

const Turn = struct { end: End, last: ?Task = null, asked: u32 = 0, count: ?u32 = null, open: []const u8 = "", ran: []const u8 = "" };

/// What a page's line says, into `turn`.
fn read(turn: *Turn, line: []const u8) bool {
    if (std.mem.startsWith(u8, line, "try ")) {
        const space = std.mem.indexOfScalarPos(u8, line, 4, ' ') orelse return false;
        turn.last = .{ .number = std.fmt.parseInt(u32, line[4..space], 10) catch return false, .name = line[space + 1 ..] };
        turn.asked += 1;
    } else if (std.mem.startsWith(u8, line, "count ")) {
        var lines = std.mem.splitScalar(u8, line["count ".len..], '\n');
        turn.count = std.fmt.parseInt(u32, lines.first(), 10) catch return false;
        if (lines.next()) |rest| if (std.mem.startsWith(u8, rest, "open ")) {
            turn.open = rest["open ".len..];
        };
    } else if (std.mem.startsWith(u8, line, "ran ")) turn.ran = line else return std.mem.eql(u8, line, "done");
    return false;
}

const Hunt = struct {
    gpa: Allocator,
    io: Io,
    options: Options,
    script: []const u8 = "",
    set: Set = .calls,
    mutex: Io.Mutex = .init,
    kept: std.heap.ArenaAllocator,
    findings: std.ArrayList(Finding) = .empty,
    /// Of the set that is asked now.
    asked: u32 = 0,
    count: ?u32 = null,
    open: []const u8 = "",
    ran: std.ArrayList([]const u8) = .empty,
    failure: ?anyerror = null,
    /// How many ports were looked at (`freePort`).
    ports: std.atomic.Value(u32) = .init(0),

    /// So many findings of one share end it: what they have in common is to be looked at first.
    const most_findings = 40;

    fn work(self: *Hunt, share: u32, shares: u32) void {
        self.shareOf(share, shares) catch |err| {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            self.failure = err;
        };
    }

    fn shareOf(self: *Hunt, share: u32, shares: u32) !void {
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        var first: u32 = 0;
        for (0..most_findings) |_| {
            const only = if (self.options.only) |only| only[1] else null;
            const turn = try self.turnOf(arena.allocator(), share, shares, first, only);
            const again: ?End = if (turn.end == .done or turn.last == null or only != null) null else (try self.turnOf(arena.allocator(), share, shares, 0, turn.last.?.number)).end;
            {
                self.mutex.lockUncancelable(self.io);
                defer self.mutex.unlock(self.io);
                const kept = self.kept.allocator();
                self.asked += turn.asked;
                self.count = turn.count orelse self.count;
                if (self.open.len == 0) self.open = try kept.dupe(u8, turn.open);
                if (turn.ran.len != 0) try self.ran.append(kept, try kept.dupe(u8, turn.ran));
                if (turn.end != .done) {
                    const finding: Finding = .{ .set = self.set, .task = if (turn.last) |last| .{ .number = last.number, .name = try kept.dupe(u8, last.name) } else null, .end = try copied(kept, turn.end), .again = if (again) |end| try copied(kept, end) else null };
                    try self.findings.append(kept, finding);
                    var line: [512]u8 = undefined;
                    var w: Io.Writer = .fixed(&line);
                    writeFinding(&w, &finding) catch {};
                    std.debug.print("{s}\n", .{w.buffered()});
                }
            }
            if (turn.end == .done or turn.last == null or only != null) return;
            first = turn.last.?.number + 1;
        }
    }

    /// A crane that begins, with `last` behind what every one has.
    fn crane(self: *Hunt, arena: Allocator, profile: []const u8, log_path: []const u8, last: []const u8) !std.process.Child {
        return self.begin(log_path, &.{ self.options.crane, "--remote-debugging-port=0", "--mcp-port=off", try std.fmt.allocPrint(arena, "--user-data-dir={s}", .{profile}), last }, false);
    }

    /// `argv` begins, in a group of its own, and what it says goes to `log_path`; with `is_asked_here` its standard input and output are this tool's.
    fn begin(self: *Hunt, log_path: []const u8, argv: []const []const u8, is_asked_here: bool) !std.process.Child {
        const file = try Io.Dir.cwd().createFile(self.io, log_path, .{ .truncate = true });
        defer file.close(self.io);
        return std.process.spawn(self.io, .{ .argv = argv, .stdin = if (is_asked_here) .pipe else .ignore, .stdout = if (is_asked_here) .pipe else .{ .file = file }, .stderr = .{ .file = file }, .pgid = 0 });
    }

    /// A port that nothing listens on, for a program that cannot say which one it chose. It is below those that a system gives to connections, so that none of the thousands that a hunt makes has it before the program does.
    fn freePort(self: *Hunt) !u16 {
        const own: u32 = @intCast(std.c.getpid());
        for (0..1000) |_| {
            const port: u16 = @intCast(20_000 + (own *% 101 +% self.ports.fetchAdd(1, .monotonic)) % 12_000);
            const address: Io.net.IpAddress = .{ .ip4 = Io.net.Ip4Address.loopback(port) };
            var listener = address.listen(self.io, .{}) catch continue;
            listener.deinit(self.io);
            return port;
        }
        return error.NoPort;
    }

    /// The program that is asked by a page of another crane.
    fn askedOne(self: *Hunt, arena: Allocator, site: *Site, profile: []const u8, log_path: []const u8) !std.process.Child {
        switch (self.set) {
            .webdriver => {
                const port = try self.freePort();
                site.relay = .{ .http = port };
                return self.begin(log_path, &.{ self.options.webdriver, "--port", try std.fmt.allocPrint(arena, "{d}", .{port}), try std.fmt.allocPrint(arena, "--crane={s}", .{self.options.crane}) }, false);
            },
            .mcp => {
                var child = try self.begin(log_path, &.{
                    self.options.crane,
                    "--mcp",
                    "--memory-debugging",
                    "--category-network-mocks",
                    "--categoryExperimentalThirdParty",
                    "--experimentalVision",
                    try std.fmt.allocPrint(arena, "--workspace={s}", .{self.options.out}),
                    try std.fmt.allocPrint(arena, "--user-data-dir={s}", .{profile}),
                    "--remote-debugging-port=0",
                }, true);
                errdefer child.kill(self.io);
                site.relay = try .ofChild(self.gpa, self.io, &child);
                return child;
            },
            else => return self.crane(arena, profile, log_path, "--remote-allow-origins=*"),
        }
    }

    /// What the client's address ends with once `asked`, whose log this is, can be asked; null before.
    fn whereAsked(self: *Hunt, arena: Allocator, site: *Site, log: []const u8) !?[]const u8 {
        switch (self.set) {
            .webdriver => {
                // (It says where it is before it listens there.)
                const address: Io.net.IpAddress = .{ .ip4 = Io.net.Ip4Address.loopback(site.relay.?.http) };
                const stream = address.connect(self.io, .{ .mode = .stream }) catch return null;
                stream.close(self.io);
                return "";
            },
            .mcp => {
                const out = try Io.Dir.cwd().realPathFileAlloc(self.io, self.options.out, arena);
                return try std.fmt.allocPrint(arena, "&dir={s}", .{out});
            },
            else => return try std.fmt.allocPrint(arena, "&at={s}", .{addressIn(log) orelse return null}),
        }
    }

    fn copied(arena: Allocator, end: End) Allocator.Error!End {
        return if (end == .ended) .{ .ended = try arena.dupe(u8, end.ended) } else end;
    }

    /// How many ms a page waits for a promise of a task. A client waits for its answer, however long: the tool gives up first.
    fn patience(self: *const Hunt) u32 {
        return if (self.set.asksAnother()) 3_600_000 else if (self.set.hasSteps()) 250 else 30;
    }

    /// One crane, until it has done its share or does not go on.
    fn turnOf(self: *Hunt, arena: Allocator, share: u32, shares: u32, first: u32, only: ?u32) !Turn {
        const io = self.io;
        const site = try Site.start(self.gpa, io, pageOf(self.set), self.script);
        defer site.stop();
        const log_path = try std.fmt.allocPrint(arena, "{s}/crane-{d}.log", .{ self.options.out, share });
        const profile = try std.fmt.allocPrint(arena, "{s}/profile-{d}", .{ self.options.out, share });
        Io.Dir.cwd().deleteTree(io, profile) catch {};
        defer Io.Dir.cwd().deleteTree(io, profile) catch {};
        var url: Io.Writer.Allocating = .init(arena);
        try url.writer.print("http://127.0.0.1:{d}/hunt?first={d}&share={d}&shares={d}&patience={d}", .{ site.port(), first, share, shares, self.patience() });
        if (only) |task| try url.writer.print("&only={d}", .{task});
        if (self.options.pairs) try url.writer.writeAll("&pairs=1");
        const is_client = self.set.asksAnother();
        var child = if (is_client) try self.askedOne(arena, site, profile, log_path) else try self.crane(arena, profile, log_path, url.written());
        var status: ?u32 = null;
        defer if (status == null) {
            std.posix.kill(-child.id.?, .KILL) catch {};
            _ = child.wait(io) catch {};
        };
        var turn: Turn = .{ .end = .hangs };
        var lines: usize = 0;
        var heard = Io.Timestamp.now(io, .awake);
        // Who asks, where that is not the page itself.
        const client_profile = try std.fmt.allocPrint(arena, "{s}-client", .{profile});
        var client: ?std.process.Child = null;
        defer if (client) |*asking| {
            std.posix.kill(-asking.id.?, .KILL) catch {};
            _ = asking.wait(io) catch {};
            Io.Dir.cwd().deleteTree(io, client_profile) catch {};
        };
        while (true) {
            if (is_client and client == null) if (try self.whereAsked(arena, site, Io.Dir.cwd().readFileAlloc(io, log_path, arena, .limited(1 << 20)) catch "")) |where| {
                try url.writer.writeAll(where);
                Io.Dir.cwd().deleteTree(io, client_profile) catch {};
                client = try self.crane(arena, client_profile, try std.fmt.allocPrint(arena, "{s}/client-{d}.log", .{ self.options.out, share }), url.written());
            };
            // What it said comes before how it ended: an ended one says no more.
            const over = exitOf(&child);
            const new = try site.linesFrom(arena, lines);
            lines += new.len;
            var is_done = false;
            for (new) |line| is_done = read(&turn, line) or is_done;
            if (new.len != 0) heard = .now(io, .awake);
            if (is_done) {
                turn.end = .done;
                break;
            }
            if (over) |code| {
                status = code;
                const log = Io.Dir.cwd().readFileAlloc(io, log_path, arena, .limited(64 << 20)) catch "";
                turn.end = .{ .ended = causeOf(log) orelse try std.fmt.allocPrint(arena, "status {d}", .{code}) };
                break;
            }
            // The program that serves WebDriver goes on when the browser that it drives has ended, and says so (src/webdriver/child.zig `sayItsEnd`).
            if (self.set == .webdriver) if (try self.saidInLog(log_path, "the browser ended by itself")) {
                try Io.sleep(io, .fromMilliseconds(200), .awake);
                const log = Io.Dir.cwd().readFileAlloc(io, log_path, arena, .limited(64 << 20)) catch "";
                turn.end = .{ .ended = causeOf(log) orelse "it ended by itself" };
                break;
            };
            if (memoryOf(io, child.id.?) > self.options.memory_mb) {
                turn.end = .memory;
                break;
            }
            // (A limit at which it is given up, and no measure of anything.)
            if (heard.durationTo(.now(io, .awake)).toMilliseconds() > @as(i64, self.options.limit_s) * 1000) break;
            try Io.sleep(io, .fromMilliseconds(20), .awake);
        }
        return turn;
    }

    fn saidInLog(self: *Hunt, log_path: []const u8, words: []const u8) Allocator.Error!bool {
        const log = Io.Dir.cwd().readFileAlloc(self.io, log_path, self.gpa, .limited(64 << 20)) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else false;
        defer self.gpa.free(log);
        return std.mem.indexOf(u8, log, words) != null;
    }
};

/// What `child` ended with, a signal as a shell has it (128 and more); null while it runs.
fn exitOf(child: *std.process.Child) ?u32 {
    var status: c_int = undefined;
    if (std.c.waitpid(child.id.?, &status, std.posix.W.NOHANG) == 0) return null;
    const bits: u32 = @bitCast(status);
    return if (std.posix.W.IFEXITED(bits)) std.posix.W.EXITSTATUS(bits) else 128 + @as(u32, @backingInt(std.posix.W.TERMSIG(bits)));
}

/// How many MB of memory process `id` has; 0 where no `/proc` says it.
fn memoryOf(io: Io, id: std.posix.pid_t) u64 {
    var name: [64]u8 = undefined;
    var text: [256]u8 = undefined;
    const statm = Io.Dir.cwd().readFile(io, std.fmt.bufPrint(&name, "/proc/{d}/statm", .{id}) catch return 0, &text) catch return 0;
    var words = std.mem.tokenizeScalar(u8, statm, ' ');
    _ = words.next();
    const pages = std.fmt.parseInt(u64, words.next() orelse return 0, 10) catch return 0;
    return pages * std.heap.pageSize() >> 20;
}

/// The line of `log` that says why the crane ended.
fn causeOf(log: []const u8) ?[]const u8 {
    for ([_][]const u8{ "panic: ", "Fatal error", "Check failed", "AddressSanitizer", "SIGSEGV", "SIGBUS", "SIGILL" }) |mark| {
        const at = std.mem.indexOf(u8, log, mark) orelse continue;
        const end = std.mem.indexOfScalarPos(u8, log, at, '\n') orelse log.len;
        return std.mem.trimEnd(u8, log[at..end], " \r");
    }
    return null;
}

/// Where the crane whose log this is listens for a client, once the whole line is there.
fn addressIn(log: []const u8) ?[]const u8 {
    const words = "DevTools listening on ";
    const start = (std.mem.indexOf(u8, log, words) orelse return null) + words.len;
    const end = std.mem.indexOfScalarPos(u8, log, start, '\n') orelse return null;
    return std.mem.trimEnd(u8, log[start..end], "\r");
}

fn writeEnd(w: *Io.Writer, end: End) Io.Writer.Error!void {
    switch (end) {
        .done => try w.writeAll("goes on"),
        .ended => |cause| try w.print("ended: {s}", .{cause}),
        .hangs => try w.writeAll("hangs"),
        .memory => try w.writeAll("too much memory"),
    }
}

/// What the pages of a set said at their end, `ran <n> threw <m>` and under it how often each error was thrown: all of them together, and the errors that were thrown most. A call that throws at its first argument
/// asked nothing of what is behind it, so many of one kind say what is to be made better here.
fn writeThrown(arena: Allocator, w: *Io.Writer, ran: []const []const u8) !void {
    var threw: u64 = 0;
    var kinds: std.StringArrayHashMapUnmanaged(u64) = .empty;
    for (ran) |text| {
        var lines = std.mem.splitScalar(u8, text, '\n');
        const first = lines.first();
        if (std.mem.lastIndexOfScalar(u8, first, ' ')) |space| threw += std.fmt.parseInt(u64, first[space + 1 ..], 10) catch 0;
        while (lines.next()) |line| {
            const space = std.mem.indexOfScalar(u8, line, ' ') orelse continue;
            const entry = try kinds.getOrPutValue(arena, line[space + 1 ..], 0);
            entry.value_ptr.* += std.fmt.parseInt(u64, line[0..space], 10) catch 0;
        }
    }
    const Most = struct {
        counts: []const u64,

        pub fn lessThan(self: @This(), a: usize, b: usize) bool {
            return self.counts[a] > self.counts[b];
        }
    };
    kinds.sort(Most{ .counts = kinds.values() });
    try w.print("  {d} threw\n", .{threw});
    for (kinds.keys()[0..@min(kinds.count(), 12)], kinds.values()[0..@min(kinds.count(), 12)]) |what, count| try w.print("    {d} {s}\n", .{ count, what });
}

fn writeFinding(w: *Io.Writer, finding: *const Finding) Io.Writer.Error!void {
    try w.print("{t}", .{finding.set});
    if (finding.task) |task| try w.print(":{d} {s}", .{ task.number, task.name }) else try w.writeAll(" before its first task");
    try w.writeAll(" | ");
    try writeEnd(w, finding.end);
    if (finding.again) |again| {
        try w.writeAll(" | alone: ");
        try writeEnd(w, again);
    }
}

fn readModel(arena: Allocator, io: Io, dirs: []const []const u8) ![]const u8 {
    var model: Model = .{ .arena = arena };
    for (dirs) |path| {
        var names: std.ArrayList([]const u8) = .empty;
        var dir = try Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
        defer dir.close(io);
        var entries = dir.iterate();
        while (try entries.next(io)) |entry| if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".idl")) try names.append(arena, try arena.dupe(u8, entry.name));
        // (A task has the same number on each host.)
        std.mem.sort([]const u8, names.items, {}, struct {
            fn less(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.less);
        for (names.items) |name| try model.add(try codegen.idl_parser.Parser.parse(arena, try dir.readFileAlloc(io, name, arena, .limited(10 << 20))));
    }
    var out: Io.Writer.Allocating = .init(arena);
    try model.write(&out.writer);
    return out.written();
}

/// `const PROTOCOL = [..]`: the domains of all `files`.
fn readProtocol(arena: Allocator, io: Io, files: []const []const u8) ![]const u8 {
    var out: Io.Writer.Allocating = .init(arena);
    try out.writer.writeAll("const PROTOCOL = [");
    for (files) |path| {
        const text = try Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(16 << 20));
        const description = try std.json.parseFromSliceLeaky(struct { domains: []const std.json.Value }, arena, text, .{ .ignore_unknown_fields = true });
        for (description.domains) |domain| try out.writer.print("{f},\n", .{std.json.fmt(domain, .{})});
    }
    try out.writer.writeAll("];\n");
    return out.written();
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const argv = try init.minimal.args.toSlice(arena);
    const options = parseOptions(arena, argv[1..]) catch |err| {
        std.debug.print("number_hunt: {t}\n{s}", .{ err, usage });
        std.process.exit(2);
    };
    var cases: std.ArrayList(Case) = .empty;
    for (options.case_files) |path| {
        var line: usize = 0;
        parseCases(arena, try Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(16 << 20)), &cases, &line) catch |err| {
            std.debug.print("number_hunt: {s}:{d}: {t}\n", .{ path, line, err });
            std.process.exit(2);
        };
    }
    try Io.Dir.cwd().createDirPath(io, options.out);
    var report: Io.Writer.Allocating = .init(arena);
    const w = &report.writer;
    var hunt: Hunt = .{ .gpa = init.gpa, .io = io, .options = options, .kept = .init(init.gpa) };
    defer hunt.kept.deinit();
    for (options.sets) |set| {
        hunt.set = set;
        hunt.script = try scriptOf(arena, set, if (set.hasCalls()) try readModel(arena, io, options.idl) else if (set == .client) try readProtocol(arena, io, options.protocol) else "", cases.items);
        hunt.asked = 0;
        hunt.count = null;
        hunt.open = "";
        hunt.ran = .empty;
        const threads = try arena.alloc(std.Thread, if (options.only == null) options.jobs else 1);
        for (threads, 0..) |*thread, share| thread.* = try .spawn(.{}, Hunt.work, .{ &hunt, @as(u32, @intCast(share)), @as(u32, @intCast(threads.len)) });
        for (threads) |thread| thread.join();
        if (hunt.failure) |err| return err;
        try w.print("{t}: {d} tasks, {d} asked\n", .{ set, hunt.count orelse 0, hunt.asked });
        if (hunt.open.len != 0) try w.print("  not asked, for {s}: {s}\n", .{ if (set == .client) "they would end the crane, or are none of its own" else "the page can make no object of them", hunt.open });
        try writeThrown(arena, w, hunt.ran.items);
    }
    try w.print("\n{d} did not come back\n", .{hunt.findings.items.len});
    for (hunt.findings.items) |*finding| {
        try w.writeAll("  ");
        try writeFinding(w, finding);
        if (finding.task) |task| try w.print("\n    again: --only={t}:{d}", .{ finding.set, task.number });
        try w.writeAll("\n");
    }
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.allocPrint(arena, "{s}/report.txt", .{options.out}), .data = report.written() });
    std.debug.print("{s}", .{report.written()});
    if (hunt.findings.items.len != 0) std.process.exit(1);
}

// ============================================================================
// Tests
// ============================================================================

test "a line of a file of cases is a kind, a tab and a text with NUMBER in it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var cases: std.ArrayList(Case) = .empty;
    var line: usize = 0;
    try parseCases(arena.allocator(), "# widths\nstyle\twidth: NUMBERpx\n\nsvg\t<rect width=\"NUMBER\"/>\n", &cases, &line);
    try testing.expectEqual(2, cases.items.len);
    try testing.expectEqual(.svg, cases.items[1].kind);
    try testing.expectEqualStrings("width: NUMBERpx", cases.items[0].text);
    try testing.expectError(error.NoNumber, parseCases(arena.allocator(), "# one\nstyle\twidth: 5px\n", &cases, &line));
    try testing.expectEqual(2, line);
    try testing.expectError(error.UnknownKind, parseCases(arena.allocator(), "styles\twidth: NUMBERpx", &cases, &line));
    try testing.expectError(error.NoTab, parseCases(arena.allocator(), "style width: NUMBERpx", &cases, &line));
}

test "what a page says is read as it comes, and the last task said is the one that it is in" {
    var turn: Turn = .{ .end = .hangs };
    try testing.expect(!read(&turn, "count 300\nopen Bluetooth USB"));
    try testing.expect(!read(&turn, "try 4 Jar.set of jar with 1e+300"));
    try testing.expect(!read(&turn, "try 17 Jar.set of jar {expires} with NaN"));
    try testing.expectEqual(300, turn.count.?);
    try testing.expectEqualStrings("Bluetooth USB", turn.open);
    try testing.expectEqual(17, turn.last.?.number);
    try testing.expectEqualStrings("Jar.set of jar {expires} with NaN", turn.last.?.name);
    try testing.expectEqual(2, turn.asked);
    try testing.expect(!read(&turn, "ran 2 threw 1\n  1 TypeError"));
    try testing.expect(read(&turn, "done"));
}

test "a finding says the task, how it ended there and how it did alone" {
    var buffer: [256]u8 = undefined;
    var w: Io.Writer = .fixed(&buffer);
    const log = "DevTools listening on ws://127.0.0.1:1/x\nCrane crashed unexpectedly!\nCause:      panic: integer overflow\nmore\n";
    try writeFinding(&w, &.{ .set = .calls, .task = .{ .number = 17, .name = "Jar.set of jar with 1e+300" }, .end = .{ .ended = causeOf(log).? }, .again = .done });
    try testing.expectEqualStrings("calls:17 Jar.set of jar with 1e+300 | ended: panic: integer overflow | alone: goes on", w.buffered());
    try testing.expectEqual(null, causeOf("DevTools listening on ws://127.0.0.1:1/x\n"));
}

test "what was thrown is counted over all pages, the most first" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var out: Io.Writer.Allocating = .init(arena.allocator());
    try writeThrown(arena.allocator(), &out.writer, &.{ "ran 9 threw 3\n1 RangeError: a\n2 TypeError: b", "ran 9 threw 4\n4 RangeError: a", "ran 9 threw 0" });
    try testing.expectEqualStrings("  7 threw\n    5 RangeError: a\n    2 TypeError: b\n", out.written());
}

test "the options name sets, files and one task" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualSlices(Set, &.{ .calls, .attributes, .steps }, (try parseOptions(a, &.{ "--crane=c", "--out=o" })).sets);
    const with_file = try parseOptions(a, &.{ "--crane=c", "--out=o", "--sets=steps", "--cases=one", "--cases=two" });
    try testing.expectEqualSlices(Set, &.{ .steps, .cases }, with_file.sets);
    try testing.expectEqual(2, with_file.case_files.len);
    const only = try parseOptions(a, &.{ "--crane=c", "--out=o", "--only=attributes:77" });
    try testing.expectEqualSlices(Set, &.{.attributes}, only.sets);
    try testing.expectEqual(77, only.only.?[1]);
    try testing.expect(!only.pairs and (try parseOptions(a, &.{ "--crane=c", "--out=o", "--pairs=1" })).pairs);
    try testing.expectError(error.UnknownSet, parseOptions(a, &.{ "--crane=c", "--out=o", "--sets=call" }));
    try testing.expectError(error.OptionMissing, parseOptions(a, &.{"--crane=c"}));
    try testing.expectError(error.UnknownOption, parseOptions(a, &.{ "--crane=c", "--out=o", "--set=calls" }));
}

test "a set of a worker is the page's own script in a worker, and the page only starts it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]struct { Set, Set }{ .{ .worker, .calls }, .{ .worker_steps, .steps } }) |pair| {
        try testing.expectEqualStrings(try scriptOf(a, pair[1], "const OPS = [];", &.{}), try scriptOf(a, pair[0], "const OPS = [];", &.{}));
        try testing.expect(std.mem.indexOf(u8, pageOf(pair[0]), "new Worker('/hunt.js' + location.search)") != null);
        try testing.expect(std.mem.indexOf(u8, pageOf(pair[1]), "<script src=/hunt.js>") != null);
    }
    try testing.expectEqualSlices(Set, &.{ .worker, .worker_steps }, (try parseOptions(a, &.{ "--crane=c", "--out=o", "--sets=worker,worker_steps" })).sets);
}

test "the set of a client has the protocol's own description, and its page is told where the asked crane listens" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const script = try scriptOf(a, .client, "const PROTOCOL = [{\"domain\": \"Page\"}];", &.{});
    try testing.expect(std.mem.indexOf(u8, script, "const PROTOCOL = ").? < std.mem.indexOf(u8, script, "run(tasks").?);
    try testing.expectEqualStrings("ws://127.0.0.1:4711/devtools/browser/0b-1", addressIn("x\nDevTools listening on ws://127.0.0.1:4711/devtools/browser/0b-1\n").?);
    // Half a line is no address yet.
    try testing.expectEqual(null, addressIn("DevTools listening on ws://127.0.0.1:47"));
    try testing.expectEqual(null, addressIn(""));
}

test "the script of a set has the common part before it, and the cases as they are written" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const script = try scriptOf(arena.allocator(), .cases, "", &.{.{ .kind = .svg, .text = "<rect width=\"NUMBER\"/>" }});
    const case = std.mem.indexOf(u8, script, "[\"svg\", \"<rect width=\\\"NUMBER\\\"/>\"],").?;
    try testing.expect(std.mem.indexOf(u8, script, "const NUMBERS = ").? < case);
    try testing.expect(std.mem.indexOf(u8, script, "run(tasks") != null);
}

test "each kind of worker has the calls and the steps, started by its page" {
    for ([_]struct { Set, Set, []const u8 }{
        .{ .shared, .shared_steps, "new SharedWorker('/hunt.js' + location.search)" },
        .{ .service, .service_steps, "navigator.serviceWorker.register('/hunt.js' + location.search)" },
    }) |row| {
        try testing.expect(row[0].hasCalls() and row[1].hasSteps());
        for ([_]Set{ row[0], row[1] }) |set| try testing.expect(std.mem.indexOf(u8, pageOf(set), row[2]) != null);
    }
}

test "the sets of WebDriver and the MCP server ask another program, and WebDriver's has to be named" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectError(error.OptionMissing, parseOptions(a, &.{ "--crane=c", "--out=o", "--sets=webdriver" }));
    try testing.expectEqualStrings("w", (try parseOptions(a, &.{ "--crane=c", "--out=o", "--sets=webdriver", "--webdriver=w" })).webdriver);
    _ = try parseOptions(a, &.{ "--crane=c", "--out=o", "--sets=mcp" });
    for ([_]Set{ .client, .webdriver, .mcp }) |set| {
        try testing.expect(set.asksAnother());
        const script = try scriptOf(a, set, "", &.{});
        try testing.expect(std.mem.indexOf(u8, script, "const SENT = ").? < std.mem.indexOf(u8, script, "run(tasks").?);
    }
    try testing.expect(!Set.service.asksAnother());
}

test "an answer over HTTP is its status and what is behind its head" {
    const status, const at = try headOf("HTTP/1.1 400 Bad Request\r\nContent-Length: 2\r\n\r\n{}");
    try testing.expectEqual(std.http.Status.bad_request, status);
    try testing.expectEqual("HTTP/1.1 400 Bad Request\r\nContent-Length: 2\r\n\r\n".len, at);
    for ([_][]const u8{ "", "HTTP/1.1 200 OK\r\n", "SOCKS\r\n\r\n", "HTTP/1.1 x\r\n\r\n" }) |none| try testing.expectError(error.NoAnswer, headOf(none));
}

test "a line of the MCP server is the answer where it has the number of the question, and not one of its own" {
    try testing.expect(isAnswer(testing.allocator, "{\"jsonrpc\": \"2.0\", \"id\": 4, \"result\": {}}"));
    // One that could not be read is answered without its number.
    try testing.expect(isAnswer(testing.allocator, "{\"jsonrpc\": \"2.0\", \"id\": null, \"error\": {\"code\": -32700, \"message\": \"\"}}"));
    try testing.expect(!isAnswer(testing.allocator, "{\"jsonrpc\": \"2.0\", \"id\": 0, \"method\": \"roots/list\"}"));
    try testing.expect(!isAnswer(testing.allocator, "{\"jsonrpc\": \"2.0\", \"method\": \"notifications/message\", \"params\": {}}"));
    try testing.expect(!isAnswer(testing.allocator, "no message"));
}
