//! Which of a program's functions run at all, in the order of their first
//! calls: what by_use.zig's list is made from. On Linux alone, whose programs
//! are laid out by such a list.
//!
//! A breakpoint stands on the first instruction of every function in the
//! program's symbol table, and goes away when it is met. So each function stops
//! the program once at the most, and what a function does costs nothing: the
//! release crane is at rest in half a second, as it is alone. A counter of the
//! recording program's own (counted_profile.zig) knows Crane's functions and no
//! library's; the engine's are half of those that run.
//!
//! It ends the program when that is at rest, or it ends itself. At rest: no
//! function was called for the first time for a while, and in that while its
//! threads neither ran nor waited for a processor. So a busy host changes nothing
//! in what is seen, and a page that computes for long is seen to its end.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const elf = std.elf;
const linux = std.os.linux;
const testing = std.testing;

pub const Options = struct {
    /// The program, with its symbols, and its arguments after its name.
    program: []const u8,
    args: []const []const u8 = &.{},
    environ: *const std.process.Environ.Map,
    /// The program is at rest when for so long nothing ran for the first time
    /// and next to nothing at all, and is ended.
    quiet_ms: u32 = 3_000,
    /// A program that is not at rest by then never is: an error.
    at_most_ms: u32 = 600_000,
};

pub const Ran = struct {
    /// The functions that ran, by the order of their first calls.
    names: []const []const u8,
    /// How the program ended by itself; null: it was at rest, and was ended.
    exit: ?u8,
};

/// Whether this system's programs can be watched so.
pub const supported = builtin.os.tag == .linux and (builtin.cpu.arch == .x86_64 or builtin.cpu.arch == .aarch64);

const Error = error{ NotHere, NotAProgram, NoSymbols, CannotStart, CannotWatch, NeverAtRest } || Allocator.Error;

/// A function of the program's file.
const Function = struct {
    at: u64,
    name: []const u8,

    fn before(_: void, a: Function, b: Function) bool {
        return a.at < b.at;
    }
};

/// The functions that `program`'s table of symbols names, by address, one name
/// for each. The names point into the file. Beside them, where the file says
/// that it begins.
fn functionsOf(arena: Allocator, program: []const u8) Error!struct { []const Function, u64 } {
    if (program.len < @sizeOf(elf.Elf64_Ehdr) or !std.mem.startsWith(u8, program, elf.MAGIC)) return error.NotAProgram;
    const head = std.mem.bytesToValue(elf.Elf64_Ehdr, program[0..@sizeOf(elf.Elf64_Ehdr)]);
    const sections = std.mem.bytesAsSlice(elf.Elf64_Shdr, try part(program, head.e_shoff, @as(u64, head.e_shnum) * @sizeOf(elf.Elf64_Shdr)));
    var functions: std.ArrayList(Function) = .empty;
    for (sections) |section| {
        if (section.sh_type != elf.SHT_SYMTAB) continue;
        if (section.sh_link >= sections.len or section.sh_size % @sizeOf(elf.Elf64_Sym) != 0) return error.NotAProgram;
        const strings = try part(program, sections[section.sh_link].sh_offset, sections[section.sh_link].sh_size);
        for (std.mem.bytesAsSlice(elf.Elf64_Sym, try part(program, section.sh_offset, section.sh_size))) |symbol| {
            // One without a size is a place in the middle of another.
            if (symbol.st_type() != elf.STT_FUNC or symbol.st_size == 0) continue;
            if (symbol.st_shndx == elf.SHN_UNDEF or symbol.st_shndx >= sections.len) continue;
            if (sections[symbol.st_shndx].sh_flags & elf.SHF_EXECINSTR == 0 or symbol.st_name >= strings.len) continue;
            try functions.append(arena, .{ .at = symbol.st_value, .name = std.mem.sliceTo(strings[symbol.st_name..], 0) });
        }
    }
    if (functions.items.len == 0) return error.NoSymbols;
    std.mem.sort(Function, functions.items, {}, Function.before);
    var kept: usize = 0;
    for (functions.items) |f| {
        if (kept > 0 and functions.items[kept - 1].at == f.at) continue;
        functions.items[kept] = f;
        kept += 1;
    }
    return .{ functions.items[0..kept], head.e_entry };
}

