//! Linux: the instructions and cycles a launched engine retires, counted by
//! the CPU's own counters through perf_event_open(2) (lane icount1,
//! [ruling icount1-1]). macOS reads the same figures per process from
//! proc_pid_rusage (proc_darwin.zig); Linux has no such per-process total,
//! and a counter opened on a process from outside misses what each of its
//! threads did before the counter was opened.
//!
//! So the runner starts each engine from a launcher thread of its own that
//! first opens two counters ON ITSELF with `inherit`: every process and
//! thread created from then on - the engine, its threads, its child
//! processes, theirs - gets its own copy at its creation, counting from its
//! first instruction (kernel/events/core.c, perf_event_init_task), and a read
//! of the launcher's counter returns its own count plus every copy's, a
//! finished one's folded in when it exits (__perf_event_read_value,
//! perf_event_exit_event). That is how `perf stat -- <cmd>` counts a command
//! (tools/perf/util/evlist.c, evlist__prepare_workload). The launcher thread
//! then waits, blocked in read(2) on a pipe - retiring no user-space
//! instruction - until the launch ends. A third counter, on the engine's main
//! thread alone (its tid is its pid; not inherited), is opened right after
//! the spawn: the brief's "main thread and whole process".
//!
//! What is counted: user space only (`exclude_kernel`, `exclude_hv`) - what
//! `kernel.perf_event_paranoid = 2` lets a user count of their own processes
//! (Documentation/admin-guide/perf-security.rst), and the metric rustc-perf
//! uses (`instructions:u`). macOS's `ri_instructions` counts the kernel's
//! work for the process as well, so a Linux figure is compared only with a
//! Linux figure. A host that refuses the counters (paranoid 3 or more, as
//! Ubuntu ships) counts none: the launch runs, and its records carry no
//! instructions, as before.
//!
//! A machine with cores of more than one kind (arm64's big and little
//! cores, x86's performance and efficiency cores) has a set of counters per
//! kind, each a device of its own, and the generic hardware event belongs to
//! one of them: on the other kind's cores it counts nothing, and nothing
//! says so (GitHub #833). There a `Counter` is one kernel counter for each
//! kind (`coreKinds`), added up.

const std = @import("std");
const builtin = @import("builtin");
const proc = @import("proc.zig");

const Io = std.Io;
const linux = std.os.linux;

/// Whether this host's runner counts through these counters at all.
pub const supported = builtin.os.tag == .linux;

/// What a counter counts (#692: six hardware counters, none multiplexed, and
/// the OS's waiting counters beside them):
/// - instructions, cycles: the whole launch's, and the main thread's apart;
/// - branch_misses, l1d_misses: mispredicted branches and level-1 data cache
///   read misses (`perf stat`'s branch-misses and L1-dcache-load-misses) -
///   what a change that runs fewer, slower instructions costs;
/// - task_clock: the time the launch's threads were on a CPU (ns), a
///   software clock (no hardware counter; exact where CPU time moves in
///   10 ms ticks);
/// - context_switches: how often its threads left a CPU, waiting or
///   preempted - a kernel-side event, so counted only where the host lets
///   this user count the kernel (kernel.perf_event_paranoid 1 or less); at 2
///   the runner reads each thread's /proc counts instead (proc.zig).
pub const Kind = enum {
    instructions,
    cycles,
    branch_misses,
    l1d_misses,
    task_clock,
    context_switches,

    /// A hardware counter: one of the PMU's registers, which the kernel
    /// multiplexes when more are asked for than it has.
    pub fn hardware(k: Kind) bool {
        return switch (k) {
            .instructions, .cycles, .branch_misses, .l1d_misses => true,
            .task_clock, .context_switches => false,
        };
    }
};

/// PERF_TYPE_HW_CACHE's config: the cache, the operation and the result, a
/// byte each (<linux/perf_event.h>).
pub fn cacheConfig(cache: linux.PERF.COUNT.HW.CACHE, op: linux.PERF.COUNT.HW.CACHE.OP, result: linux.PERF.COUNT.HW.CACHE.RESULT) u64 {
    return @as(u64, @backingInt(cache)) | (@as(u64, @backingInt(op)) << 8) | (@as(u64, @backingInt(result)) << 16);
}

/// read_format: the count, then the time the counter was enabled and the
/// time it was on the PMU (<linux/perf_event.h> PERF_FORMAT_TOTAL_TIME_*):
/// running below enabled means the kernel multiplexed it.
const format_total_time_enabled: u64 = 1 << 0;
const format_total_time_running: u64 = 1 << 1;

/// The most kinds of core a counter covers: arm64 systems ship with three.
/// A machine with more is refused (`error.Unsupported`), never counted in
/// part.
pub const max_core_kinds = 4;

/// One kind of core whose counters are a device of their own: the device's
/// type (perf_event_attr's, and what `forCoreKind` selects it by) and the
/// CPUs of that kind.
pub const CoreKind = struct {
    type: u32,
    cpus: linux.cpu_set_t,

    fn before(_: void, a: CoreKind, b: CoreKind) bool {
        return a.type < b.type;
    }
};

/// The kinds of core of this machine: a counter device that covers some of
/// the CPUs has a `cpus` file naming them (`perf` finds them so:
/// tools/perf/util/pmus.c, pmu.c `is_sysfs_pmu_core`). None where one set of
/// counters covers every CPU, as on most x86 machines.
pub const CoreKinds = struct {
    kinds: [max_core_kinds]CoreKind = undefined,
    len: usize = 0,
    /// More kinds than `max_core_kinds`.
    too_many: bool = false,

    pub fn slice(self: *const CoreKinds) []const CoreKind {
        return self.kinds[0..self.len];
    }

    fn addDevice(self: *CoreKinds, name: []const u8) void {
        var path: [512]u8 = undefined;
        var text: [4096]u8 = undefined;
        const cpus = parseCpuList(readDeviceFile(&path, &text, name, "cpus") orelse return) orelse return;
        if (linux.CPU_COUNT(cpus) == 0) return;
        const kind = std.fmt.parseInt(u32, readDeviceFile(&path, &text, name, "type") orelse return, 10) catch return;
        if (self.len == max_core_kinds) {
            self.too_many = true;
            return;
        }
        self.kinds[self.len] = .{ .type = kind, .cpus = cpus };
        self.len += 1;
    }
};

