//! damaged_pictures: the pictures of strangers with some of their bytes changed, as many as there is time for, through the door of a page's picture
//! (tests/platform/picture_damage.zig), with the code, the modes and the checks of the program that ships. A checked sum that does not fit and C's undefined
//! behaviour both end the process there, and a page has only to show the file (GitHub #1535, #1541, #1566).
//!
//!     zig build damaged-pictures -Dtarget=<the release's> -Dcpu=baseline
//!     ./zig-out/bin/damaged_pictures --out=<dir> [--formats=png,svg] [--turns=<n>] [--seed=<n>] [--jobs=<n>] [--seconds=<n>] <file or dir>...
//!     ./zig-out/bin/damaged_pictures --one=<file> [--formats=<its format>]
//!     ./zig-out/bin/damaged_pictures --say=1 [--formats=png,svg] <file or dir>...
//!
//! docs/releasing.md, "Damaged pictures", says when it runs, and with which files.
//!
//! The files that it begins with are the ones that it is given, told apart by how they begin. Each goes through the door as it is; those that are pictures then,
//! of no more than four million pixels, are what the turns begin with. Each turn takes one and changes it, or makes a drawing of nothing but words that its
//! reader knows; a seed and a turn are always the same bytes. Workers go through the turns, each a process of its own that says where it is in memory that both
//! see: when one ends, stands still for `--seconds`, takes more memory than a picture of its size may, or has two pictures of one file, the turn is known, and
//! another worker goes on behind it.
//!
//! With `--give=<n>` the files of the first n turns are written into `<out>/<format>/` instead, for pages that show them in the browser itself.
//!
//! What ended a worker is tried again alone, told from the others by the functions that it was in, and made as small as it still does it.
//! `<out>/report.txt` has them all; `<out>/<format>-<n>` are the files, and `<format>-longest` and `<format>-largest` those of the turns that took the most
//! time and memory. The exit status is 1 when anything ended a worker.

const std = @import("std");
const builtin = @import("builtin");
const damage = @import("picture_damage");
const said_by = damage.crash_words;
/// Whether the program is the one with guarded_malloc.zig in malloc's place, and whether that stands there on this system.
const asks_for_guards = @import("damaged_pictures_options").guarded;
const is_guarded = asks_for_guards and builtin.os.tag == .linux;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Format = damage.Format;

const Options = struct {
    out: []const u8 = "",
    formats: []const u8 = "png,gif,bmp,ico,jpeg,webp,avif,svg",
    turns: u64 = 1_000_000,
    seed: u64 = 1,
    jobs: usize = 4,
    /// How long a turn may stand still.
    seconds: u64 = 10,
    /// Nothing is decoded but the files as they are: the changed files of so many turns are written into `<out>/<format>/`, for a page to show them.
    give: u64 = 0,
    one: []const u8 = "",
    /// Nothing is changed: a line for each file, what it is, its size and a hash of its pixels. Two builds that draw alike say the same. With 2 the mean colors
    /// of its fields stand there too (`damage.fields`), for another browser's to be set beside them.
    say: u8 = 0,
    /// A worker's own: its turns, its files and where it says how far it is.
    worker: []const u8 = "",
    first: u64 = 0,
    end: u64 = 0,
    files: []const u8 = "",
    /// Of a worker that goes through the files as they are, one a turn: where it says of each what it is, a `Verdict`.
    verdicts: []const u8 = "",
};

/// What a file is as it is: no picture, one that turns begin with, one that takes too long for that.
const Verdict = enum(u8) { none, picture, large };
const most_pixels = 1 << 22;

const usage =
    \\usage: damaged_pictures --out=<dir> [--formats=png,svg] [--turns=<n>] [--seed=<n>] [--jobs=<n>] [--seconds=<n>] <file or dir>...
    \\       damaged_pictures --one=<file> [--formats=<its format>]
    \\       damaged_pictures --say=1 [--formats=png,svg] <file or dir>...
    \\
;

fn parseOptions(arena: Allocator, args: []const []const u8, paths: *std.ArrayList([]const u8)) !Options {
    var options: Options = .{};
    for (args) |arg| {
        if (!std.mem.startsWith(u8, arg, "--")) {
            try paths.append(arena, arg);
            continue;
        }
        const at = std.mem.findScalar(u8, arg, '=') orelse return error.UnknownOption;
        const value = arg[at + 1 ..];
        inline for (@typeInfo(Options).@"struct".field_names) |name| {
            if (std.mem.eql(u8, arg[2..at], name)) {
                const T = @TypeOf(@field(options, name));
                @field(options, name) = if (T == []const u8) value else try std.fmt.parseInt(T, value, 10);
                break;
            }
        } else return error.UnknownOption;
    }
    return options;
}