fn part(file: []const u8, offset: u64, len: u64) error{NotAProgram}![]const u8 {
    if (offset > file.len or len > file.len - offset) return error.NotAProgram;
    return file[@intCast(offset)..][0..@intCast(len)];
}

/// Runs the program until it rests. What the program reads and prints is this
/// process's own.
///
/// One at a time in a process: what a tracer waits for are the children of its
/// thread, and the program is this thread's child.
pub fn run(arena: Allocator, io: Io, options: Options) !Ran {
    if (comptime !supported) return error.NotHere;
    const file = try Io.Dir.cwd().readFileAlloc(io, options.program, arena, .limited(4 << 30));
    const functions, const entry = try functionsOf(arena, file);

    const argv = try arena.allocSentinel(?[*:0]const u8, options.args.len + 1, null);
    argv[0] = try arena.dupeSentinel(u8, options.program, 0);
    for (options.args, argv[1..]) |arg, *to| to.* = try arena.dupeSentinel(u8, arg, 0);
    const environ = try arena.allocSentinel(?[*:0]const u8, options.environ.count(), null);
    var it = options.environ.iterator();
    for (environ) |*to| {
        const variable = it.next().?;
        to.* = try std.fmt.allocPrintSentinel(arena, "{s}={s}", .{ variable.key_ptr.*, variable.value_ptr.* }, 0);
    }

    const forked = linux.fork();
    if (linux.errno(forked) != .SUCCESS) return error.CannotStart;
    if (forked == 0) {
        // Only system calls from here on: another thread of the parent's may
        // have held a lock.
        _ = linux.ptrace(linux.PTRACE.TRACEME, 0, 0, 0, 0);
        _ = linux.execve(argv[0].?, argv.ptr, environ.ptr);
        linux.exit(127);
    }
    var watched: Watched = .{ .pid = @intCast(forked), .functions = functions };
    errdefer watched.end();
    return watched.untilAtRest(arena, entry, options);
}

