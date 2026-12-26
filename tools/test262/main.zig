//! ECMA-262's own tests (test262) in the release crane: each in a realm of its
//! own of a page, in sloppy and in strict code as it asks, and what each gives
//! held to the list of those that are known not to pass (GitHub #1355).
//!
//!     zig build test262 -Dtest262 [-Dv8-extra-flags=<flags>] [-- <option>...]
//!
//!     test262 --tests=<test262's checkout> --crane=<program> --known=<list>
//!         [--out=<dir>] [--jobs=<n>] [--part=<text in a test's path>]...
//!         [--update]
//!
//! It exits 0 when every run passes but those on the list, and 1 when one that
//! is not on it fails, or one on it passes: the list says what is, so a change
//! of either kind is a change of the list, in the commit that made it
//! (`--update` writes it). `--out` has each run's outcome, for a comparison of
//! two programs or two sets of the engine's flags with `diff`.
//!
//! The tests are those of the revision that the linked V8 pins (build.zig.zon),
//! so V8's own answers are known to be the same but for what a page changes: its
//! realms, modules, `import()`, `document.all` and microtasks are the engine
//! adapter's and the DOM's. It takes half a minute on eight processors. It runs
//! at each change of V8, of the flags that it starts with, or of one of those
//! hooks (docs/building-v8.md, "When V8's Version Changes").
//!
//! Forty runs are one page, and a page is one process: when one ends its
//! process, or the page has no end, each of the forty has a process of its own.
//! Left out are the tests with agents of their own (`$262.agent`), which a page's
//! realm cannot start and wait for as they ask.
//!
//! A tool: std only, on the host.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;

pub const metadata = @import("metadata.zig");
const Metadata = metadata.Metadata;

const runs_a_page = 40;
/// Seconds that a page of forty may take, and one of a single run.
const page_limit = 100;
const single_limit = 40;
const passed = "pass";

/// A test in one of its modes.
const Run = struct {
    test_index: u32,
    strict: bool,
    outcome: []const u8 = "",
};

const Test = struct {
    /// Its path below test/, with `/`.
    name: []const u8,
    says: Metadata,
};

const Options = struct {
    tests: []const u8,
    crane: []const u8,
    known: []const u8,
    out: ?[]const u8 = null,
    jobs: usize,
    parts: []const []const u8 = &.{},
    update: bool = false,
};

const usage =
    \\usage: test262 --tests=<test262's checkout> --crane=<program> --known=<list>
    \\           [--out=<dir>] [--jobs=<n>] [--part=<text in a test's path>]... [--update]
    \\
;

pub fn main(init: std.process.Init) !u8 {
    const io = init.io;
    var arena_state: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const options = parseArgs(arena, try init.minimal.args.toSlice(arena)) orelse {
        try Io.File.stderr().writeStreamingAll(io, usage);
        return 2;
    };

    var session: Session = try .init(init.gpa, arena, io, options);
    defer session.deinit();
    if (session.runs.len == 0) {
        try say(io, "no test of {s} has {s} in its path\n", .{ options.tests, if (options.parts.len > 0) options.parts[0] else "" });
        return 2;
    }
    const began = Io.Timestamp.now(io, .awake);
    try session.runAll();
    const seconds = began.durationTo(.now(io, .awake)).toSeconds();

    var pass: usize = 0;
    for (session.runs) |run| pass += @intFromBool(std.mem.eql(u8, run.outcome, passed));
    try say(io, "test262: {d} of {d} runs of {d} tests pass, in {d} s\n", .{ pass, session.runs.len, session.tests.len, seconds });

    const lines = try session.linesOf(arena);
    if (options.out) |dir| {
        try Io.Dir.cwd().createDirPath(io, dir);
        const path = try std.fs.path.join(arena, &.{ dir, "outcomes.tsv" });
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = try joined(arena, lines, .all) });
    }
    if (options.update) {
        if (options.parts.len > 0) {
            try say(io, "--update writes the whole list: without --part\n", .{});
            return 2;
        }
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = options.known, .data = try std.mem.concat(arena, u8, &.{ known_head, try joined(arena, lines, .not_passed) }) });
        try say(io, "{s}: {d} runs that do not pass\n", .{ options.known, session.runs.len - pass });
        return 0;
    }
    const known = Io.Dir.cwd().readFileAlloc(io, options.known, arena, .limited(64 << 20)) catch |err| {
        try say(io, "{s}: {t}\n", .{ options.known, err });
        return 2;
    };
    const beside = try compare(arena, known, lines);
    try report(io, beside.failed, "do not pass and are not on the list", options.known);
    try report(io, beside.mended, "pass and are on the list still: `-- --update` takes them out", options.known);
    return @intFromBool(beside.failed.len + beside.mended.len > 0);
}