/// Where a worker is, in a file that it and its parent have in their memory.
const State = extern struct {
    turn: u64,
    stage: damage.Stage,
    /// The worker has gone through all of its turns.
    finished: u32,
    whole: u64,
    damaged: u64,
    refused: u64,
    /// The turn that took the longest, and how long, in nanoseconds.
    longest: u64,
    longest_turn: u64,
    /// The turn after which the process had taken more memory than before, and how much, in bytes.
    largest: u64,
    largest_turn: u64,
    /// A turn whose header and pixels do not agree, or that took more memory than it may: it ends the worker as a crash would, with this.
    wrong: Wrong,
    padding: u32 = 0,

    const Wrong = enum(u32) { nothing, header, pixels, memory, twice };
};

/// The most memory that a picture may take while it is decoded: what the widest samples of a decoder are for its pixels, some for each byte of the file, and some
/// for any; a drawing has a bound of its own (svg.zig), which is more.
fn mostMemory(format: Format, pixels: u64, len: usize) u64 {
    const any: u64 = if (is_guarded) 512 << 20 else if (format == .svg) 192 << 20 else 64 << 20;
    // (A guarded block has pages of its own.)
    return any + 24 * pixels + 64 * @as(u64, len);
}

fn maxResident() u64 {
    const usage_now = std.posix.getrusage(0);
    const max: u64 = @intCast(usage_now.maxrss);
    return if (builtin.os.tag == .macos) max else max * 1024;
}

fn now(io: Io) u64 {
    return @intCast(Io.Clock.awake.now(io).nanoseconds);
}

/// The first `len` bytes of a file, in the memory of every process that asks for them.
fn shared(io: Io, path: []const u8, len: usize) ![]align(std.heap.page_size_min) u8 {
    const file = try Io.Dir.cwd().openFile(io, path, .{ .mode = .read_write });
    defer file.close(io);
    return std.posix.mmap(null, len, .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, file.handle, 0);
}

/// A new file of `len` bytes, all 0, so shared.
fn sharedNew(io: Io, path: []const u8, len: usize) ![]align(std.heap.page_size_min) u8 {
    const file = try Io.Dir.cwd().createFile(io, path, .{ .read = true });
    try file.setLength(io, len);
    file.close(io);
    return shared(io, path, len);
}

// ----------------------------------------------------------------------------
// A worker
// ----------------------------------------------------------------------------

const Loaded = struct {
    files: []const []const u8,

    /// The files whose names are the lines of `list`.
    fn of(arena: Allocator, io: Io, list: []const u8) !Loaded {
        const names = try Io.Dir.cwd().readFileAlloc(io, list, arena, .limited(64 << 20));
        var files: std.ArrayList([]const u8) = .empty;
        var lines = std.mem.tokenizeScalar(u8, names, '\n');
        while (lines.next()) |name| try files.append(arena, try Io.Dir.cwd().readFileAlloc(io, name, arena, .limited(1 << 30)));
        return .{ .files = files.items };
    }
};

fn work(io: Io, arena: Allocator, options: Options) !void {
    const format = std.meta.stringToEnum(Format, options.formats) orelse return error.UnknownFormat;
    const loaded: Loaded = try .of(arena, io, options.files);
    const state: *volatile State = @ptrCast((try shared(io, options.worker, @sizeOf(State))).ptr);
    const verdicts: ?[]u8 = if (options.verdicts.len > 0) try shared(io, options.verdicts, loaded.files.len) else null;
    // The allocator of the pictures of a page is libc's in the program that ships.
    const gpa = std.heap.c_allocator;
    var damager: damage.Damager = .{ .gpa = gpa, .format = format, .files = loaded.files };
    defer damager.deinit();
    var stage: damage.Stage = .none;
    const base = maxResident();
    var before = now(io);
    for (options.first..options.end) |turn| {
        state.turn = turn;
        const bytes = if (verdicts != null) loaded.files[@intCast(turn)] else try damager.make(options.seed, turn);
        // (Written through at each stage: the compiler may keep `stage` to itself, the process may end in any.)
        const result = through(gpa, format, bytes, &stage, state) catch |err| {
            state.wrong = switch (err) {
                error.HeaderSaysOtherwise => .header,
                error.PixelsMissing => .pixels,
                error.NotOfTheFileAlone => .twice,
                error.OutOfMemory => .memory,
            };
            std.process.exit(3);
        };
        switch (result.became) {
            .whole => state.whole += 1,
            .damaged => state.damaged += 1,
            .refused => state.refused += 1,
        }
        if (verdicts) |all| all[@intCast(turn)] = @backingInt(@as(Verdict, if (result.became == .refused) .none else if (result.pixels() > most_pixels) .large else .picture));
        const after = now(io);
        if (after - before > state.longest) {
            state.longest = after - before;
            state.longest_turn = turn;
        }
        before = after;
        const resident = maxResident();
        if (resident > state.largest) {
            state.largest = resident;
            state.largest_turn = turn;
            if (resident - base > mostMemory(format, result.pixels(), bytes.len)) {
                state.wrong = .memory;
                std.process.exit(3);
            }
        }
    }
    state.finished = 1;
}

