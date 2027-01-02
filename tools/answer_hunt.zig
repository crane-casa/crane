//! answer_hunt: what a server sends, made extreme. An agent's browser meets servers that nobody chose, and what one of them says may end no browser, hold it, or fill the machine's memory (GitHub #2723).
//!
//!     zig build answer-hunt
//!     ./zig-out/bin/answer_hunt --crane=<binary> --out=<dir> [--sets=answers,changed] [--files=<dir>]... [--changes=<n>] [--seed=<n>] [--jobs=<n>] [--limit=<seconds>] [--memory=<MB>]
//!                               [--only=<set>:<task>]
//!
//! What is asked:
//!
//! - `answers`: each line of answer_hunt/answers.txt with each value (answer_hunt/answers.zig), in each way that the line names (answer_hunt/hunt.js): status lines, headers, framing, event streams, sockets, codings and the
//!   documents that a server can send, a place at a time. A new place is a line there.
//! - `changed`: good files, and each with `--changes` changes by chance from `--seed` (answer_hunt/changed.zig): pictures, fonts, sounds, tracks, XML, and bodies in a coding. Without `--files` the files are those of the
//!   web tests that are named below (`own_files`). No file is larger than `most_of_file`.
//!
//! The server is this tool's own, on the loopback interface, and nothing else is asked. What a page shows is not looked at. A run asks that the crane goes on: that it does not end, that it is heard of within the limit, and that it does
//! not take more memory than one (on Linux). The page says each task before it does it, so the last one said is what ended it; another crane goes on behind it, and that task is asked again alone.
//!
//! `<out>/report.txt` has what did not come back, how to ask each again, and how much was asked. **A clean run says nothing of** HTTP/2, a page's own process, a client that looks on, nor of two places at once. The exit status is
//! 1 where anything did not come back.
const std = @import("std");
const answers = @import("answer_hunt/answers.zig");
const changed = @import("answer_hunt/changed.zig");
const watch = @import("number_hunt/watch.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const testing = std.testing;
const End = watch.End;

const Set = enum { answers, changed };

/// Folders and files of the web tests that are small and of every kind.
const own_files = [_][]const u8{ "tests/wpt/images", "tests/wpt/fonts", "tests/wpt/css/css-fonts/resources", "tests/wpt/css/css-fonts/support/fonts", "tests/wpt/fetch/content-encoding/br/resources", "tests/wpt/fetch/content-encoding/gzip/resources", "tests/wpt/fetch/content-encoding/zstd/resources", "tests/wpt/webvtt/parsing/file-parsing/support", "tests/platform/fixtures", "tests/platform/fixtures/webp", "tests/platform/fixtures/avif", "tests/platform/fixtures/colors", "tests/platform/fixtures/fonts" };
const most_of_file = 300 << 10;

const Options = struct {
    crane: []const u8 = "",
    out: []const u8 = "",
    sets: []const Set = &.{ .answers, .changed },
    files: []const []const u8 = &own_files,
    /// Of each file, beside the file itself.
    changes: u32 = 100,
    seed: u64 = 1,
    jobs: u32 = 4,
    limit_s: u32 = 30,
    memory_mb: u32 = 4096,
    /// One task of one set, by its number there.
    only: ?struct { Set, u32 } = null,
};

const usage =
    \\usage: answer_hunt --crane=<binary> --out=<dir> [--sets=answers,changed] [--files=<dir>]... [--changes=<n>] [--seed=<n>] [--jobs=<n>] [--limit=<seconds>] [--memory=<MB>] [--only=<set>:<task>]
    \\
;

fn parseOptions(arena: Allocator, args: []const []const u8) !Options {
    var options: Options = .{};
    var files: std.ArrayList([]const u8) = .empty;
    for (args) |arg| {
        const equals = std.mem.indexOfScalar(u8, arg, '=') orelse return error.UnknownOption;
        const name, const value = .{ arg[0..equals], arg[equals + 1 ..] };
        const which = std.meta.stringToEnum(enum { @"--crane", @"--out", @"--sets", @"--files", @"--changes", @"--seed", @"--jobs", @"--limit", @"--memory", @"--only" }, name) orelse return error.UnknownOption;
        switch (which) {
            .@"--crane" => options.crane = value,
            .@"--out" => options.out = value,
            .@"--files" => try files.append(arena, value),
            .@"--changes" => options.changes = try std.fmt.parseInt(u32, value, 10),
            .@"--seed" => options.seed = try std.fmt.parseInt(u64, value, 10),
            .@"--jobs" => options.jobs = try std.fmt.parseInt(u32, value, 10),
            .@"--limit" => options.limit_s = try std.fmt.parseInt(u32, value, 10),
            .@"--memory" => options.memory_mb = try std.fmt.parseInt(u32, value, 10),
            .@"--only" => {
                const colon = std.mem.indexOfScalar(u8, value, ':') orelse return error.UnknownOption;
                options.only = .{ std.meta.stringToEnum(Set, value[0..colon]) orelse return error.UnknownSet, try std.fmt.parseInt(u32, value[colon + 1 ..], 10) };
            },
            .@"--sets" => {
                var names = std.mem.tokenizeScalar(u8, value, ',');
                var sets: std.ArrayList(Set) = .empty;
                while (names.next()) |one| try sets.append(arena, std.meta.stringToEnum(Set, one) orelse return error.UnknownSet);
                options.sets = sets.items;
            },
        }
    }
    if (options.crane.len == 0 or options.out.len == 0 or options.jobs == 0 or options.limit_s == 0) return error.OptionMissing;
    if (files.items.len != 0) options.files = files.items;
    if (options.only) |only| options.sets = try arena.dupe(Set, &.{only[0]});
    return options;
}

// ============================================================================
// What is asked
// ============================================================================

const File = struct { name: []const u8, kind: *const changed.Kind, bytes: []const u8 };

/// The files of `dirs` that are of a kind, in an order that is the same on every host: by the order of `dirs`, and by name.
fn readFiles(arena: Allocator, io: Io, dirs: []const []const u8) ![]const File {
    var out: std.ArrayList(File) = .empty;
    for (dirs) |path| {
        var dir = Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |err| {
            std.debug.print("answer_hunt: {s}: {t}\n", .{ path, err });
            return err;
        };
        defer dir.close(io);
        var names: std.ArrayList([]const u8) = .empty;
        var entries = dir.iterate();
        while (try entries.next(io)) |entry| if (entry.kind == .file and changed.kindOf(entry.name) != null) try names.append(arena, try arena.dupe(u8, entry.name));
        std.mem.sort([]const u8, names.items, {}, struct {
            fn less(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.lessThan(u8, a, b);
            }
        }.less);
        for (names.items) |name| {
            const bytes = dir.readFileAlloc(io, name, arena, .limited(most_of_file)) catch |err| if (err == error.StreamTooLong) continue else return err;
            try out.append(arena, .{ .name = name, .kind = changed.kindOf(name).?, .bytes = bytes });
        }
    }
    return out.items;
}

/// The answers of a set, by their numbers, which the page's addresses have.
const Asked = union(Set) {
    answers: []const answers.Answer,
    changed: struct { files: []const File, each: u32, seed: u64 },

    /// The bytes that go over the connection; null for no such answer. `is_plain`: a body whose coding nobody says.
    fn bytesOf(self: *const Asked, arena: Allocator, number: u32, key: []const u8, is_plain: bool) !?[]const u8 {
        switch (self.*) {
            .answers => |all| return if (number < all.len) try answers.assemble(arena, &all[number], key, is_plain) else null,
            .changed => |*of| {
                if (number / of.each >= of.files.len) return null;
                const file = &of.files[number / of.each];
                const body = try changed.change(arena, file.kind, file.bytes, of.seed, number % of.each);
                const head = if (file.kind.way != .coded) try std.fmt.allocPrint(arena, "Content-Type: {s}", .{file.kind.type}) else if (is_plain) "Content-Type: text/plain" else try std.fmt.allocPrint(arena, "Content-Encoding: {s}", .{file.kind.type});
                return try std.fmt.allocPrint(arena, "HTTP/1.1 200 OK\r\n{s}\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{ head, body.len, body });
            },
        }
    }

    /// The page's script: `TASKS`, and hunt.js.
    fn script(self: *const Asked, arena: Allocator) Allocator.Error![]const u8 {
        var out: Io.Writer.Allocating = .init(arena);
        self.writeScript(arena, &out.writer) catch return error.OutOfMemory;
        return out.written();
    }

    fn writeScript(self: *const Asked, arena: Allocator, w: *Io.Writer) !void {
        try w.writeAll("const TASKS = [");
        switch (self.*) {
            .answers => |all| for (all, 0..) |*answer, number| {
                var name: Io.Writer.Allocating = .init(arena);
                try answer.name(&name.writer);
                for (answer.ways) |way| try w.print("[{d}, \"{t}\", {f}],\n", .{ number, way, std.json.fmt(name.written(), .{}) });
            },
            .changed => |*of| for (of.files, 0..) |*file, i| for (0..of.each) |n| try w.print("[{d}, \"{t}\", \"{s} {d}\"],\n", .{ i * of.each + n, file.kind.way, file.name, n }),
        }
        try w.writeAll("];\n");
        try w.writeAll(@embedFile("answer_hunt/hunt.js"));
    }
};

/// The server that one crane asks, and what its page says.
const Site = struct {
    gpa: Allocator,
    io: Io,
    asked: *const Asked,
    script: []const u8,
    listener: Io.net.Server,
    thread: ?std.Thread = null,
    stopping: std.atomic.Value(bool) = .init(false),
    active: std.atomic.Value(u32) = .init(0),
    mutex: Io.Mutex = .init,
    /// Each a line, in their order. OWNED.
    said: std.ArrayList([]const u8) = .empty,

    fn start(gpa: Allocator, io: Io, asked: *const Asked, script: []const u8) !*Site {
        const self = try gpa.create(Site);
        errdefer gpa.destroy(self);
        const address: Io.net.IpAddress = .{ .ip4 = Io.net.Ip4Address.loopback(0) };
        self.* = .{ .gpa = gpa, .io = io, .asked = asked, .script = script, .listener = try address.listen(io, .{ .reuse_address = true }) };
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

    /// One question, and its answer's bytes as they are: no library that makes sound answers stands between.
    fn serve(self: *Site, stream: Io.net.Stream) void {
        defer _ = self.active.fetchSub(1, .acq_rel);
        defer stream.close(self.io);
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        var in: [32 * 1024]u8 = undefined;
        var out: [64 * 1024]u8 = undefined;
        var reader = stream.reader(self.io, &in);
        var writer = stream.writer(self.io, &out);
        // (A browser that ends, or goes away in the middle of an answer, is what the hunt watches, not this.)
        self.answer(arena.allocator(), &reader.interface, &writer.interface) catch return;
        writer.interface.flush() catch return;
        stream.shutdown(self.io, .send) catch return;
        // What it still says is read, for a while: to end with something unread would take the end of the answer from it.
        _ = reader.interface.discardShort(1 << 20) catch return;
    }

    fn answer(self: *Site, arena: Allocator, reader: *Io.Reader, w: *Io.Writer) !void {
        const question = try Question.read(arena, reader);
        if (std.mem.eql(u8, question.path, "/said")) {
            const line = try reader.readAlloc(self.gpa, question.length);
            {
                self.mutex.lockUncancelable(self.io);
                defer self.mutex.unlock(self.io);
                self.said.append(self.gpa, line) catch |err| {
                    self.gpa.free(line);
                    return err;
                };
            }
            return w.writeAll("HTTP/1.1 204 Said\r\nConnection: close\r\n\r\n");
        }
        const page = "<!doctype html><meta charset=utf-8><title>answer_hunt</title><body><script src=/hunt.js></script>";
        if (std.mem.eql(u8, question.path, "/hunt")) return writeSound(w, "text/html; charset=utf-8", page);
        if (std.mem.eql(u8, question.path, "/hunt.js")) return writeSound(w, "text/javascript; charset=utf-8", self.script);
        const number = if (std.mem.startsWith(u8, question.path, "/answer/")) std.fmt.parseInt(u32, question.path["/answer/".len..], 10) catch null else null;
        const bytes = try self.asked.bytesOf(arena, number orelse return w.writeAll(none), question.key, std.mem.eql(u8, question.query, "plain")) orelse return w.writeAll(none);
        try w.writeAll(bytes);
    }

    const none = "HTTP/1.1 404 None\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";

    fn writeSound(w: *Io.Writer, type_: []const u8, body: []const u8) !void {
        try w.print("HTTP/1.1 200 OK\r\nContent-Type: {s}\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{ type_, body.len });
        try w.writeAll(body);
    }

    /// Copies in `arena` of what was said from `from` on.
    fn linesFrom(self: *Site, arena: Allocator, from: usize) ![]const []const u8 {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const out = try arena.alloc([]const u8, self.said.items.len - from);
        for (out, self.said.items[from..]) |*to, line| to.* = try arena.dupe(u8, line);
        return out;
    }
};

/// What a browser asks, as far as this server looks at it.
const Question = struct {
    path: []const u8 = "",
    query: []const u8 = "",
    length: usize = 0,
    /// Its Sec-WebSocket-Key.
    key: []const u8 = "",

    fn read(arena: Allocator, reader: *Io.Reader) !Question {
        var self: Question = .{};
        var words = std.mem.splitScalar(u8, try lineOf(reader), ' ');
        _ = words.first();
        const target = try arena.dupe(u8, words.next() orelse return error.NoQuestion);
        const mark = std.mem.indexOfScalar(u8, target, '?');
        self.path = target[0 .. mark orelse target.len];
        self.query = if (mark) |at| target[at + 1 ..] else "";
        while (true) {
            const line = try lineOf(reader);
            if (line.len == 0) return self;
            const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
            const value = std.mem.trim(u8, line[colon + 1 ..], " ");
            if (std.ascii.eqlIgnoreCase(line[0..colon], "content-length")) self.length = try std.fmt.parseInt(usize, value, 10);
            if (std.ascii.eqlIgnoreCase(line[0..colon], "sec-websocket-key")) self.key = try arena.dupe(u8, value);
        }
    }

    /// The next line, without its end; of the reader's buffer.
    fn lineOf(reader: *Io.Reader) ![]const u8 {
        return std.mem.trimEnd(u8, try reader.takeDelimiterInclusive('\n'), "\r\n");
    }
};

// ============================================================================
// The hunt
// ============================================================================

const Task = struct { number: u32, name: []const u8 };

const Finding = struct { set: Set, task: ?Task, end: End, again: ?End = null };

const Turn = struct { end: End, last: ?Task = null, asked: u32 = 0, count: ?u32 = null, threw: u32 = 0 };

/// What a page's line says, into `turn`. Whether it is done.
fn read(turn: *Turn, line: []const u8) bool {
    var words = std.mem.splitScalar(u8, line, ' ');
    const first = words.first();
    if (std.mem.eql(u8, first, "try")) {
        const number = std.fmt.parseInt(u32, words.next() orelse return false, 10) catch return false;
        turn.last = .{ .number = number, .name = words.rest() };
        turn.asked += 1;
    } else if (std.mem.eql(u8, first, "count")) {
        turn.count = std.fmt.parseInt(u32, words.rest(), 10) catch null;
    } else if (std.mem.eql(u8, first, "ran")) {
        if (std.mem.lastIndexOfScalar(u8, line, ' ')) |space| turn.threw = std.fmt.parseInt(u32, line[space + 1 ..], 10) catch 0;
    }
    return std.mem.eql(u8, line, "done");
}

const Hunt = struct {
    gpa: Allocator,
    io: Io,
    options: Options,
    set: Set = .answers,
    asked: *const Asked = undefined,
    script: []const u8 = "",
    mutex: Io.Mutex = .init,
    kept: std.heap.ArenaAllocator,
    findings: std.ArrayList(Finding) = .empty,
    /// Of the set that is asked now.
    count: u32 = 0,
    done: u32 = 0,
    threw: u32 = 0,
    failure: ?anyerror = null,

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
        const only = if (self.options.only) |only| only[1] else null;
        var first: u32 = 0;
        for (0..most_findings) |_| {
            var arena: std.heap.ArenaAllocator = .init(self.gpa);
            defer arena.deinit();
            const turn = try self.turnOf(arena.allocator(), share, shares, first, only);
            const again: ?End = if (turn.end == .done or turn.last == null or only != null) null else (try self.turnOf(arena.allocator(), share, shares, 0, turn.last.?.number)).end;
            try self.keep(&turn, again);
            if (turn.end == .done or turn.last == null or only != null) return;
            first = turn.last.?.number + 1;
        }
    }

    fn keep(self: *Hunt, turn: *const Turn, again: ?End) !void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        const arena = self.kept.allocator();
        self.done += turn.asked;
        self.threw += turn.threw;
        self.count = turn.count orelse self.count;
        if (turn.end == .done) return;
        const finding: Finding = .{
            .set = self.set,
            .task = if (turn.last) |last| .{ .number = last.number, .name = try arena.dupe(u8, last.name) } else null,
            .end = try turn.end.copy(arena),
            .again = if (again) |end| try end.copy(arena) else null,
        };
        try self.findings.append(arena, finding);
        var line: [512]u8 = undefined;
        var w: Io.Writer = .fixed(&line);
        writeFinding(&w, &finding) catch {};
        std.debug.print("{s}\n", .{w.buffered()});
    }

    /// One crane, until it has done its share or does not go on.
    fn turnOf(self: *Hunt, arena: Allocator, share: u32, shares: u32, first: u32, only: ?u32) !Turn {
        const io = self.io;
        const site = try Site.start(self.gpa, io, self.asked, self.script);
        defer site.stop();
        const log_path = try std.fmt.allocPrint(arena, "{s}/crane-{d}.log", .{ self.options.out, share });
        const profile = try std.fmt.allocPrint(arena, "{s}/profile-{d}", .{ self.options.out, share });
        Io.Dir.cwd().deleteTree(io, profile) catch {};
        defer Io.Dir.cwd().deleteTree(io, profile) catch {};
        var url: Io.Writer.Allocating = .init(arena);
        try url.writer.print("http://127.0.0.1:{d}/hunt?first={d}&share={d}&shares={d}&patience=1000", .{ site.port(), first, share, shares });
        if (only) |task| try url.writer.print("&only={d}", .{task});
        const log = try Io.Dir.cwd().createFile(io, log_path, .{ .truncate = true });
        var child = child: {
            defer log.close(io);
            const argv = [_][]const u8{ self.options.crane, "--remote-debugging-port=0", "--mcp-port=off", try std.fmt.allocPrint(arena, "--user-data-dir={s}", .{profile}), url.written() };
            break :child try std.process.spawn(io, .{ .argv = &argv, .stdin = .ignore, .stdout = .{ .file = log }, .stderr = .{ .file = log }, .pgid = 0 });
        };
        var is_over = false;
        defer if (!is_over) {
            std.posix.kill(-child.id.?, .KILL) catch {};
            _ = child.wait(io) catch {};
        };
        var turn: Turn = .{ .end = .hangs };
        var lines: usize = 0;
        var heard = Io.Timestamp.now(io, .awake);
        while (true) {
            // What it said comes before how it ended: an ended one says no more.
            const over = watch.exitOf(&child);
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
                is_over = true;
                const said = Io.Dir.cwd().readFileAlloc(io, log_path, arena, .limited(64 << 20)) catch "";
                turn.end = .{ .ended = watch.causeOf(said) orelse try std.fmt.allocPrint(arena, "status {d}", .{code}) };
                break;
            }
            if (watch.memoryOf(io, child.id.?) > self.options.memory_mb) {
                turn.end = .memory;
                break;
            }
            // (A limit at which it is given up, and no measure of anything.)
            if (heard.durationTo(.now(io, .awake)).toMilliseconds() > @as(i64, self.options.limit_s) * 1000) break;
            try Io.sleep(io, .fromMilliseconds(20), .awake);
        }
        return turn;
    }
};

fn writeFinding(w: *Io.Writer, finding: *const Finding) Io.Writer.Error!void {
    try w.print("{t}", .{finding.set});
    if (finding.task) |task| try w.print(":{d} {s}", .{ task.number, task.name }) else try w.writeAll(" before its first task");
    try w.writeAll(" | ");
    try finding.end.write(w);
    if (finding.again) |again| {
        try w.writeAll(" | alone: ");
        try again.write(w);
    }
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const argv = try init.minimal.args.toSlice(arena);
    const options = parseOptions(arena, argv[1..]) catch |err| {
        std.debug.print("answer_hunt: {t}\n{s}", .{ err, usage });
        std.process.exit(2);
    };
    try Io.Dir.cwd().createDirPath(io, options.out);
    var report: Io.Writer.Allocating = .init(arena);
    const w = &report.writer;
    var hunt: Hunt = .{ .gpa = init.gpa, .io = io, .options = options, .kept = .init(init.gpa) };
    defer hunt.kept.deinit();
    for (options.sets) |set| {
        const asked: Asked = switch (set) {
            .answers => answers: {
                var line: usize = 0;
                break :answers .{ .answers = try answers.read(arena, @embedFile("answer_hunt/answers.txt"), &line) };
            },
            .changed => .{ .changed = .{ .files = try readFiles(arena, io, options.files), .each = options.changes + 1, .seed = options.seed } },
        };
        hunt.set = set;
        hunt.asked = &asked;
        hunt.script = try asked.script(arena);
        hunt.count = 0;
        hunt.done = 0;
        hunt.threw = 0;
        const threads = try arena.alloc(std.Thread, if (options.only == null) options.jobs else 1);
        for (threads, 0..) |*thread, share| thread.* = try .spawn(.{}, Hunt.work, .{ &hunt, @as(u32, @intCast(share)), @as(u32, @intCast(threads.len)) });
        for (threads) |thread| thread.join();
        if (hunt.failure) |err| return err;
        try w.print("{t}: {d} tasks, {d} asked, {d} threw", .{ set, hunt.count, hunt.done, hunt.threw });
        if (asked == .changed) try w.print("; {d} files, seed {d}", .{ asked.changed.files.len, options.seed });
        try w.writeAll("\n");
    }
    try w.print("\n{d} did not come back\n", .{hunt.findings.items.len});
    for (hunt.findings.items) |*finding| {
        try w.writeAll("  ");
        try writeFinding(w, finding);
        if (finding.task) |task| {
            try w.print("\n    again: --only={t}:{d}", .{ finding.set, task.number });
            // (A task's number is that of these files, these changes and this seed.)
            if (finding.set == .changed) try w.print(" --changes={d} --seed={d}", .{ options.changes, options.seed });
        }
        try w.writeAll("\n");
    }
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.allocPrint(arena, "{s}/report.txt", .{options.out}), .data = report.written() });
    std.debug.print("{s}", .{report.written()});
    if (hunt.findings.items.len != 0) std.process.exit(1);
}