fn parseArgs(arena: Allocator, args: []const []const u8) ?Options {
    var tests: ?[]const u8 = null;
    var crane: ?[]const u8 = null;
    var known: ?[]const u8 = null;
    var parts: std.ArrayList([]const u8) = .empty;
    var options: Options = .{ .tests = "", .crane = "", .known = "", .jobs = std.Thread.getCpuCount() catch 4 };
    for (args[1..]) |arg| {
        if (valueAfter(arg, "--tests=")) |v| {
            tests = v;
        } else if (valueAfter(arg, "--crane=")) |v| {
            crane = v;
        } else if (valueAfter(arg, "--known=")) |v| {
            known = v;
        } else if (valueAfter(arg, "--out=")) |v| {
            options.out = v;
        } else if (valueAfter(arg, "--jobs=")) |v| {
            options.jobs = std.fmt.parseInt(usize, v, 10) catch return null;
        } else if (valueAfter(arg, "--part=")) |v| {
            parts.append(arena, v) catch return null;
        } else if (std.mem.eql(u8, arg, "--update")) {
            options.update = true;
        } else return null;
    }
    options.tests = tests orelse return null;
    options.crane = crane orelse return null;
    options.known = known orelse return null;
    options.parts = parts.items;
    return if (options.jobs == 0) null else options;
}

fn valueAfter(arg: []const u8, prefix: []const u8) ?[]const u8 {
    return if (std.mem.startsWith(u8, arg, prefix)) arg[prefix.len..] else null;
}

fn say(io: Io, comptime format: []const u8, args: anytype) !void {
    var buffer: [4096]u8 = undefined;
    var writer = Io.File.stdout().writerStreaming(io, &buffer);
    try writer.interface.print(format, args);
    try writer.interface.flush();
}

// ---- the list of the runs that are known not to pass ----

const known_head =
    \\# The runs of test262 that do not pass in Crane (tools/test262/main.zig; GitHub #1355): the test, the code it runs in, and what comes
    \\# instead. Written by `zig build test262 -Dtest262 -- --update`, never by hand.
    \\
;

/// One run in a line: test, mode and outcome, with a tab between them.
const Line = struct {
    /// "built-ins/Array/length.js\tstrict".
    run: []const u8,
    outcome: []const u8,

    fn before(_: void, a: Line, b: Line) bool {
        return std.mem.lessThan(u8, a.run, b.run);
    }
};

fn joined(arena: Allocator, lines: []const Line, which: enum { all, not_passed }) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    for (lines) |line| {
        if (which == .not_passed and std.mem.eql(u8, line.outcome, passed)) continue;
        try out.writer.print("{s}\t{s}\n", .{ line.run, line.outcome });
    }
    return out.toOwnedSlice();
}

const Beside = struct {
    /// Runs that do not pass and are not on the list.
    failed: []const Line,
    /// Runs on the list that pass.
    mended: []const Line,
};