extern fn guarded_exact(len: usize) callconv(.c) ?[*]u8;
extern fn guarded_fill(byte: u8) callconv(.c) void;
extern "c" fn mallopt(parameter: c_int, value: c_int) c_int;

/// From now on what the C library's malloc gives is full of `byte`, where there is a way to say so: a decoder that asks it itself (libjpeg-turbo) finds that in
/// what it does not write.
fn fillHeap(byte: u8) void {
    if (is_guarded) return guarded_fill(byte);
    // M_PERTURB, of which a new block has the other bits.
    if (comptime builtin.target.isGnuLibC()) _ = mallopt(-6, ~byte);
}

/// `bytes`, which nobody can read behind, where the program can see to it.
fn exactly(bytes: []const u8) error{OutOfMemory}![]const u8 {
    if (!is_guarded) return bytes;
    const room = guarded_exact(bytes.len) orelse return error.OutOfMemory;
    @memcpy(room[0..bytes.len], bytes);
    return room[0..bytes.len];
}

fn through(gpa: Allocator, format: Format, changed: []const u8, stage: *damage.Stage, state: *volatile State) damage.Disagreement!damage.Result {
    const bytes = try exactly(changed);
    defer if (is_guarded) std.c.free(@constCast(bytes.ptr));
    const Seen = struct {
        fn at(to: *volatile State, is: damage.Stage) void {
            to.stage = is;
        }
    };
    Seen.at(state, .header);
    const result = try damage.twice(gpa, format, bytes, damage.limitsOf(bytes), stage, fillHeap);
    Seen.at(state, .none);
    return result;
}

/// One file, once: what is said of it is its result, and how the process ends.
fn once(io: Io, arena: Allocator, options: Options) !void {
    const bytes = try exactly(try Io.Dir.cwd().readFileAlloc(io, options.one, arena, .limited(1 << 30)));
    const format = std.meta.stringToEnum(Format, options.formats) orelse Format.of(bytes) orelse return error.UnknownFormat;
    var stage: damage.Stage = .none;
    const base = maxResident();
    const before = now(io);
    const result = damage.twice(std.heap.c_allocator, format, bytes, damage.limitsOf(bytes), &stage, fillHeap) catch |err| {
        std.debug.print("{t} at {t}\n", .{ err, stage });
        std.process.exit(3);
    };
    const taken = maxResident() - base;
    std.debug.print("{t}: {t}, {d}x{d}, {x}, {d} ms, {d} KB\n", .{ format, result.became, result.width, result.height, result.hash, (now(io) - before) / std.time.ns_per_ms, taken / 1024 });
    if (taken > mostMemory(format, result.pixels(), bytes.len)) {
        std.debug.print("MemoryOfOthers: {d} KB, where {d} KB is the most\n", .{ taken / 1024, mostMemory(format, result.pixels(), bytes.len) / 1024 });
        std.process.exit(3);
    }
}

/// Each picture as it is, by its path.
fn say(io: Io, arena: Allocator, options: Options, paths: []const []const u8) !void {
    const found = try gather(arena, io, paths, 1 << 30);
    var buffer: [4096]u8 = undefined;
    var out = Io.File.stdout().writer(io, &buffer);
    var names = std.mem.tokenizeScalar(u8, options.formats, ',');
    while (names.next()) |name| {
        const format = std.meta.stringToEnum(Format, name) orelse return error.UnknownFormat;
        const files = found.get(format).items;
        std.mem.sort([]const u8, files, {}, struct {
            fn before(_: void, a: []const u8, b: []const u8) bool {
                return std.mem.order(u8, a, b) == .lt;
            }
        }.before);
        for (files) |path| {
            const bytes = try Io.Dir.cwd().readFileAlloc(io, path, std.heap.c_allocator, .limited(1 << 30));
            defer std.heap.c_allocator.free(bytes);
            var stage: damage.Stage = .none;
            if (damage.through(std.heap.c_allocator, format, bytes, damage.page_limits, &stage)) |result| {
                try out.interface.print("{t} {s} {t} {d}x{d} {x}", .{ format, path, result.became, result.width, result.height, result.hash });
                if (options.say == 2) if (damage.fields(std.heap.c_allocator, format, bytes, damage.page_limits)) |means| try out.interface.print(" {x}", .{&means});
                try out.interface.writeByte('\n');
            } else |err| try out.interface.print("{t} {s} {t}\n", .{ format, path, err });
        }
    }
    try out.interface.flush();
}