const Watched = struct {
    pid: linux.pid_t,
    functions: []const Function,
    /// The program's memory, which its tracer may write.
    memory: linux.fd_t = -1,
    /// How far from where the file says the program stands.
    moved: u64 = 0,

    /// What stops a thread where it stands: the processor's own instruction for
    /// a debugger.
    const breakpoint = switch (builtin.cpu.arch) {
        .x86_64 => [1]u8{0xcc}, // int3
        .aarch64 => [4]u8{ 0x00, 0x00, 0x20, 0xd4 }, // brk #0
        else => [1]u8{0},
    };
    /// A thread's registers as the kernel hands them over (NT_PRSTATUS), and
    /// which of them says where it stands.
    const Registers = switch (builtin.cpu.arch) {
        .aarch64 => [34]u64, // x0 to x30, sp, pc, pstate
        else => [27]u64, // asm/ptrace.h `user_regs_struct`
    };
    const place = switch (builtin.cpu.arch) {
        .aarch64 => 32,
        else => 16,
    };
    /// x86-64 says the address after the instruction that stopped it.
    const past = if (builtin.cpu.arch == .x86_64) breakpoint.len else 0;

    const own_children: u32 = 0x40000000 | 0x20000000; // __WALL, __WNOTHREAD
    const registers_of_process = 1; // NT_PRSTATUS
    const threads_too = 1 << 3; // PTRACE_O_TRACECLONE
    const end_with_us = 1 << 20; // PTRACE_O_EXITKILL

    fn untilAtRest(watched: *Watched, arena: Allocator, entry: u64, options: Options) !Ran {
        // It stops by itself when the program is there and nothing of it ran.
        var status: i32 = 0;
        if (linux.errno(linux.waitpid(watched.pid, &status, own_children)) != .SUCCESS or !linux.W.IFSTOPPED(@bitCast(status))) return error.CannotStart;
        const its = try std.fmt.allocPrintSentinel(arena, "/proc/{d}/mem", .{watched.pid}, 0);
        const memory = linux.open(its.ptr, .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0);
        if (linux.errno(memory) != .SUCCESS) return error.CannotWatch;
        watched.memory = @intCast(memory);
        defer _ = linux.close(watched.memory);
        watched.moved = try entryOf(arena, watched.pid) -% entry;

        const Kept = [breakpoint.len]u8;
        const kept = try arena.alloc(Kept, watched.functions.len);
        const met = try arena.alloc(bool, watched.functions.len);
        for (watched.functions, kept, met) |f, *k, *m| m.* = !(watched.readAt(f.at, k) and watched.writeAt(f.at, &breakpoint));
        if (linux.errno(linux.ptrace(linux.PTRACE.SETOPTIONS, watched.pid, 0, threads_too | end_with_us, 0)) != .SUCCESS) return error.CannotWatch;
        watched.goOn(watched.pid, 0);

        var names: std.ArrayList([]const u8) = .empty;
        const began = now();
        var last = began;
        // Half of the quiet time is looked at for work, and again for as long
        // as there is some.
        const half = options.quiet_ms * @as(u64, std.time.ns_per_ms) / 2;
        var looked: ?struct { at: u64, busy: u64 } = null;
        while (true) {
            const thread = linux.waitpid(-1, &status, own_children | linux.W.NOHANG);
            if (linux.errno(thread) == .CHILD) return .{ .names = names.items, .exit = 255 };
            if (linux.errno(thread) != .SUCCESS) continue;
            if (thread == 0) {
                const t = now();
                if (t - began > options.at_most_ms * @as(u64, std.time.ns_per_ms)) return error.NeverAtRest;
                if (t - last < half) looked = null else if (looked) |look| {
                    if (t - look.at > half) {
                        const spent = watched.busy();
                        if (spent -| look.busy < half / 20) {
                            watched.end();
                            return .{ .names = names.items, .exit = null };
                        }
                        looked = .{ .at = t, .busy = spent };
                    }
                } else looked = .{ .at = t, .busy = watched.busy() };
                _ = linux.nanosleep(&.{ .sec = 0, .nsec = 50_000 }, null);
                continue;
            }
            const said: u32 = @bitCast(status);
            const id: linux.pid_t = @intCast(thread);
            if (linux.W.IFEXITED(said) or linux.W.IFSIGNALED(said)) {
                if (id == watched.pid) return .{ .names = names.items, .exit = if (linux.W.IFEXITED(said)) linux.W.EXITSTATUS(said) else 255 };
                continue;
            }
            if (!linux.W.IFSTOPPED(said)) continue;
            const signal: u32 = @intCast(@backingInt(linux.W.STOPSIG(said)));
            // A thread that is new, or that made one: neither is a signal's.
            if (said >> 16 != 0 or signal == @backingInt(linux.SIG.STOP)) {
                watched.goOn(id, 0);
                continue;
            }
            if (signal != @backingInt(linux.SIG.TRAP)) {
                watched.goOn(id, signal);
                continue;
            }
            var registers: Registers = undefined;
            var where: std.posix.iovec = .{ .base = @ptrCast(&registers), .len = @sizeOf(Registers) };
            if (linux.errno(linux.ptrace(linux.PTRACE.GETREGSET, id, registers_of_process, @intFromPtr(&where), 0)) != .SUCCESS) continue;
            const i = indexOf(watched.functions, registers[place] -% past -% watched.moved) orelse {
                // The program's own breakpoint.
                watched.goOn(id, signal);
                continue;
            };
            // Two threads may meet one breakpoint: the second finds it gone.
            if (!met[i]) {
                met[i] = true;
                _ = watched.writeAt(watched.functions[i].at, &kept[i]);
                try names.append(arena, watched.functions[i].name);
                last = now();
            }
            if (past > 0) {
                registers[place] -= past;
                _ = linux.ptrace(linux.PTRACE.SETREGSET, id, registers_of_process, @intFromPtr(&where), 0);
            }
            watched.goOn(id, 0);
        }
    }

    /// For how many nanoseconds the program's threads have run, and waited for
    /// a processor, since they were made (Documentation/scheduler/
    /// sched-stats.rst). One that has ended meanwhile takes its share away.
    fn busy(watched: *const Watched) u64 {
        var buffer: [128]u8 = undefined;
        const tasks = linux.open((std.fmt.bufPrintSentinel(&buffer, "/proc/{d}/task", .{watched.pid}, 0) catch return 0).ptr, .{ .DIRECTORY = true, .CLOEXEC = true }, 0);
        if (linux.errno(tasks) != .SUCCESS) return 0;
        defer _ = linux.close(@intCast(tasks));
        var sum: u64 = 0;
        var entries: [4096]u8 align(8) = undefined;
        while (true) {
            const len = linux.getdents64(@intCast(tasks), &entries, entries.len);
            if (linux.errno(len) != .SUCCESS or len == 0) return sum;
            var at: usize = 0;
            while (at < len) {
                const entry: *align(1) const linux.dirent64 = @ptrCast(entries[at..].ptr);
                const name = std.mem.sliceTo(entries[at + @offsetOf(linux.dirent64, "name") ..][0..32], 0);
                at += entry.reclen;
                if (std.ascii.isDigit(name[0])) sum += watched.busyThread(name);
            }
        }
    }

    fn busyThread(watched: *const Watched, name: []const u8) u64 {
        var buffer: [128]u8 = undefined;
        const file = linux.open((std.fmt.bufPrintSentinel(&buffer, "/proc/{d}/task/{s}/schedstat", .{ watched.pid, name }, 0) catch return 0).ptr, .{ .CLOEXEC = true }, 0);
        if (linux.errno(file) != .SUCCESS) return 0;
        defer _ = linux.close(@intCast(file));
        const len = linux.read(@intCast(file), &buffer, buffer.len);
        if (linux.errno(len) != .SUCCESS) return 0;
        // "<ran> <waited> <how many times>"
        var words = std.mem.tokenizeAny(u8, buffer[0..len], " \n");
        var sum: u64 = 0;
        for (0..2) |_| sum += std.fmt.parseInt(u64, words.next() orelse break, 10) catch break;
        return sum;
    }

    fn goOn(_: *const Watched, thread: linux.pid_t, signal: u32) void {
        _ = linux.ptrace(linux.PTRACE.CONT, thread, 0, signal, 0);
    }

    fn end(watched: *const Watched) void {
        _ = linux.kill(watched.pid, .KILL);
        var status: i32 = 0;
        while (linux.errno(linux.waitpid(-1, &status, own_children)) == .SUCCESS) {}
    }

    fn readAt(watched: *const Watched, at: u64, to: []u8) bool {
        return linux.pread(watched.memory, to.ptr, to.len, @bitCast(at +% watched.moved)) == to.len;
    }

    fn writeAt(watched: *const Watched, at: u64, from: []const u8) bool {
        return linux.pwrite(watched.memory, from.ptr, from.len, @bitCast(at +% watched.moved)) == from.len;
    }
};