/// The runs `lines` beside the list `known`. A run on the list that was not made
/// - another part of the tests was asked for - says nothing; what a failure says
/// is not held to the list, only that it is one.
fn compare(arena: Allocator, known: []const u8, lines: []const Line) !Beside {
    var on_list: std.StringHashMapUnmanaged(void) = .empty;
    var it = std.mem.tokenizeScalar(u8, known, '\n');
    while (it.next()) |line| {
        if (line[0] == '#') continue;
        const mode = std.mem.indexOfScalar(u8, line, '\t') orelse continue;
        const end = std.mem.indexOfScalarPos(u8, line, mode + 1, '\t') orelse line.len;
        try on_list.put(arena, line[0..end], {});
    }
    var failed: std.ArrayList(Line) = .empty;
    var mended: std.ArrayList(Line) = .empty;
    for (lines) |line| {
        const good = std.mem.eql(u8, line.outcome, passed);
        if (good == on_list.contains(line.run)) try (if (good) &mended else &failed).append(arena, line);
    }
    return .{ .failed = failed.items, .mended = mended.items };
}

fn report(io: Io, lines: []const Line, what: []const u8, known: []const u8) !void {
    if (lines.len == 0) return;
    try say(io, "\n{d} run{s} {s} ({s}):\n", .{ lines.len, if (lines.len == 1) "" else "s", what, known });
    const shown = lines[0..@min(lines.len, 60)];
    for (shown) |line| try say(io, "  {s}\t{s}\n", .{ line.run, line.outcome });
    if (shown.len < lines.len) try say(io, "  ... and {d} more\n", .{lines.len - shown.len});
}

// ---- the runs ----

/// One opening of a page: the runs that it has, and what it gave.
const Load = struct {
    runs: []Run,
    /// Set when the outcomes have come, or the program has ended: the picture
    /// that holds the page's load event is answered then.
    over: Io.Event = .unset,
    /// The body that the page sent, in the session's allocator.
    sent: ?[]u8 = null,
    /// The answers that read this at the moment: it is on a worker's stack.
    readers: std.atomic.Value(u32) = .init(0),
};