const devices_dir = "/sys/bus/event_source/devices";

/// The text of a counter device's file, without its line end; null when the
/// device has no such file.
fn readDeviceFile(path: []u8, text: []u8, device: []const u8, file: []const u8) ?[]const u8 {
    const name = std.fmt.bufPrintSentinel(path, devices_dir ++ "/{s}/{s}", .{ device, file }, 0) catch return null;
    return std.mem.trim(u8, proc.linux.readFile(name, text) orelse return null, " \n");
}

/// A sysfs CPU list ("0-4,10-14") as a set; null when it is no such list or
/// names a CPU past the set.
pub fn parseCpuList(text: []const u8) ?linux.cpu_set_t {
    var set: linux.cpu_set_t = @splat(0);
    var ranges = std.mem.tokenizeScalar(u8, text, ',');
    while (ranges.next()) |range| {
        const dash = std.mem.indexOfScalar(u8, range, '-');
        const first = std.fmt.parseInt(usize, range[0 .. dash orelse range.len], 10) catch return null;
        const last = if (dash) |at| std.fmt.parseInt(usize, range[at + 1 ..], 10) catch return null else first;
        if (last < first or last >= @bitSizeOf(linux.cpu_set_t)) return null;
        for (first..last + 1) |cpu| set[cpu / @bitSizeOf(usize)] |= @as(usize, 1) << @intCast(cpu % @bitSizeOf(usize));
    }
    return set;
}

/// This machine's kinds of core, by device type.
pub fn coreKinds() CoreKinds {
    var found: CoreKinds = .{};
    if (comptime !supported) return found;
    _ = proc.linux.eachEntry(devices_dir, &found, CoreKinds.addDevice);
    std.mem.sort(CoreKind, found.kinds[0..found.len], {}, CoreKind.before);
    return found;
}

/// `attr`'s hardware event, of one kind of core's counters: its device's
/// type in the upper 32 bits of the config (<linux/perf_event.h>
/// PERF_PMU_TYPE_SHIFT).
pub fn forCoreKind(attr: linux.perf_event_attr, kind: CoreKind) linux.perf_event_attr {
    var out = attr;
    out.config |= @as(u64, kind.type) << 32;
    return out;
}

/// The attributes of one counter: a hardware or software event (`Kind`),
/// user space only but for a context switch, on any CPU, enabled from the
/// moment it is opened; `inherit` copies it into every
/// thread and process the counted thread creates from then on.
pub fn attrFor(kind: Kind, inherit: bool) linux.perf_event_attr {
    var attr: linux.perf_event_attr = .{};
    switch (kind) {
        .instructions, .cycles, .branch_misses => {
            attr.type = .HARDWARE;
            attr.config = @backingInt(switch (kind) {
                .instructions => linux.PERF.COUNT.HW.INSTRUCTIONS,
                .cycles => linux.PERF.COUNT.HW.CPU_CYCLES,
                .branch_misses => linux.PERF.COUNT.HW.BRANCH_MISSES,
                else => unreachable,
            });
        },
        .l1d_misses => {
            attr.type = .HW_CACHE;
            attr.config = cacheConfig(.L1D, .READ, .MISS);
        },
        .task_clock, .context_switches => {
            attr.type = .SOFTWARE;
            attr.config = @backingInt(switch (kind) {
                .task_clock => linux.PERF.COUNT.SW.TASK_CLOCK,
                .context_switches => linux.PERF.COUNT.SW.CONTEXT_SWITCHES,
                else => unreachable,
            });
        },
    }
    attr.read_format = format_total_time_enabled | format_total_time_running;
    attr.flags.disabled = false;
    attr.flags.inherit = inherit;
    // User space only, what kernel.perf_event_paranoid = 2 allows - except a
    // context switch, which the kernel records in its own mode: excluding
    // the kernel would count none (`perf stat -e cs:u` reads 0), so it asks
    // for the kernel and is refused where the host does not allow that.
    attr.flags.exclude_kernel = kind != .context_switches;
    attr.flags.exclude_hv = true;
    // Instructions and cycles - the instruction gate's figure and the speed
    // tripwire's - are pinned to the PMU: the kernel never multiplexes them.
    // The branch and cache misses take the registers left; where a host
    // keeps one for itself (the NMI watchdog's), they share it and their
    // counts are scaled estimates (`Value.estimate`), the record's
    // `pmu_running_share` under 1 says so, and the gate's figures stay
    // exact.
    attr.flags.pinned = kind == .instructions or kind == .cycles;
    return attr;
}

pub const OpenError = error{
    /// The host does not let this user count (kernel.perf_event_paranoid).
    NotPermitted,
    NoSuchProcess,
    /// No such hardware event (a virtual machine without a PMU).
    Unsupported,
    Unexpected,
};