test "the options" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const all = try parseOptions(a, &.{ "--crane=a", "--out=b", "--sets=changed", "--files=c", "--files=d", "--changes=5", "--seed=9", "--jobs=2", "--limit=3", "--memory=4" });
    try testing.expectEqualSlices(Set, &.{.changed}, all.sets);
    try testing.expectEqual(2, all.files.len);
    try testing.expectEqual(9, all.seed);
    const one = try parseOptions(a, &.{ "--crane=a", "--out=b", "--only=changed:77" });
    try testing.expectEqualSlices(Set, &.{.changed}, one.sets);
    try testing.expectEqual(77, one.only.?[1]);
    try testing.expectError(error.OptionMissing, parseOptions(a, &.{"--out=b"}));
    try testing.expectError(error.UnknownSet, parseOptions(a, &.{ "--crane=a", "--out=b", "--sets=x" }));
    try testing.expectError(error.UnknownOption, parseOptions(a, &.{"--what=b"}));
}

test "what a page says" {
    var turn: Turn = .{ .end = .hangs };
    try testing.expect(!read(&turn, "count 12"));
    try testing.expect(!read(&turn, "try 7 frame head X: a b"));
    try testing.expect(!read(&turn, "ran 3 threw 2"));
    try testing.expectEqual(12, turn.count.?);
    try testing.expectEqual(7, turn.last.?.number);
    try testing.expectEqualStrings("frame head X: a b", turn.last.?.name);
    try testing.expectEqual(2, turn.threw);
    try testing.expectEqual(1, turn.asked);
    try testing.expect(read(&turn, "done"));
}

test "what a browser asks" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var reader: Io.Reader = .fixed("POST /answer/5?plain HTTP/1.1\r\nHost: a\r\ncontent-length: 3\r\nSec-WebSocket-Key: x==\r\n\r\nabc");
    const question = try Question.read(arena.allocator(), &reader);
    try testing.expectEqualStrings("/answer/5", question.path);
    try testing.expectEqualStrings("plain", question.query);
    try testing.expectEqual(3, question.length);
    try testing.expectEqualStrings("x==", question.key);
    try testing.expectEqualStrings("abc", try reader.take(3));
}