const Session = struct {
    gpa: Allocator,
    /// For what lives as long as the session, by the main thread alone.
    arena: Allocator,
    io: Io,
    options: Options,
    tests: []const Test,
    runs: []Run,
    /// harness/'s files, by their paths below it.
    harness: std.StringHashMapUnmanaged([]const u8),
    root: Io.Dir,
    listener: Io.net.Server,
    accepting: std.Thread = undefined,
    stopping: std.atomic.Value(bool) = .init(false),
    active: std.atomic.Value(u32) = .init(0),

    lock: Io.Mutex = .init,
    // Under `lock`:
    loads: std.AutoHashMapUnmanaged(u32, *Load) = .empty,
    next_load: u32 = 0,
    next_page: usize = 0,
    /// The outcomes' texts.
    texts: std.heap.ArenaAllocator,

    fn init(gpa: Allocator, arena: Allocator, io: Io, options: Options) !Session {
        var checkout = try Io.Dir.cwd().openDir(io, options.tests, .{});
        defer checkout.close(io);
        var harness: std.StringHashMapUnmanaged([]const u8) = .empty;
        for (try filesBelow(arena, io, checkout, "harness")) |name| {
            try harness.put(arena, name, try checkout.readFileAlloc(io, try std.fs.path.join(arena, &.{ "harness", name }), arena, .limited(16 << 20)));
        }
        const root = try checkout.openDir(io, "test", .{ .iterate = true });
        errdefer root.close(io);

        var tests: std.ArrayList(Test) = .empty;
        var runs: std.ArrayList(Run) = .empty;
        for (try filesBelow(arena, io, checkout, "test")) |name| {
            // (A fixture is a part of another test.)
            if (std.mem.indexOf(u8, name, "_FIXTURE") != null or !wanted(options.parts, name)) continue;
            const source = try root.readFileAlloc(io, name, gpa, .limited(16 << 20));
            defer gpa.free(source);
            const says = try metadata.read(arena, source);
            if (says.agents) continue;
            const index: u32 = @intCast(tests.items.len);
            try tests.append(arena, .{ .name = name, .says = says });
            const modes = says.modes();
            if (modes.sloppy) try runs.append(arena, .{ .test_index = index, .strict = false });
            if (modes.strict) try runs.append(arena, .{ .test_index = index, .strict = true });
        }
        const address: Io.net.IpAddress = .{ .ip4 = Io.net.Ip4Address.loopback(0) };
        return .{
            .gpa = gpa,
            .arena = arena,
            .io = io,
            .options = options,
            .tests = tests.items,
            .runs = runs.items,
            .harness = harness,
            .root = root,
            .listener = try address.listen(io, .{ .reuse_address = true }),
            .texts = .init(gpa),
        };
    }

    fn deinit(s: *Session) void {
        s.listener.deinit(s.io);
        s.root.close(s.io);
        s.loads.deinit(s.gpa);
        s.texts.deinit();
    }

    fn runAll(s: *Session) !void {
        s.accepting = try .spawn(.{}, acceptLoop, .{s});
        const workers = try s.arena.alloc(std.Thread, s.options.jobs);
        for (workers) |*worker| worker.* = try .spawn(.{}, work, .{s});
        for (workers) |worker| worker.join();
        // A connection of our own wakes the accept that waits.
        s.stopping.store(true, .release);
        const address: Io.net.IpAddress = .{ .ip4 = Io.net.Ip4Address.loopback(s.listener.socket.address.getPort()) };
        const wake: ?Io.net.Stream = address.connect(s.io, .{ .mode = .stream }) catch null;
        s.accepting.join();
        if (wake) |stream| stream.close(s.io);
        while (s.active.load(.acquire) != 0) std.Thread.yield() catch {};
    }

    fn work(s: *Session) void {
        while (true) {
            s.lock.lockUncancelable(s.io);
            const page = s.next_page;
            s.next_page += 1;
            s.lock.unlock(s.io);
            const from = page * runs_a_page;
            if (from >= s.runs.len) return;
            const runs = s.runs[from..@min(from + runs_a_page, s.runs.len)];
            if (s.open(runs, page_limit)) |_| continue;
            for (runs) |*run| if (s.open(run[0..1], single_limit)) |ending| {
                run.outcome = s.text("the process: {s}", .{ending});
            };
        }
    }

    /// Open a page with `runs` in a process of its own, and give each its
    /// outcome. How the process ended, when it did not give them all.
    fn open(s: *Session, runs: []Run, limit_s: u32) ?[]const u8 {
        var load: Load = .{ .runs = runs };
        s.lock.lockUncancelable(s.io);
        const id = s.next_load;
        s.next_load += 1;
        const known = s.loads.put(s.gpa, id, &load);
        s.lock.unlock(s.io);
        known catch return "no memory for it";
        defer {
            // None finds it after this, and who has found it is waited for.
            s.lock.lockUncancelable(s.io);
            _ = s.loads.remove(id);
            s.lock.unlock(s.io);
            while (load.readers.load(.acquire) != 0) std.Thread.yield() catch {};
            if (load.sent) |body| s.gpa.free(body);
        }
        var url_buffer: [64]u8 = undefined;
        const url = std.fmt.bufPrint(&url_buffer, "http://127.0.0.1:{d}/page?load={d}", .{ s.listener.socket.address.getPort(), id }) catch unreachable;
        const ended = std.process.run(s.gpa, s.io, .{
            .argv = &.{ s.options.crane, "--dump-dom", url },
            .timeout = (Io.Timeout{ .duration = .{ .clock = .awake, .raw = .fromSeconds(limit_s) } }).toDeadline(s.io),
        });
        load.over.set(s.io);
        const result = ended catch |err| return s.text("{t}", .{err});
        defer s.gpa.free(result.stdout);
        defer s.gpa.free(result.stderr);
        if (!result.term.success()) return s.text("{f}", .{result.term});
        s.lock.lockUncancelable(s.io);
        const body = load.sent;
        s.lock.unlock(s.io);
        return if (s.take(runs, body orelse return "without an outcome")) null else "without every outcome";
    }

    /// Give `runs` the outcomes that `body` has for them, a JSON array of
    /// strings. False when it has another number of them.
    fn take(s: *Session, runs: []Run, body: []const u8) bool {
        const parsed = std.json.parseFromSlice([]const []const u8, s.gpa, body, .{}) catch return false;
        defer parsed.deinit();
        if (parsed.value.len != runs.len) return false;
        for (runs, parsed.value) |*run, outcome| run.outcome = if (std.mem.eql(u8, outcome, passed)) passed else s.text("{s}", .{outcome});
        return true;
    }

    /// `format` in a text of one line that lives as long as the session.
    fn text(s: *Session, comptime format: []const u8, args: anytype) []const u8 {
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        const all = std.fmt.allocPrint(s.texts.allocator(), format, args) catch return "no memory for what it says";
        for (all) |*byte| if (byte.* < 0x20) {
            byte.* = ' ';
        };
        // Cut between two characters.
        var end = @min(all.len, 200);
        while (end > 0 and end < all.len and all[end] & 0xC0 == 0x80) end -= 1;
        return all[0..end];
    }

    /// Every run's line, in the order of their names.
    fn linesOf(s: *Session, arena: Allocator) ![]const Line {
        const lines = try arena.alloc(Line, s.runs.len);
        for (lines, s.runs) |*line, run| line.* = .{
            .run = try std.fmt.allocPrint(arena, "{s}\t{s}", .{ s.tests[run.test_index].name, if (run.strict) "strict" else "sloppy" }),
            .outcome = run.outcome,
        };
        std.mem.sortUnstable(Line, lines, {}, Line.before);
        return lines;
    }

    // ---- the server ----

    fn acceptLoop(s: *Session) void {
        while (!s.stopping.load(.acquire)) {
            const stream = s.listener.accept(s.io) catch continue;
            if (s.stopping.load(.acquire)) return stream.close(s.io);
            _ = s.active.fetchAdd(1, .acq_rel);
            const thread = std.Thread.spawn(.{}, serve, .{ s, stream }) catch {
                _ = s.active.fetchSub(1, .acq_rel);
                stream.close(s.io);
                continue;
            };
            thread.detach();
        }
    }

    fn serve(s: *Session, stream: Io.net.Stream) void {
        defer _ = s.active.fetchSub(1, .acq_rel);
        defer stream.close(s.io);
        var in: [16 * 1024]u8 = undefined;
        var out: [16 * 1024]u8 = undefined;
        var reader = stream.reader(s.io, &in);
        var writer = stream.writer(s.io, &out);
        var http: std.http.Server = .init(&reader.interface, &writer.interface);
        while (true) {
            var request = http.receiveHead() catch return;
            const keep_alive = request.head.keep_alive;
            s.answer(&request) catch return;
            if (!keep_alive) return;
        }
    }

    fn answer(s: *Session, request: *std.http.Server.Request) !void {
        const asked: Asked = .of(request.head.target);
        switch (asked) {
            .page => |id| {
                const load = s.loadOf(id) orelse return respond(request, .not_found, "text/plain", "");
                defer _ = load.readers.fetchSub(1, .release);
                var body: std.Io.Writer.Allocating = .init(s.gpa);
                defer body.deinit();
                try s.writePage(&body.writer, load.runs, id);
                return respond(request, .ok, "text/html", body.written());
            },
            .hold => |id| {
                if (s.loadOf(id)) |load| {
                    defer _ = load.readers.fetchSub(1, .release);
                    load.over.waitTimeout(s.io, .{ .duration = .{ .clock = .awake, .raw = .fromSeconds(page_limit) } }) catch {};
                }
                return respond(request, .ok, "image/png", "");
            },
            .outcomes => |id| {
                var buffer: [4096]u8 = undefined;
                const body = try (try request.readerExpectContinue(&buffer)).allocRemaining(s.gpa, .limited(16 << 20));
                s.lock.lockUncancelable(s.io);
                defer s.lock.unlock(s.io);
                if (s.loads.get(id)) |load| if (load.sent == null) {
                    load.sent = body;
                    load.over.set(s.io);
                    return respond(request, .ok, "text/plain", "");
                };
                s.gpa.free(body);
                return respond(request, .not_found, "text/plain", "");
            },
            .file => |path| {
                var path_buffer: [1024]u8 = undefined;
                const name = decoded(path, &path_buffer) orelse return respond(request, .not_found, "text/plain", "");
                const bytes = s.root.readFileAlloc(s.io, name, s.gpa, .limited(16 << 20)) catch return respond(request, .not_found, "text/plain", "");
                defer s.gpa.free(bytes);
                return respond(request, .ok, if (std.mem.endsWith(u8, name, ".json")) "application/json" else if (std.mem.endsWith(u8, name, ".js")) "text/javascript" else "text/plain", bytes);
            },
            .nothing => return respond(request, .not_found, "text/plain", ""),
        }
    }

    /// The load `id`, which stays until the caller has counted itself out of its
    /// `readers`; null once its process has ended.
    fn loadOf(s: *Session, id: u32) ?*Load {
        s.lock.lockUncancelable(s.io);
        defer s.lock.unlock(s.io);
        const load = s.loads.get(id) orelse return null;
        _ = load.readers.fetchAdd(1, .acquire);
        return load;
    }

    fn writePage(s: *Session, w: *std.Io.Writer, runs: []const Run, id: u32) !void {
        // The picture holds the page's load event until every outcome is there.
        try w.print("<!doctype html><meta charset=utf-8><title>test262</title><body><img src=\"/hold?load={d}\"><script>const LOAD = {d}, HARNESS = {{", .{ id, id });
        // Each file once: a page's tests share most of theirs.
        for ([_][]const u8{ "assert.js", "sta.js", "doneprintHandle.js" }) |file| try s.writeHarness(w, file);
        for (runs, 0..) |run, i| next: for (s.tests[run.test_index].says.includes) |file| {
            for (runs[0..i]) |earlier| for (s.tests[earlier.test_index].says.includes) |theirs| if (std.mem.eql(u8, file, theirs)) continue :next;
            try s.writeHarness(w, file);
        };
        try w.writeAll("}, TESTS = [");
        for (runs) |run| {
            const t = s.tests[run.test_index];
            try w.writeAll("{name:");
            try writeString(w, t.name);
            try w.print(",strict:{},async:{},raw:{},module:{},includes:[", .{ run.strict, t.says.is_async, t.says.raw, t.says.module });
            for (t.says.includes) |file| {
                try writeString(w, file);
                try w.writeByte(',');
            }
            try w.writeAll("],negative:");
            if (t.says.negative) |negative| {
                try w.writeAll("{phase:");
                try writeString(w, negative.phase);
                try w.writeAll(",type:");
                try writeString(w, negative.type);
                try w.writeByte('}');
            } else try w.writeAll("null");
            // (A module is loaded by its address.)
            if (!t.says.module) {
                const source = s.root.readFileAlloc(s.io, t.name, s.gpa, .limited(16 << 20)) catch return error.WriteFailed;
                defer s.gpa.free(source);
                try w.writeAll(",text:");
                try writeString(w, source);
            }
            try w.writeAll("},");
        }
        try w.writeAll("];\n" ++ @embedFile("page.js") ++ "</script>");
    }

    fn writeHarness(s: *Session, w: *std.Io.Writer, file: []const u8) !void {
        try writeString(w, file);
        try w.writeByte(':');
        try writeString(w, s.harness.get(file) orelse "throw new Error('no such file in harness/')");
        try w.writeByte(',');
    }
};