/// One reading of a counter.
pub const Value = struct {
    count: u64,
    enabled_ns: u64,
    running_ns: u64,

    /// The count, scaled by enabled over running time where the kernel
    /// multiplexed the counter (`perf stat`'s estimate); the count itself
    /// where it did not.
    pub fn estimate(v: Value) u64 {
        if (v.running_ns == 0 or v.running_ns >= v.enabled_ns) return v.count;
        return @intCast(@as(u128, v.count) * v.enabled_ns / v.running_ns);
    }

    /// The readings of one event on each kind of core, as one: a thread is on
    /// one core at a time, so the counts and the running times add up, and
    /// each was enabled for as long as the thread ran. Without this a
    /// counter that rests while the thread is on the other kind's cores
    /// would read as multiplexed, and `estimate` would scale it up.
    pub fn sum(readings: []const Value) Value {
        var out: Value = .{ .count = 0, .enabled_ns = 0, .running_ns = 0 };
        for (readings) |v| {
            out.count += v.count;
            out.running_ns += v.running_ns;
            out.enabled_ns = @max(out.enabled_ns, v.enabled_ns);
        }
        return out;
    }
};

pub const Counter = struct {
    /// One kernel counter, or one for each kind of core (`coreKinds`).
    fds: [max_core_kinds]linux.fd_t,
    len: usize,

    /// A counter on thread `pid` (0: the calling thread), any CPU.
    pub fn open(kind: Kind, pid: linux.pid_t, inherit: bool) OpenError!Counter {
        return openAs(kind, pid, attrFor(kind, inherit));
    }

    /// The same, and never pinned: for a figure that may be an estimate
    /// (`Value.estimate`), of something that may count with these counters too.
    pub fn openShared(kind: Kind, pid: linux.pid_t, inherit: bool) OpenError!Counter {
        var attr = attrFor(kind, inherit);
        attr.flags.pinned = false;
        return openAs(kind, pid, attr);
    }

    fn openAs(kind: Kind, pid: linux.pid_t, attr: linux.perf_event_attr) OpenError!Counter {
        if (comptime !supported) return error.Unsupported;
        var self: Counter = .{ .fds = undefined, .len = 0 };
        errdefer self.close();
        const kinds: CoreKinds = if (kind.hardware()) coreKinds() else .{};
        if (kinds.too_many) return error.Unsupported;
        // One kind of core, or none named: the generic event counts on every
        // CPU.
        if (kinds.len < 2) {
            try self.add(attr, pid);
        } else for (kinds.slice()) |core| {
            try self.add(forCoreKind(attr, core), pid);
        }
        return self;
    }

    fn add(self: *Counter, attr: linux.perf_event_attr, pid: linux.pid_t) OpenError!void {
        var asked = attr;
        const rc = linux.perf_event_open(&asked, pid, -1, -1, linux.PERF.FLAG.FD_CLOEXEC);
        switch (linux.errno(rc)) {
            .SUCCESS => {
                self.fds[self.len] = @intCast(rc);
                self.len += 1;
            },
            .ACCES, .PERM => return error.NotPermitted,
            .SRCH => return error.NoSuchProcess,
            .NOENT, .NODEV, .OPNOTSUPP, .INVAL => return error.Unsupported,
            else => return error.Unexpected,
        }
    }

    /// The count and its times now; null when the read fails. That of a pinned
    /// counter does for good once no register was free for it as its thread came
    /// on a CPU: the kernel takes it out and answers the end of a file
    /// (kernel/events/core.c, perf_read; GitHub #2212). Zen 5 has six registers,
    /// and a launch pins four on its main thread. Whoever counts the runner
    /// itself takes from the same six.
    pub fn read(self: Counter) ?Value {
        if (comptime !supported) return null;
        var readings: [max_core_kinds]Value = undefined;
        for (self.fds[0..self.len], readings[0..self.len]) |fd, *v| v.* = readOne(fd) orelse return null;
        return Value.sum(readings[0..self.len]);
    }

    fn readOne(fd: linux.fd_t) ?Value {
        var buf: [3]u64 = undefined;
        while (true) {
            const rc = linux.read(fd, @ptrCast(&buf), @sizeOf(@TypeOf(buf)));
            switch (linux.errno(rc)) {
                .SUCCESS => {
                    if (rc != @sizeOf(@TypeOf(buf))) return null;
                    return .{ .count = buf[0], .enabled_ns = buf[1], .running_ns = buf[2] };
                },
                .INTR => continue,
                else => return null,
            }
        }
    }

    pub fn close(self: Counter) void {
        if (comptime !supported) return;
        for (self.fds[0..self.len]) |fd| _ = linux.close(fd);
    }
};

/// The names of the thread an engine runs its page on: Crane's Browser
/// thread (src/browser/BrowserHost.zig, `spawnThread(.{ .name =
/// "crane-browser" })`). The crane binary's first thread only starts that
/// thread and waits: a perf record of one timers.html launch put 3,313
/// samples on crane-browser and 2 on the first thread (lane mc688,
/// [ruling perfm692-4]), so the first thread's count read an idle thread.
/// An engine with none of these names (a browser) keeps its first thread's.
pub const page_thread_names = [_][]const u8{"crane-browser"};