// ----------------------------------------------------------------------------
// The parent
// ----------------------------------------------------------------------------

/// How a worker ended before its time, at one turn.
const Failure = struct {
    format: Format,
    turn: u64,
    bytes: []const u8,
    /// "signal ILL in nsvg__pathArcTo", "stands still in ...", "HeaderSaysOtherwise".
    kind: []const u8,
    count: usize = 1,
};

const Totals = struct { turns: u64 = 0, whole: u64 = 0, damaged: u64 = 0, refused: u64 = 0, longest: u64 = 0, longest_turn: u64 = 0, largest: u64 = 0, largest_turn: u64 = 0, files: usize = 0 };

/// Turns of a format, or with `verdicts` its files as they are.
const Chunk = struct { format: Format, first: u64, end: u64, verdicts: []const u8 = "" };

const Campaign = struct {
    io: Io,
    gpa: Allocator,
    options: Options,
    self: []const u8,
    lists: std.EnumArray(Format, []const u8),
    lock: Io.Mutex = .init,
    chunks: std.ArrayList(Chunk) = .empty,
    failures: std.ArrayList(Failure) = .empty,
    totals: std.EnumArray(Format, Totals) = .initFill(.{}),
    slots: []Slot,

    /// What a job's thread and the watch know of its worker.
    const Slot = struct {
        state: *volatile State,
        path: []const u8,
        errors: []const u8,
        pid: std.atomic.Value(i32) = .init(0),
        hung: std.atomic.Value(bool) = .init(false),
        /// The watch's own: the turn that it saw last, and since when.
        seen: u64 = 0,
        since: u64 = 0,
    };

    /// The files of `format` that its workers take from here on.
    fn list(self: *Campaign, arena: Allocator, format: Format, files: []const []const u8) !void {
        const path = try std.fmt.allocPrint(arena, "{s}/files-{t}.txt", .{ self.options.out, format });
        try Io.Dir.cwd().writeFile(self.io, .{ .sub_path = path, .data = try std.mem.join(arena, "\n", files) });
        self.lists.set(format, path);
    }

    /// `turns` of `format` in pieces, each a worker's.
    fn share(self: *Campaign, format: Format, turns: u64, piece: u64, verdicts: []const u8) !void {
        var first: u64 = 0;
        while (first < turns) : (first += piece) try self.chunks.append(self.gpa, .{ .format = format, .first = first, .end = @min(first + piece, turns), .verdicts = verdicts });
    }

    /// The files of the first turns of `format`, in a directory of its own.
    fn giveOut(self: *Campaign, arena: Allocator, format: Format) !void {
        const dir = try std.fmt.allocPrint(arena, "{s}/{t}", .{ self.options.out, format });
        try Io.Dir.cwd().createDirPath(self.io, dir);
        const loaded: Loaded = try .of(arena, self.io, self.lists.get(format));
        var damager: damage.Damager = .{ .gpa = self.gpa, .format = format, .files = loaded.files };
        defer damager.deinit();
        for (0..self.options.give) |turn| {
            var name: [512]u8 = undefined;
            try Io.Dir.cwd().writeFile(self.io, .{ .sub_path = try std.fmt.bufPrint(&name, "{s}/{d}", .{ dir, turn }), .data = try damager.make(self.options.seed, turn) });
        }
    }

    /// All that is shared out, by as many workers as there are slots.
    fn go(self: *Campaign, arena: Allocator) !void {
        const threads = try arena.alloc(std.Thread, self.slots.len);
        for (threads, self.slots) |*thread, *slot| thread.* = try std.Thread.spawn(.{}, job, .{ self, slot });
        for (threads) |thread| thread.join();
    }

    fn job(self: *Campaign, slot: *Slot) void {
        while (true) {
            const chunk = chunk: {
                self.lock.lockUncancelable(self.io);
                defer self.lock.unlock(self.io);
                break :chunk self.chunks.pop() orelse return;
            };
            self.run(slot, chunk) catch |err| std.debug.print("damaged_pictures: {t} from turn {d}: {t}\n", .{ chunk.format, chunk.first, err });
        }
    }

    fn run(self: *Campaign, slot: *Slot, chunk: Chunk) !void {
        var first = chunk.first;
        while (first < chunk.end) {
            slot.state.* = std.mem.zeroes(State);
            slot.state.turn = first;
            const term = try self.worker(slot, chunk, first);
            const state = slot.state.*;
            const finished = state.finished == 1 and term.success();
            if (chunk.verdicts.len == 0) {
                self.lock.lockUncancelable(self.io);
                defer self.lock.unlock(self.io);
                const totals = self.totals.getPtr(chunk.format);
                totals.turns += (if (finished) chunk.end else state.turn + 1) - first;
                inline for (.{ "whole", "damaged", "refused" }) |name| @field(totals, name) += @field(state, name);
                inline for (.{ "longest", "largest" }) |name| if (@field(state, name) > @field(totals, name)) {
                    @field(totals, name) = @field(state, name);
                    @field(totals, name ++ "_turn") = @field(state, name ++ "_turn");
                };
            }
            if (finished) return;
            try self.failed(slot, chunk, state, term);
            first = state.turn + 1;
        }
    }

    fn worker(self: *Campaign, slot: *Slot, chunk: Chunk, first: u64) !std.process.Child.Term {
        var buffer: [5][256]u8 = undefined;
        const errors = try Io.Dir.cwd().createFile(self.io, slot.errors, .{});
        defer errors.close(self.io);
        const files = try std.fmt.allocPrint(self.gpa, "--files={s}", .{self.lists.get(chunk.format)});
        defer self.gpa.free(files);
        const state = try std.fmt.allocPrint(self.gpa, "--worker={s}", .{slot.path});
        defer self.gpa.free(state);
        slot.hung.store(false, .monotonic);
        var child = try std.process.spawn(self.io, .{
            .argv = &.{
                self.self,
                state,
                files,
                try std.fmt.bufPrint(&buffer[0], "--formats={t}", .{chunk.format}),
                try std.fmt.bufPrint(&buffer[1], "--seed={d}", .{self.options.seed}),
                try std.fmt.bufPrint(&buffer[2], "--first={d}", .{first}),
                try std.fmt.bufPrint(&buffer[3], "--end={d}", .{chunk.end}),
                try std.fmt.bufPrint(&buffer[4], "--verdicts={s}", .{chunk.verdicts}),
            },
            .stdin = .ignore,
            .stdout = .ignore,
            .stderr = .{ .file = errors },
        });
        slot.pid.store(child.id.?, .release);
        defer slot.pid.store(0, .release);
        return child.wait(self.io);
    }

    /// Ends the workers that stand still, until `done`.
    fn watch(self: *Campaign, done: *std.atomic.Value(bool)) void {
        while (!done.load(.acquire)) {
            Io.sleep(self.io, .fromMilliseconds(200), .awake) catch return;
            const time = now(self.io);
            for (self.slots) |*slot| {
                const pid = slot.pid.load(.acquire);
                const turn = slot.state.turn;
                if (pid == 0 or turn != slot.seen or slot.since == 0) {
                    slot.seen = turn;
                    slot.since = time;
                    continue;
                }
                if (time - slot.since < self.options.seconds * std.time.ns_per_s) continue;
                slot.hung.store(true, .monotonic);
                std.posix.kill(pid, .KILL) catch {};
                slot.since = time;
            }
        }
    }

    /// The file of a turn, or of a format's files the one at `turn` as it is.
    fn fileOf(self: *Campaign, format: Format, turn: u64, as_it_is: bool) ![]const u8 {
        // (Read again by each: they are few.)
        var arena: std.heap.ArenaAllocator = .init(self.gpa);
        defer arena.deinit();
        const loaded: Loaded = try .of(arena.allocator(), self.io, self.lists.get(format));
        if (as_it_is) return self.gpa.dupe(u8, loaded.files[@intCast(turn)]);
        var damager: damage.Damager = .{ .gpa = self.gpa, .format = format, .files = loaded.files };
        defer damager.deinit();
        return self.gpa.dupe(u8, try damager.make(self.options.seed, turn));
    }

    /// The file of the turn that a worker ended at, and what kind it is: tried again alone, twice as long where it stood still, for another process of a loaded
    /// machine may have had its time.
    fn failed(self: *Campaign, slot: *Slot, chunk: Chunk, state: State, term: std.process.Child.Term) !void {
        const format = chunk.format;
        const bytes = try self.fileOf(format, state.turn, chunk.verdicts.len > 0);
        const kind = (try self.kindOf(format, bytes)) orelse alone: {
            // It is none alone: what the process had been through before is a part of it, or the machine's load.
            const text = Io.Dir.cwd().readFileAlloc(self.io, slot.errors, self.gpa, .limited(1 << 20)) catch "";
            const how = if (slot.hung.load(.monotonic)) "stands still" else if (state.wrong != .nothing) @tagName(state.wrong) else try std.fmt.allocPrint(self.gpa, "{f}", .{term});
            break :alone try std.fmt.allocPrint(self.gpa, "not alone: {s}{s}", .{ how, try said_by.whereIn(self.gpa, text) });
        };
        self.lock.lockUncancelable(self.io);
        defer self.lock.unlock(self.io);
        for (self.failures.items) |*known| {
            if (known.format != format or !std.mem.eql(u8, known.kind, kind)) continue;
            known.count += 1;
            if (bytes.len < known.bytes.len) {
                known.bytes = bytes;
                known.turn = state.turn;
            }
            return;
        }
        try self.failures.append(self.gpa, .{ .format = format, .turn = state.turn, .bytes = bytes, .kind = kind });
        const name = try std.fmt.allocPrint(self.gpa, "{s}/new-{t}-{d}", .{ self.options.out, format, state.turn });
        try Io.Dir.cwd().writeFile(self.io, .{ .sub_path = name, .data = bytes });
        std.debug.print("damaged_pictures: NEW {t} {s}: turn {d}, {d} bytes, {s}\n", .{ format, kind, state.turn, bytes.len, name });
    }

    /// How a process ends that is given `bytes` alone; null when it goes through them as it should.
    fn kindOf(self: *Campaign, format: Format, bytes: []const u8) !?[]const u8 {
        const io = self.io;
        const name = try std.fmt.allocPrint(self.gpa, "{s}/alone-{d}", .{ self.options.out, std.Thread.getCurrentId() });
        defer self.gpa.free(name);
        const said = try std.fmt.allocPrint(self.gpa, "{s}.txt", .{name});
        defer self.gpa.free(said);
        defer for ([_][]const u8{ name, said }) |path| Io.Dir.cwd().deleteFile(io, path) catch {};
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = name, .data = bytes });
        var buffer: [64]u8 = undefined;
        const one = try std.fmt.allocPrint(self.gpa, "--one={s}", .{name});
        defer self.gpa.free(one);
        const errors = try Io.Dir.cwd().createFile(io, said, .{});
        defer errors.close(io);
        var child = try std.process.spawn(io, .{
            .argv = &.{ self.self, one, try std.fmt.bufPrint(&buffer, "--formats={t}", .{format}) },
            .stdin = .ignore,
            .stdout = .ignore,
            .stderr = .{ .file = errors },
        });
        // Ended when it takes too long, by a thread of its own.
        var limit: Limit = .{ .io = io, .pid = child.id.?, .ns = 2 * self.options.seconds * std.time.ns_per_s };
        const guard = try std.Thread.spawn(.{}, Limit.hold, .{&limit});
        const term = try child.wait(io);
        limit.ended.store(true, .release);
        guard.join();
        const text = Io.Dir.cwd().readFileAlloc(io, said, self.gpa, .limited(4 << 20)) catch "";
        if (limit.over.load(.acquire)) return "stands still";
        return switch (term) {
            .exited => |code| if (code == 0) null else if (code == 3) try std.fmt.allocPrint(self.gpa, "{s}", .{text[0 .. std.mem.findAny(u8, text, " :\n") orelse text.len]}) else try std.fmt.allocPrint(self.gpa, "exit {d}{s}", .{ code, try said_by.whereIn(self.gpa, text) }),
            .signal => |signal| try std.fmt.allocPrint(self.gpa, "{t}{s}{s}", .{ signal, try said_by.reasonIn(self.gpa, text), try said_by.whereIn(self.gpa, text) }),
            else => "unknown",
        };
    }

    const Limit = struct {
        io: Io,
        pid: std.posix.pid_t,
        ns: u64,
        ended: std.atomic.Value(bool) = .init(false),
        over: std.atomic.Value(bool) = .init(false),

        fn hold(self: *Limit) void {
            const from = now(self.io);
            while (!self.ended.load(.acquire)) {
                Io.sleep(self.io, .fromMilliseconds(2), .awake) catch return;
                if (now(self.io) - from < self.ns) continue;
                self.over.store(true, .release);
                std.posix.kill(self.pid, .KILL) catch {};
                return;
            }
        }
    };

    /// The smallest file found that ends a process as `failure` does: parts are taken out as long as it still does, larger ones first.
    fn smaller(self: *Campaign, failure: *Failure, tries: usize) !void {
        var left = tries;
        var best = failure.bytes;
        var part = std.math.ceilPowerOfTwo(usize, @max(best.len, 2)) catch return;
        while (part > 0) : (part /= 2) {
            var at: usize = 0;
            while (at < best.len and left > 0) {
                left -= 1;
                const len = @min(part, best.len - at);
                const less = try std.mem.concat(self.gpa, u8, &.{ best[0..at], best[at + len ..] });
                const kind = try self.kindOf(failure.format, less);
                if (kind != null and std.mem.eql(u8, kind.?, failure.kind)) best = less else at += len;
            }
        }
        failure.bytes = best;
    }
};