/// The files *.js below `dir`'s `name`, by their paths below it, in order.
fn filesBelow(arena: Allocator, io: Io, dir: Io.Dir, name: []const u8) ![]const []const u8 {
    var root = try dir.openDir(io, name, .{ .iterate = true });
    defer root.close(io);
    var walker = try root.walk(arena);
    defer walker.deinit();
    var files: std.ArrayList([]const u8) = .empty;
    while (try walker.next(io)) |entry| {
        if (entry.kind == .file and std.mem.endsWith(u8, entry.path, ".js")) try files.append(arena, try arena.dupe(u8, entry.path));
    }
    std.mem.sortUnstable([]const u8, files.items, {}, struct {
        fn before(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.lessThan(u8, a, b);
        }
    }.before);
    return files.items;
}

fn wanted(parts: []const []const u8, name: []const u8) bool {
    if (parts.len == 0) return true;
    for (parts) |part| if (std.mem.indexOf(u8, name, part) != null) return true;
    return false;
}

/// What a request's target asks for.
const Asked = union(enum) {
    page: u32,
    hold: u32,
    outcomes: u32,
    /// A file below test/, percent-encoded.
    file: []const u8,
    nothing,

    fn of(target: []const u8) Asked {
        if (valueAfter(target, "/test/")) |path| return .{ .file = path[0 .. std.mem.indexOfAny(u8, path, "?#") orelse path.len] };
        const at = std.mem.indexOf(u8, target, "?load=") orelse return .nothing;
        const id = std.fmt.parseInt(u32, target[at + "?load=".len ..], 10) catch return .nothing;
        inline for (.{ "page", "hold", "outcomes" }) |what| {
            if (std.mem.eql(u8, target[0..at], "/" ++ what)) return @unionInit(Asked, what, id);
        }
        return .nothing;
    }
};