/// One launch's counters: opened by `spawn`, read at each mark, closed by
/// `finish` after the launch's processes ended. The inherited ones count
/// every process and thread of the engine; `main_*` the thread that runs
/// the page alone - the first thread at the spawn, moved to the page's
/// thread at the first reading where it is found by name
/// (`page_thread_names`; the first reading is the page's first mark, before
/// any workload begins, so no delta spans the move).
/// Six hardware counters in all (four inherited, two on the main thread),
/// which the main thread carries at once: as many as the servers' cores
/// have registers (AMD Zen 5: six), so none is multiplexed where the host
/// keeps no register for itself (kernel.nmi_watchdog = 0). Where it keeps
/// one, the pinned instructions and cycles still count throughout and the
/// misses share the rest - each reading's running time over its enabled
/// time says which (`LaunchCounts.hw_running_ns`).
pub const Launch = struct {
    instructions: ?Counter = null,
    cycles: ?Counter = null,
    branch_misses: ?Counter = null,
    l1d_misses: ?Counter = null,
    task_clock: ?Counter = null,
    context_switches: ?Counter = null,
    main_instructions: ?Counter = null,
    main_cycles: ?Counter = null,
    /// Whether the main counters were moved to the page's thread: pending
    /// until the first reading.
    page_thread: enum { pending, found, first_thread } = .pending,
    /// The engine's process (its tid is its main thread's): where the
    /// context switches are read from /proc when the kernel event is refused.
    pid: linux.pid_t = 0,
    /// Why the counters are absent, when the host refused them.
    open_error: ?OpenError = null,
    /// The launcher thread, waiting for `finish`; and the end of the pipe
    /// whose closing releases it.
    thread: ?std.Thread = null,
    release_fd: linux.fd_t = -1,

    const fields = .{ "instructions", "cycles", "branch_misses", "l1d_misses", "task_clock", "context_switches", "main_instructions", "main_cycles" };
    /// The hardware counters, whose enabled and running times are summed.
    const hardware_fields = .{ "instructions", "cycles", "branch_misses", "l1d_misses", "main_instructions", "main_cycles" };

    /// What the counters read now.
    pub fn counts(self: *Launch) proc.LaunchCounts {
        if (comptime !supported) return .{};
        self.attachPageThread();
        const main_instructions = readingOf(self.main_instructions);
        const main_cycles = readingOf(self.main_cycles);
        var out: proc.LaunchCounts = .{
            .page_thread = self.page_thread == .found,
            .main_uncounted = self.instructions != null and pairUncounted(main_instructions, main_cycles, self.pid > 0 and linux.errno(linux.kill(self.pid, @fromBackingInt(0))) == .SRCH),
            .instructions = estimateOf(self.instructions),
            .cycles = estimateOf(self.cycles),
            .main_instructions = if (main_instructions) |v| v.estimate() else 0,
            .main_cycles = if (main_cycles) |v| v.estimate() else 0,
            .branch_misses = estimateOf(self.branch_misses),
            .l1d_misses = estimateOf(self.l1d_misses),
            .task_clock_ns = estimateOf(self.task_clock),
            .context_switches = estimateOf(self.context_switches),
            .has_context_switches = self.context_switches != null,
        };
        inline for (hardware_fields) |field| if (@field(self, field)) |c| if (c.read()) |v| {
            out.hw_enabled_ns += v.enabled_ns;
            out.hw_running_ns += v.running_ns;
            if (comptime std.mem.eql(u8, field, "instructions") or std.mem.eql(u8, field, "cycles")) out.whole_running_ns += v.running_ns;
        };
        // Refused (the kernel's own event at perf_event_paranoid 2): each
        // live thread's /proc counts, over the engine's process set - a
        // lower bound across a thread that ends between two readings.
        if (self.context_switches == null and self.pid > 0) {
            var pids: [proc.max_processes]i32 = undefined;
            const n = proc.members(.{ .root = self.pid }, &pids);
            for (pids[0..n]) |p| out.context_switches += proc.linux.contextSwitches(p);
        }
        return out;
    }

    /// Moves the main counters to the thread that runs the page, once: at
    /// the first reading, where a thread of `page_thread_names` is there.
    pub fn attachPageThread(self: *Launch) void {
        if (self.page_thread != .pending) return;
        self.page_thread = .first_thread;
        if (self.pid <= 0 or self.main_instructions == null) return;
        const tid = proc.linux.threadNamed(self.pid, &page_thread_names) orelse return;
        if (!self.attachThread(tid)) return;
        self.page_thread = .found;
    }

    /// The main counters on thread `tid` in place of the ones open; false
    /// (and the old ones kept) where it cannot be counted.
    fn attachThread(self: *Launch, tid: linux.pid_t) bool {
        const ins = Counter.open(.instructions, tid, false) catch return false;
        const cyc = Counter.open(.cycles, tid, false) catch {
            ins.close();
            return false;
        };
        if (self.main_instructions) |c| c.close();
        if (self.main_cycles) |c| c.close();
        self.main_instructions = ins;
        self.main_cycles = cyc;
        return true;
    }

    /// Whether one thread's two pinned counters did not both count for as long as it ran (GitHub #2212). While the thread lives, one that found
    /// no register has no reading (`Counter.read`). When it has `ended` the kernel answers for that one as for any other, with the time that it
    /// ran: none, or less than its fellow. Each runs whenever the thread does, and they are read microseconds apart. (Two without any time are
    /// those of a thread that has not run since they were opened, which one that has ended did.)
    fn pairUncounted(one: ?Value, other: ?Value, ended: bool) bool {
        const a = (one orelse return true).running_ns;
        const b = (other orelse return true).running_ns;
        if (@min(a, b) == 0) return ended or @max(a, b) > std.time.ns_per_ms;
        return @max(a, b) > std.time.ns_per_ms and @min(a, b) * 100 < @max(a, b) * 98;
    }

    fn readingOf(c: ?Counter) ?Value {
        return (c orelse return null).read();
    }

    fn estimateOf(c: ?Counter) u64 {
        return (readingOf(c) orelse return 0).estimate();
    }

    /// The counters as a selector reads them.
    pub fn source(self: *const Launch) proc.CounterSource {
        return .{ .ctx = self, .readFn = readCounts };
    }

    fn readCounts(ctx: *const anyopaque) proc.LaunchCounts {
        // The first reading may move the main counters (`attachPageThread`):
        // the launch is the runner's own, read under its lock.
        const self: *Launch = @ptrCast(@alignCast(@constCast(ctx)));
        return self.counts();
    }

    /// Releases the launcher thread and closes the counters: after the
    /// launch's processes ended and no reading uses them.
    pub fn finish(self: *Launch) void {
        if (comptime !supported) return;
        if (self.release_fd >= 0) {
            _ = linux.close(self.release_fd);
            self.release_fd = -1;
        }
        if (self.thread) |t| t.join();
        self.thread = null;
        inline for (fields) |field| {
            if (@field(self, field)) |c| c.close();
            @field(self, field) = null;
        }
    }
};