/// The pictures among `paths` and in the directories among them, each different one once, no larger than `most` bytes: a list for each format.
fn gather(arena: Allocator, io: Io, paths: []const []const u8, most: usize) !std.EnumArray(Format, std.ArrayList([]const u8)) {
    var found: std.EnumArray(Format, std.ArrayList([]const u8)) = .initFill(.empty);
    var known: std.AutoHashMapUnmanaged(u64, void) = .empty;
    var scratch: std.heap.ArenaAllocator = .init(std.heap.c_allocator);
    defer scratch.deinit();
    const Adds = struct {
        fn add(a: Allocator, s: *std.heap.ArenaAllocator, i: Io, to: *std.EnumArray(Format, std.ArrayList([]const u8)), seen: *std.AutoHashMapUnmanaged(u64, void), path: []const u8, limit: usize) !void {
            _ = s.reset(.retain_capacity);
            const bytes = Io.Dir.cwd().readFileAlloc(i, path, s.allocator(), .limited(limit)) catch return;
            const format = Format.of(bytes) orelse return;
            if ((try seen.getOrPut(a, std.hash.Wyhash.hash(0, bytes))).found_existing) return;
            try to.getPtr(format).append(a, try a.dupe(u8, path));
        }
    };
    for (paths) |path| {
        var dir = Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch {
            try Adds.add(arena, &scratch, io, &found, &known, path, most);
            continue;
        };
        defer dir.close(io);
        var walker = try dir.walk(arena);
        defer walker.deinit();
        while (try walker.next(io)) |entry| {
            if (entry.kind != .file and entry.kind != .sym_link) continue;
            try Adds.add(arena, &scratch, io, &found, &known, try std.fs.path.join(arena, &.{ path, entry.path }), most);
        }
    }
    return found;
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const argv = try init.minimal.args.toSlice(arena);
    var paths: std.ArrayList([]const u8) = .empty;
    const options = parseOptions(arena, argv[1..], &paths) catch |err| {
        std.debug.print("damaged_pictures: {t}\n{s}", .{ err, usage });
        std.process.exit(2);
    };
    if (asks_for_guards and !is_guarded) {
        std.debug.print("damaged_pictures: guarded memory is made for Linux alone (tools/guarded_malloc.zig)\n", .{});
        std.process.exit(2);
    }
    if (options.worker.len > 0) return work(io, arena, options);
    if (options.one.len > 0) return once(io, arena, options);
    if (options.say != 0) return say(io, arena, options, paths.items);
    if (options.out.len == 0 or paths.items.len == 0 or options.jobs == 0) {
        std.debug.print("{s}", .{usage});
        std.process.exit(2);
    }
    try Io.Dir.cwd().createDirPath(io, options.out);
    const gpa = std.heap.c_allocator;
    const found = try gather(arena, io, paths.items, 3 << 20);
    var campaign: Campaign = .{ .io = io, .gpa = gpa, .options = options, .self = try std.process.executablePathAlloc(io, arena), .lists = .initFill(""), .slots = try arena.alloc(Campaign.Slot, options.jobs) };
    for (campaign.slots, 0..) |*slot, i| {
        const path = try std.fmt.allocPrint(arena, "{s}/worker-{d}", .{ options.out, i });
        slot.* = .{ .state = @ptrCast((try sharedNew(io, path, @sizeOf(State))).ptr), .path = path, .errors = try std.fmt.allocPrint(arena, "{s}/worker-{d}.txt", .{ options.out, i }) };
    }
    var done: std.atomic.Value(bool) = .init(false);
    const watch = try std.Thread.spawn(.{}, Campaign.watch, .{ &campaign, &done });

    var formats: std.EnumSet(Format) = .empty;
    var names = std.mem.tokenizeScalar(u8, options.formats, ',');
    while (names.next()) |name| formats.insert(std.meta.stringToEnum(Format, name) orelse return error.UnknownFormat);
    // The files as they are, and which of them the turns begin with.
    var verdicts: std.EnumArray(Format, []u8) = .initFill(&.{});
    var each = formats.iterator();
    while (each.next()) |format| {
        const files = found.get(format).items;
        if (files.len == 0) {
            std.debug.print("damaged_pictures: no {t} among the files\n", .{format});
            formats.remove(format);
            continue;
        }
        try campaign.list(arena, format, files);
        const path = try std.fmt.allocPrint(arena, "{s}/verdicts-{t}", .{ options.out, format });
        verdicts.set(format, try sharedNew(io, path, files.len));
        try campaign.share(format, files.len, 200, path);
    }
    try campaign.go(arena);
    each = formats.iterator();
    while (each.next()) |format| {
        var some: std.ArrayList([]const u8) = .empty;
        const files = found.get(format).items;
        for (files, verdicts.get(format)) |file, verdict| if (verdict == @backingInt(Verdict.picture)) try some.append(arena, file);
        std.debug.print("damaged_pictures: {t}: {d} files, {d} of them pictures to begin with\n", .{ format, files.len, some.items.len });
        if (some.items.len == 0) continue;
        campaign.totals.getPtr(format).files = some.items.len;
        try campaign.list(arena, format, some.items);
        if (options.give > 0) try campaign.giveOut(arena, format) else try campaign.share(format, options.turns, 4000, "");
    }
    // One piece of each format after the other: what ends one is known early for all.
    std.mem.sort(Chunk, campaign.chunks.items, {}, struct {
        fn later(_: void, a: Chunk, b: Chunk) bool {
            return a.first > b.first;
        }
    }.later);
    try campaign.go(arena);

    for (campaign.slots) |*slot| {
        Io.Dir.cwd().deleteFile(io, slot.path) catch {};
        Io.Dir.cwd().deleteFile(io, slot.errors) catch {};
    }
    var text: Io.Writer.Allocating = .init(arena);
    try report(&campaign, &text.writer);
    done.store(true, .release);
    watch.join();
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.allocPrint(arena, "{s}/report.txt", .{options.out}), .data = text.written() });
    std.debug.print("{s}", .{text.written()});
    if (campaign.failures.items.len > 0) std.process.exit(1);
}