/// The path `encoded` below test/, without its percent signs; null for one
/// that leads out of it.
fn decoded(encoded: []const u8, buffer: []u8) ?[]const u8 {
    if (encoded.len > buffer.len) return null;
    @memcpy(buffer[0..encoded.len], encoded);
    const path = std.Uri.percentDecodeInPlace(buffer[0..encoded.len]);
    if (path.len == 0 or path[0] == '/' or std.mem.indexOfAny(u8, path, "\\\x00") != null) return null;
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |segment| if (segment.len == 0 or std.mem.eql(u8, segment, "..") or std.mem.eql(u8, segment, ".")) return null;
    return path;
}

/// Every answer is this page's own and of no other origin's: it is isolated,
/// so that it has SharedArrayBuffer.
fn respond(request: *std.http.Server.Request, status: std.http.Status, content_type: []const u8, body: []const u8) !void {
    return request.respond(body, .{ .status = status, .extra_headers = &.{
        .{ .name = "content-type", .value = content_type },
        .{ .name = "cache-control", .value = "no-store" },
        .{ .name = "cross-origin-opener-policy", .value = "same-origin" },
        .{ .name = "cross-origin-embedder-policy", .value = "require-corp" },
        .{ .name = "cross-origin-resource-policy", .value = "same-origin" },
    } });
}