/// Spawns the engine as `std.process.spawn` does, from a launcher thread that
/// first opened `launch`'s inherited counters on itself; then opens the main
/// thread's counter. A host that refuses the counters gets the spawn alone
/// (`launch.open_error` says why).
pub fn spawn(launch: *Launch, io: Io, options: std.process.SpawnOptions) std.process.SpawnError!std.process.Child {
    if (comptime !supported) return std.process.spawn(io, options);
    // Both pipes close on exec: the engine inherits neither end.
    var ready: [2]linux.fd_t = undefined;
    if (linux.errno(linux.pipe2(&ready, .{ .CLOEXEC = true })) != .SUCCESS) return error.SystemResources;
    var release: [2]linux.fd_t = undefined;
    if (linux.errno(linux.pipe2(&release, .{ .CLOEXEC = true })) != .SUCCESS) {
        closeAll(&ready);
        return error.SystemResources;
    }
    var job: Job = .{ .launch = launch, .io = io, .options = &options, .ready_w = ready[1], .release_r = release[0] };
    const thread = std.Thread.spawn(.{}, launcher, .{&job}) catch {
        closeAll(&ready);
        closeAll(&release);
        return error.SystemResources;
    };
    // The launcher writes one byte when the spawn has returned; its fields
    // are not written after that. The byte orders the two threads for the
    // kernel; `done` says so to ThreadSanitizer, which does not see raw
    // read(2) and write(2) as a synchronisation (lane linperf1: its verify
    // run reported the job's result written and read as a race).
    waitByte(ready[0]);
    _ = linux.close(ready[0]);
    while (!job.done.load(.acquire)) std.atomic.spinLoopHint();
    launch.thread = thread;
    launch.release_fd = release[1];
    const child = job.result catch |err| {
        launch.finish();
        return err;
    };
    // The engine's main thread alone (its tid is its pid): opened after the
    // exec, before any page could send a mark.
    if (child.id) |pid| launch.pid = pid;
    if (launch.instructions != null) if (child.id) |pid| {
        launch.main_instructions = Counter.open(.instructions, pid, false) catch null;
        launch.main_cycles = Counter.open(.cycles, pid, false) catch null;
    };
    return child;
}

/// What the launcher thread needs; the caller's, valid until the launcher
/// writes its ready byte.
const Job = struct {
    launch: *Launch,
    io: Io,
    options: *const std.process.SpawnOptions,
    result: std.process.SpawnError!std.process.Child = error.SystemResources,
    ready_w: linux.fd_t,
    release_r: linux.fd_t,
    /// Set by the launcher, release, after its last write to the job and the
    /// launch and before its ready byte; read by `spawn`, acquire, after it.
    done: std.atomic.Value(bool) = .init(false),
};

/// The launcher thread: the counters on itself, inherited by the process
/// the spawn forks and by everything that process starts; the spawn; the
/// ready byte; then blocked in read(2) until `Launch.finish` closes the
/// release pipe's other end - no user-space instruction of its own counted
/// between the launch's marks.
fn launcher(job: *Job) void {
    const ready_w = job.ready_w;
    const release_r = job.release_r;
    const launch = job.launch;
    if (Counter.open(.instructions, 0, true)) |c| {
        launch.instructions = c;
        launch.cycles = Counter.open(.cycles, 0, true) catch null;
        launch.branch_misses = Counter.open(.branch_misses, 0, true) catch null;
        launch.l1d_misses = Counter.open(.l1d_misses, 0, true) catch null;
        launch.task_clock = Counter.open(.task_clock, 0, true) catch null;
        // Refused at kernel.perf_event_paranoid 2: /proc's counts stand in.
        launch.context_switches = Counter.open(.context_switches, 0, true) catch null;
    } else |err| {
        launch.open_error = err;
    }
    job.result = std.process.spawn(job.io, job.options.*);
    job.done.store(true, .release);
    const one = [1]u8{1};
    while (true) {
        const rc = linux.write(ready_w, &one, 1);
        if (linux.errno(rc) == .INTR) continue;
        break;
    }
    _ = linux.close(ready_w);
    waitByte(release_r);
    _ = linux.close(release_r);
}

/// Blocks until one byte arrives or the other end is closed.
fn waitByte(fd: linux.fd_t) void {
    var b: [1]u8 = undefined;
    while (true) {
        const rc = linux.read(fd, &b, 1);
        if (linux.errno(rc) == .INTR) continue;
        return;
    }
}

fn closeAll(fds: *const [2]linux.fd_t) void {
    for (fds) |fd| _ = linux.close(fd);
}

const testing = std.testing;

test "a counter's attributes: a hardware count of user-space instructions or cycles, inherited when asked, read with its enabled and running times" {
    const ins = attrFor(.instructions, true);
    try testing.expectEqual(linux.PERF.TYPE.HARDWARE, ins.type);
    try testing.expectEqual(@as(u64, @backingInt(linux.PERF.COUNT.HW.INSTRUCTIONS)), ins.config);
    try testing.expect(ins.flags.inherit);
    try testing.expect(ins.flags.exclude_kernel);
    try testing.expect(ins.flags.exclude_hv);
    try testing.expect(!ins.flags.disabled);
    // The gate's figures are pinned: never multiplexed (#692).
    try testing.expect(ins.flags.pinned);
    try testing.expect(attrFor(.cycles, false).flags.pinned);
    try testing.expect(!attrFor(.branch_misses, true).flags.pinned);
    try testing.expect(!attrFor(.l1d_misses, true).flags.pinned);
    try testing.expectEqual(@as(u64, 3), ins.read_format);
    const cyc = attrFor(.cycles, false);
    try testing.expectEqual(@as(u64, @backingInt(linux.PERF.COUNT.HW.CPU_CYCLES)), cyc.config);
    try testing.expect(!cyc.flags.inherit);
    try testing.expectEqual(@as(u32, @sizeOf(linux.perf_event_attr)), cyc.size);
}