fn report(campaign: *Campaign, w: *Io.Writer) !void {
    const options = campaign.options;
    for (std.enums.values(Format)) |format| {
        const t = campaign.totals.get(format);
        if (t.files == 0 or t.turns == 0) continue;
        try w.print("{t}: {d} turns of {d} files, seed {d}: {d} whole, {d} damaged, {d} no picture; the longest {d} ms (turn {d}), the largest process {d} MB (turn {d})\n", .{ format, t.turns, t.files, options.seed, t.whole, t.damaged, t.refused, t.longest / std.time.ns_per_ms, t.longest_turn, t.largest >> 20, t.largest_turn });
        inline for (.{ "longest", "largest" }) |name| {
            const path = try std.fmt.allocPrint(campaign.gpa, "{s}/{t}-{s}", .{ options.out, format, name });
            try Io.Dir.cwd().writeFile(campaign.io, .{ .sub_path = path, .data = try campaign.fileOf(format, @field(t, name ++ "_turn"), false) });
        }
    }
    for (campaign.failures.items, 1..) |*failure, n| {
        const size = failure.bytes.len;
        if (!std.mem.startsWith(u8, failure.kind, "not alone")) try campaign.smaller(failure, if (std.mem.startsWith(u8, failure.kind, "stands")) 24 else 600);
        const name = try std.fmt.allocPrint(campaign.gpa, "{s}/{t}-{d}", .{ options.out, failure.format, n });
        try Io.Dir.cwd().writeFile(campaign.io, .{ .sub_path = name, .data = failure.bytes });
        try w.print("FAIL {t} {s}: {d} turns, the smallest {d} ({d} bytes, made {d}): {s}\n", .{ failure.format, failure.kind, failure.count, failure.turn, size, failure.bytes.len, name });
    }
    try w.print("{s}\n", .{if (campaign.failures.items.len == 0) "every one was a picture or none" else "these end a page's browser"});
}