/// `text` as a string of JavaScript in a script element: JSON's, without what
/// would end the element or, in the page's text, a line.
fn writeString(w: *std.Io.Writer, text: []const u8) !void {
    try w.writeByte('"');
    var i: usize = 0;
    while (i < text.len) : (i += 1) switch (text[i]) {
        '"', '\\' => |c| try w.writeAll(&.{ '\\', c }),
        0...0x1F, '<' => |c| try w.print("\\u{x:0>4}", .{c}),
        0xE2 => if (std.mem.startsWith(u8, text[i..], "\u{2028}") or std.mem.startsWith(u8, text[i..], "\u{2029}")) {
            try w.print("\\u{x}", .{0x2028 + @as(u16, text[i + 2] - 0xA8)});
            i += 2;
        } else try w.writeByte(0xE2),
        else => |c| try w.writeByte(c),
    };
    try w.writeByte('"');
}

const testing = std.testing;

test {
    _ = metadata;
}

test "a text in a page's script: nothing ends the element, a line or the string" {
    var buffer: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try writeString(&w, "a\"b\\c</script>\r\n\u{2028}\u{2029}\u{20AC}\x00");
    try testing.expectEqualStrings("\"a\\\"b\\\\c\\u003c/script>\\u000d\\u000a\\u2028\\u2029\u{20AC}\\u0000\"", w.buffered());
}