test "the six hardware counters and the waiting counters: their types and configs, and which ask for the kernel (#692)" {
    const bm = attrFor(.branch_misses, true);
    try testing.expectEqual(linux.PERF.TYPE.HARDWARE, bm.type);
    try testing.expectEqual(@as(u64, @backingInt(linux.PERF.COUNT.HW.BRANCH_MISSES)), bm.config);
    try testing.expect(bm.flags.exclude_kernel);
    const l1 = attrFor(.l1d_misses, true);
    try testing.expectEqual(linux.PERF.TYPE.HW_CACHE, l1.type);
    // L1D (0) | READ (0) << 8 | MISS (1) << 16: perf's L1-dcache-load-misses.
    try testing.expectEqual(@as(u64, 0x10000), l1.config);
    const tc = attrFor(.task_clock, true);
    try testing.expectEqual(linux.PERF.TYPE.SOFTWARE, tc.type);
    try testing.expectEqual(@as(u64, @backingInt(linux.PERF.COUNT.SW.TASK_CLOCK)), tc.config);
    try testing.expect(tc.flags.exclude_kernel);
    // A context switch is the kernel's own event: excluding the kernel
    // counts none.
    const cs = attrFor(.context_switches, true);
    try testing.expectEqual(linux.PERF.TYPE.SOFTWARE, cs.type);
    try testing.expectEqual(@as(u64, @backingInt(linux.PERF.COUNT.SW.CONTEXT_SWITCHES)), cs.config);
    try testing.expect(!cs.flags.exclude_kernel);
    // Six hardware counters in all: the four inherited and the main thread's
    // two (`Launch.hardware_fields`).
    var n: usize = 0;
    inline for (@typeInfo(Kind).@"enum".field_names) |name| {
        if (@field(Kind, name).hardware()) n += 1;
    }
    try testing.expectEqual(@as(usize, 4), n);
    try testing.expectEqual(@as(usize, 6), Launch.hardware_fields.len);
}

test "a multiplexed count is scaled by its enabled over running time; a count that ran throughout is itself" {
    try testing.expectEqual(@as(u64, 1000), (Value{ .count = 1000, .enabled_ns = 50, .running_ns = 50 }).estimate());
    try testing.expectEqual(@as(u64, 2000), (Value{ .count = 1000, .enabled_ns = 100, .running_ns = 50 }).estimate());
    try testing.expectEqual(@as(u64, 7), (Value{ .count = 7, .enabled_ns = 0, .running_ns = 0 }).estimate());
}

test "a thread's two pinned counters that did not run as long as each other did not count it; one that has not run yet is counted (GitHub #2212)" {
    const ran = struct {
        fn ran(ns: u64) Value {
            return .{ .count = ns, .enabled_ns = ns, .running_ns = ns };
        }
    }.ran;
    const ms = std.time.ns_per_ms;
    const wrong = Launch.pairUncounted;
    // No reading: the thread lives, and one of them found no register.
    try testing.expect(wrong(ran(5 * ms), null, false) and wrong(null, ran(5 * ms), false) and wrong(null, null, true));
    // The thread has ended, and one has no time, or neither.
    try testing.expect(wrong(ran(9_000), ran(0), true) and wrong(ran(0), ran(9_000), true) and wrong(ran(0), ran(0), true));
    // One lost its register on the way.
    try testing.expect(wrong(ran(50 * ms), ran(20 * ms), false) and wrong(ran(50 * ms), ran(0), false));
    // Both counted; the thread waits since they were opened; it came to life between the two readings.
    try testing.expect(!wrong(ran(50 * ms), ran(50 * ms + 3_000), true) and !wrong(ran(0), ran(0), false) and !wrong(ran(0), ran(3_000), false));
}

/// Work the optimizer cannot remove: `n` rounds of a data-dependent update.
fn spin(n: u64) u64 {
    var x: u64 = 0x9e3779b97f4a7c15;
    var i: u64 = 0;
    while (i < n) : (i += 1) {
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        std.mem.doNotOptimizeAway(x);
    }
    return x;
}

/// Opens, or says why the test cannot run here: a host that does not let
/// this user count (Ubuntu's kernel.perf_event_paranoid = 4) skips.
fn openOrSkip(kind: Kind, pid: linux.pid_t, inherit: bool) !Counter {
    return Counter.open(kind, pid, inherit) catch |err| switch (err) {
        error.NotPermitted => {
            std.debug.print("perf_event_linux: this host does not let this user count (kernel.perf_event_paranoid): skipped\n", .{});
            return error.SkipZigTest;
        },
        else => return err,
    };
}

test "a counter on this thread counts the instructions it retires" {
    if (!supported) return error.SkipZigTest;
    const c = try openOrSkip(.instructions, 0, false);
    defer c.close();
    const a = c.read() orelse return error.TestUnexpectedResult;
    _ = spin(10_000_000);
    const b = c.read() orelse return error.TestUnexpectedResult;
    // At least one instruction a round; a reading itself costs a few thousand.
    try testing.expect(b.count - a.count >= 10_000_000);
    try testing.expect(b.enabled_ns > 0);
}