fn indexOf(functions: []const Function, at: u64) ?usize {
    var low: usize = 0;
    var high = functions.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        if (functions[middle].at < at) low = middle + 1 else high = middle;
    }
    return if (low < functions.len and functions[low].at == at) low else null;
}

/// Where the program `pid` begins, as the kernel tells it.
fn entryOf(arena: Allocator, pid: linux.pid_t) Error!u64 {
    const path = try std.fmt.allocPrintSentinel(arena, "/proc/{d}/auxv", .{pid}, 0);
    const opened = linux.open(path.ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0);
    if (linux.errno(opened) != .SUCCESS) return error.CannotWatch;
    defer _ = linux.close(@intCast(opened));
    var pairs: [64][2]u64 = undefined;
    const len = linux.read(@intCast(opened), @ptrCast(&pairs), @sizeOf(@TypeOf(pairs)));
    if (linux.errno(len) != .SUCCESS) return error.CannotWatch;
    for (pairs[0 .. len / 16]) |pair| if (pair[0] == elf.AT.ENTRY) return pair[1];
    return error.CannotWatch;
}

fn now() u64 {
    var time: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &time);
    return @as(u64, @intCast(time.sec)) * std.time.ns_per_s + @as(u64, @intCast(time.nsec));
}

// ----------------------------------------------------------------------------
// Tests.