test "what a request asks for" {
    try testing.expectEqual(Asked{ .page = 17 }, Asked.of("/page?load=17"));
    try testing.expectEqual(Asked{ .hold = 0 }, Asked.of("/hold?load=0"));
    try testing.expectEqual(Asked{ .outcomes = 5 }, Asked.of("/outcomes?load=5"));
    try testing.expectEqualStrings("language/a%20b.js", Asked.of("/test/language/a%20b.js?x").file);
    for ([_][]const u8{ "/", "/page", "/page?load=x", "/favicon.ico", "/other?load=1" }) |target| try testing.expectEqual(Asked.nothing, Asked.of(target));
}

test "a path below test/, and none that leads out of it" {
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("language/a b.js", decoded("language/a%20b.js", &buffer).?);
    for ([_][]const u8{ "", "/etc/passwd", "../harness/sta.js", "a/%2e%2e/%2e%2e/b.js", "a//b.js", "a\\b.js", &@as([65]u8, @splat('x')) }) |path| try testing.expect(decoded(path, &buffer) == null);
}

test "the runs beside the list: a new failure, one that is mended, and nothing of a part that did not run" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const lines = [_]Line{
        .{ .run = "a.js\tsloppy", .outcome = passed },
        .{ .run = "a.js\tstrict", .outcome = "TypeError: x" },
        .{ .run = "b.js\tsloppy", .outcome = passed },
        .{ .run = "b.js\tstrict", .outcome = "SyntaxError: another text than the list's" },
    };
    const known = known_head ++ "b.js\tsloppy\tTypeError: y\nb.js\tstrict\tSyntaxError: z\nnot/run.js\tsloppy\tTypeError: q\n";
    const beside = try compare(a, known, &lines);
    try testing.expectEqual(@as(usize, 1), beside.failed.len);
    try testing.expectEqualStrings("a.js\tstrict", beside.failed[0].run);
    try testing.expectEqual(@as(usize, 1), beside.mended.len);
    try testing.expectEqualStrings("b.js\tsloppy", beside.mended[0].run);

    // What --update writes is what the next comparison is content with.
    const again = try compare(a, try std.mem.concat(a, u8, &.{ known_head, try joined(a, &lines, .not_passed) }), &lines);
    try testing.expectEqual(@as(usize, 0), again.failed.len + again.mended.len);
}

test "the options: what must be there, and what may" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const given = parseArgs(a, &.{ "test262", "--tests=/t", "--crane=/c", "--known=/k", "--part=RegExp", "--part=language/", "--jobs=3", "--update" }).?;
    try testing.expectEqualStrings("/c", given.crane);
    try testing.expectEqual(@as(usize, 3), given.jobs);
    try testing.expect(given.update and given.out == null);
    try testing.expect(wanted(given.parts, "built-ins/RegExp/x.js") and wanted(given.parts, "language/y.js") and !wanted(given.parts, "annexB/z.js"));
    try testing.expect(wanted(&.{}, "annexB/z.js"));
    for ([_][]const []const u8{ &.{"test262"}, &.{ "test262", "--tests=/t", "--crane=/c" }, &.{ "test262", "--tests=/t", "--crane=/c", "--known=/k", "--jobs=0" }, &.{ "test262", "--tests=/t", "--crane=/c", "--known=/k", "--what" } }) |args| {
        try testing.expect(parseArgs(a, args) == null);
    }
}