test "a counted spawn counts the engine from its first instruction with every process it starts, and its main thread apart" {
    if (!supported) return error.SkipZigTest;
    // Skips where the host refuses counting (the same check the launch makes).
    (try openOrSkip(.instructions, 0, false)).close();
    const io = testing.io;
    var launch: Launch = .{};
    defer launch.finish();
    // The outer shell's main thread only forks and waits; the inner shell, its
    // child, runs the loop (`; true` keeps the outer from exec'ing it). It begins
    // when its input ends: on a busy host the whole of it was over before the main
    // thread's counters were opened (GitHub #2212). An engine is there until the
    // runner ends it, and nothing of a row is before the page's first mark.
    var child = try spawn(&launch, io, .{
        .argv = &.{ "/bin/sh", "-c", "read x; /bin/sh -c 'i=0; while [ $i -lt 20000 ]; do i=$((i+1)); done'; true" },
        .stdin = .pipe,
        .stdout = .ignore,
        .stderr = .ignore,
    });
    child.stdin.?.close(io);
    child.stdin = null;
    try testing.expectEqual(@as(?OpenError, null), launch.open_error);
    _ = try child.wait(io);
    // Read after the whole tree exited: the exited copies were folded in.
    const n = launch.counts();
    errdefer std.debug.print("perf_event_linux: the launch's counts: {any}\n", .{n});
    // 20,000 rounds of a shell loop are tens of millions of instructions.
    try testing.expect(n.instructions > 10_000_000);
    try testing.expect(n.cycles > 0);
    // Every thread was counted for as long as it was on a CPU.
    const share = (proc.Delta{ .task_clock_ns = n.task_clock_ns, .whole_running_ns = n.whole_running_ns }).countedShare() orelse return error.TestUnexpectedResult;
    errdefer std.debug.print("perf_event_linux: counted for {d} of its time\n", .{share});
    try testing.expect(share >= proc.whole_count);
    // The outer shell's main thread did a small part of it.
    try testing.expect(!n.main_uncounted);
    try testing.expect(n.main_instructions > 0);
    try testing.expect(n.main_instructions * 4 < n.instructions);
    // #692: the branch and cache misses and the time on a CPU, inherited by
    // the inner shell, which carries four hardware counters.
    try testing.expect(n.branch_misses > 0);
    try testing.expect(n.l1d_misses > 0);
    try testing.expect(n.task_clock_ns > 0);
    try testing.expect(n.hw_enabled_ns > 0);
    // The outer shell's main thread carries six; its instructions and
    // cycles are pinned, so they count however brief it is. Where the host
    // keeps a register for itself (the NMI watchdog's: AMD Zen 5 has six)
    // the misses share what is left: said, never assumed - the record's
    // `pmu_running_share` says it for every row.
    try testing.expect(n.main_cycles > 0);
    if (n.hw_running_ns < n.hw_enabled_ns) std.debug.print("perf_event_linux: this host multiplexed the misses: the hardware counters ran {d} of {d} ns (kernel.nmi_watchdog holds a register?)\n", .{ n.hw_running_ns, n.hw_enabled_ns });
}

test "a counted spawn of a program that does not exist fails as std.process.spawn does, and leaves nothing open" {
    if (!supported) return error.SkipZigTest;
    const io = testing.io;
    var launch: Launch = .{};
    defer launch.finish();
    try testing.expectError(error.FileNotFound, spawn(&launch, io, .{
        .argv = &.{"/nonexistent/perf_bench-icount1"},
        .stdin = .ignore,
        .stdout = .ignore,
        .stderr = .ignore,
    }));
    try testing.expect(launch.thread == null);
    try testing.expect(launch.instructions == null);
}

/// The first CPU of each kind of core this thread may run on, into `out`;
/// where one set of counters covers every CPU, the first CPU alone.
fn aCpuOfEachKind(out: *[max_core_kinds]usize) []const usize {
    var allowed: linux.cpu_set_t = undefined;
    if (linux.errno(linux.sched_getaffinity(0, @sizeOf(linux.cpu_set_t), &allowed)) != .SUCCESS) return out[0..0];
    const kinds = coreKinds();
    var n: usize = 0;
    if (kinds.len == 0) {
        out[0] = firstCpu(allowed, @splat(~@as(usize, 0))) orelse return out[0..0];
        n = 1;
    } else for (kinds.slice()) |kind| {
        out[n] = firstCpu(allowed, kind.cpus) orelse continue;
        n += 1;
    }
    return out[0..n];
}

fn firstCpu(a: linux.cpu_set_t, b: linux.cpu_set_t) ?usize {
    for (a, b, 0..) |x, y, i| if (x & y != 0) return i * @bitSizeOf(usize) + @ctz(x & y);
    return null;
}

/// This thread on `cpu` alone.
fn runOn(cpu: usize) !void {
    var set: linux.cpu_set_t = @splat(0);
    set[cpu / @bitSizeOf(usize)] = @as(usize, 1) << @intCast(cpu % @bitSizeOf(usize));
    try linux.sched_setaffinity(0, &set);
}

test "a spin counts the same on a core of each kind, and one that moves between them counts whole (#833)" {
    if (!supported) return error.SkipZigTest;
    const c = try openOrSkip(.instructions, 0, false);
    defer c.close();
    var before: linux.cpu_set_t = undefined;
    if (linux.errno(linux.sched_getaffinity(0, @sizeOf(linux.cpu_set_t), &before)) != .SUCCESS) return error.SkipZigTest;
    defer linux.sched_setaffinity(0, &before) catch {};
    var buf: [max_core_kinds]usize = undefined;
    const cpus = aCpuOfEachKind(&buf);
    try testing.expect(cpus.len > 0);

    const rounds = 10_000_000;
    var counts: [max_core_kinds]u64 = undefined;
    for (cpus, counts[0..cpus.len]) |cpu, *n| {
        try runOn(cpu);
        const a = c.read() orelse return error.TestUnexpectedResult;
        _ = spin(rounds);
        const b = c.read() orelse return error.TestUnexpectedResult;
        n.* = b.count - a.count;
        errdefer std.debug.print("perf_event_linux: CPU {d} counted {d} instructions of {d} rounds\n", .{ cpu, n.*, @as(u64, rounds) });
        // At least one instruction a round, on either kind.
        try testing.expect(n.* >= rounds);
    }
    var whole: u64 = 0;
    for (counts[0..cpus.len]) |n| {
        whole += n;
        try testing.expect(n * 100 >= counts[0] * 99 and n * 100 <= counts[0] * 101);
    }
    // One stretch of work over every kind is the sum of its parts, and its
    // estimate is the count: a counter that rests while the thread is on
    // another kind's core was not multiplexed.
    const a = c.read() orelse return error.TestUnexpectedResult;
    for (cpus) |cpu| {
        try runOn(cpu);
        _ = spin(rounds);
    }
    const b = c.read() orelse return error.TestUnexpectedResult;
    const moved = b.count - a.count;
    try testing.expect(moved * 100 >= whole * 99 and moved * 100 <= whole * 101);
    try testing.expect(b.estimate() * 100 <= b.count * 105);
}