test "a function is found by its first instruction alone" {
    const functions = [_]Function{ .{ .at = 0x10, .name = "a" }, .{ .at = 0x20, .name = "b" }, .{ .at = 0x40, .name = "c" } };
    try testing.expectEqual(0, indexOf(&functions, 0x10).?);
    try testing.expectEqual(2, indexOf(&functions, 0x40).?);
    try testing.expectEqual(null, indexOf(&functions, 0x21));
    try testing.expectEqual(null, indexOf(&functions, 0x50));
    try testing.expectEqual(null, indexOf(&.{}, 0x10));
}

test "what is no program is refused, and one that names no function" {
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    try testing.expectError(error.NotAProgram, functionsOf(arena, "#!/bin/sh\n"));
    var head = std.mem.zeroes(elf.Elf64_Ehdr);
    @memcpy(head.e_ident[0..4], elf.MAGIC);
    try testing.expectError(error.NoSymbols, functionsOf(arena, std.mem.asBytes(&head)));
    // Sections that the file does not have.
    head.e_shoff = 1 << 40;
    head.e_shnum = 3;
    try testing.expectError(error.NotAProgram, functionsOf(arena, std.mem.asBytes(&head)));
}

test "a program is at rest when it neither runs nor waits for a processor" {
    if (comptime !supported) return error.SkipZigTest;
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    // This process is as good as another one. The kernel adds up what a thread
    // ran at its clock's ticks: of one that has just begun it may say 0.
    const watched: Watched = .{ .pid = linux.getpid(), .functions = &.{} };
    const before = watched.busy();
    var sum: u64 = 0;
    const began = now();
    while (now() - began < 30 * std.time.ns_per_ms) sum +%= began *% sum +% 1;
    std.mem.doNotOptimizeAway(sum);
    try testing.expect(watched.busy() -| before > 10 * std.time.ns_per_ms);
    try testing.expectEqual(0, (Watched{ .pid = std.math.maxInt(i32), .functions = &.{} }).busy());
    // A shell that computes for longer than the quiet time, with no function of
    // it that is new, is seen to its end.
    const program = "/bin/sh";
    var environ: std.process.Environ.Map = .init(arena);
    const ran = run(arena, testing.io, .{ .program = program, .args = &.{ "-c", "i=0; while [ $i -lt 300000 ]; do i=$((i+1)); done; exit 7" }, .environ = &environ, .quiet_ms = 40 }) catch |err| switch (err) {
        // A shell without a table of symbols, as most systems ship it.
        error.NoSymbols => return,
        else => return err,
    };
    try testing.expectEqual(7, ran.exit.?);
}

test "a program is watched from its first instruction until it ends or rests" {
    if (comptime !supported) return error.SkipZigTest;
    var state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer state.deinit();
    const arena = state.allocator();
    // This test's own program, which has its symbols. What it does with that
    // argument is no matter here: it is another process.
    const program = try std.process.executablePathAlloc(testing.io, arena);
    var environ: std.process.Environ.Map = .init(arena);
    const ran = try run(arena, testing.io, .{ .program = program, .args = &.{"--no-such-argument"}, .environ = &environ, .quiet_ms = 2_000 });
    try testing.expect(ran.names.len > 10);
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var starts = false;
    for (ran.names) |name| {
        try testing.expect(!(try seen.getOrPut(arena, name)).found_existing);
        if (std.mem.indexOf(u8, name, "main") != null) starts = true;
    }
    try testing.expect(starts);
}