test "a hardware event of one kind of core names its counter device in the config's upper half; its count is every kind's, its times one thread's (#833)" {
    const kind: CoreKind = .{ .type = 11, .cpus = @splat(0) };
    const ins = forCoreKind(attrFor(.instructions, true), kind);
    try testing.expectEqual(linux.PERF.TYPE.HARDWARE, ins.type);
    try testing.expectEqual(@as(u64, 11) << 32 | @backingInt(linux.PERF.COUNT.HW.INSTRUCTIONS), ins.config);
    try testing.expect(ins.flags.inherit and ins.flags.pinned);
    try testing.expectEqual(@as(u64, 11) << 32 | 0x10000, forCoreKind(attrFor(.l1d_misses, true), kind).config);
    // 60 of the thread's 100 ns on one kind of core, 40 on the other: 900
    // instructions, none of them an estimate.
    const v: Value = .sum(&.{ .{ .count = 600, .enabled_ns = 100, .running_ns = 60 }, .{ .count = 300, .enabled_ns = 100, .running_ns = 40 } });
    try testing.expectEqual(Value{ .count = 900, .enabled_ns = 100, .running_ns = 100 }, v);
    try testing.expectEqual(@as(u64, 900), v.estimate());
}

test "a counter device's CPU list, as a set of CPUs" {
    const two = parseCpuList("0-4,10-14") orelse return error.TestUnexpectedResult;
    try testing.expectEqual(@as(usize, 0b111110000011111), two[0]);
    try testing.expectEqual(@as(usize, 1), (parseCpuList("64") orelse return error.TestUnexpectedResult)[64 / @bitSizeOf(usize)]);
    // An empty list is a device whose CPUs are all off: no CPU at all.
    try testing.expectEqual(0, linux.CPU_COUNT(parseCpuList("") orelse return error.TestUnexpectedResult));
    for ([_][]const u8{ "a", "3-1", "0-", "0-4096" }) |text| try testing.expectEqual(@as(?linux.cpu_set_t, null), parseCpuList(text));
}

/// A thread of this process that waits for `go`, then spins `n` rounds, then
/// sets `done`.
const Spinner = struct {
    go: std.atomic.Value(bool) = .init(false),
    done: std.atomic.Value(bool) = .init(false),
    n: u64,

    fn run(self: *Spinner) void {
        while (!self.go.load(.acquire)) std.atomic.spinLoopHint();
        _ = spin(self.n);
        self.done.store(true, .release);
    }
};

test "a thread found by its name, and none for a name no thread has ([ruling perfm692-4])" {
    if (!supported) return error.SkipZigTest;
    var s: Spinner = .{ .n = 0 };
    const t = try std.Thread.spawn(.{}, Spinner.run, .{&s});
    defer {
        s.go.store(true, .release);
        t.join();
    }
    try t.setName(testing.io, "perfm692-page");
    const me: i32 = @intCast(std.c.getpid());
    const tid = proc.linux.threadNamed(me, &.{ "no-such-thread", "perfm692-page" }) orelse return error.TestUnexpectedResult;
    try testing.expect(tid != me);
    try testing.expectEqual(@as(?i32, null), proc.linux.threadNamed(me, &.{"no-such-thread"}));
}

test "the main counters move to the thread that runs the page: its count is the large share of the process's on a page's work ([ruling perfm692-4])" {
    if (!supported) return error.SkipZigTest;
    // The process's count, inherited by the thread made after it: as a
    // launch's launcher counts the engine.
    const all = try openOrSkip(.instructions, 0, true);
    defer all.close();
    var s: Spinner = .{ .n = 20_000_000 };
    const t = try std.Thread.spawn(.{}, Spinner.run, .{&s});
    var joined = false;
    defer if (!joined) {
        s.go.store(true, .release);
        t.join();
    };
    try t.setName(testing.io, page_thread_names[0]);
    // A launch of this process: its first thread's counters, as `spawn`
    // opens them; the first reading moves them to the page's thread.
    const me: linux.pid_t = @intCast(std.c.getpid());
    var launch: Launch = .{ .pid = me };
    launch.main_instructions = try Counter.open(.instructions, me, false);
    launch.main_cycles = try Counter.open(.cycles, me, false);
    defer launch.finish();
    const before = launch.counts();
    try testing.expect(before.page_thread);
    const all0 = all.read() orelse return error.TestUnexpectedResult;
    // The page's work, on its thread; this thread waits in the kernel.
    s.go.store(true, .release);
    t.join();
    joined = true;
    const all1 = all.read() orelse return error.TestUnexpectedResult;
    const after = launch.counts();
    const page = after.main_instructions - before.main_instructions;
    // The page's thread did nine tenths or more of what the process did
    // (the first thread only woke it and joined it), the 20 M rounds' worth.
    try testing.expect(page >= 20_000_000);
    try testing.expect(page * 10 >= (all1.count - all0.count) * 9);
    try testing.expect(after.main_cycles > before.main_cycles);
}
