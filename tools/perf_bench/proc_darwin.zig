//! macOS's side of proc.zig: one process's figures from proc_pid_rusage
//! (RUSAGE_INFO_V4), its children from proc_listchildpids, every pid from
//! proc_listallpids, a name from proc_name - the method of lane chromeref1's
//! sampler (wpt-results/lanes/chromeref/scripts/chrome-ref.sh,
//! `sample_tree`), in Zig. Imported on macOS only: its externs are
//! libSystem's.

const std = @import("std");
const proc = @import("proc.zig");
const Usage = proc.Usage;

const RusageInfoV4 = extern struct {
    uuid: [16]u8,
    user_time: u64,
    system_time: u64,
    pkg_idle_wkups: u64,
    interrupt_wkups: u64,
    pageins: u64,
    wired_size: u64,
    resident_size: u64,
    phys_footprint: u64,
    proc_start_abstime: u64,
    proc_exit_abstime: u64,
    child_user_time: u64,
    child_system_time: u64,
    child_pkg_idle_wkups: u64,
    child_interrupt_wkups: u64,
    child_pageins: u64,
    child_elapsed_abstime: u64,
    diskio_bytesread: u64,
    diskio_byteswritten: u64,
    cpu_time_qos_default: u64,
    cpu_time_qos_maintenance: u64,
    cpu_time_qos_background: u64,
    cpu_time_qos_utility: u64,
    cpu_time_qos_legacy: u64,
    cpu_time_qos_user_initiated: u64,
    cpu_time_qos_user_interactive: u64,
    billed_system_time: u64,
    serviced_system_time: u64,
    logical_writes: u64,
    lifetime_max_phys_footprint: u64,
    instructions: u64,
    cycles: u64,
    billed_energy: u64,
    serviced_energy: u64,
    interval_max_phys_footprint: u64,
    runnable_time: u64,
};

comptime {
    // <sys/resource.h>: 16 bytes of uuid and 35 u64 fields.
    std.debug.assert(@sizeOf(RusageInfoV4) == 16 + 35 * 8);
    std.debug.assert(@offsetOf(RusageInfoV4, "phys_footprint") == 72);
}

const RUSAGE_INFO_V4 = 4;

const MachTimebase = extern struct { numer: u32, denom: u32 };

extern "c" fn proc_pid_rusage(pid: c_int, flavor: c_int, buffer: *RusageInfoV4) c_int;
extern "c" fn proc_listchildpids(ppid: c_int, buffer: ?*anyopaque, buffersize: c_int) c_int;
extern "c" fn proc_listallpids(buffer: ?*anyopaque, buffersize: c_int) c_int;
extern "c" fn proc_name(pid: c_int, buffer: [*]u8, buffersize: u32) c_int;
extern "c" fn mach_timebase_info(info: *MachTimebase) c_int;
extern "c" fn mach_absolute_time() u64;

/// Now, in the clock rusage's `proc_start_abstime` uses.
pub fn absoluteNow() u64 {
    return mach_absolute_time();
}

/// rusage times are mach absolute time units (24 MHz ticks on Apple
/// silicon, nanoseconds on Intel): `ns = ticks * numer / denom`.
fn ticksToNs(ticks: u64) u64 {
    var tb: MachTimebase = .{ .numer = 1, .denom = 1 };
    _ = mach_timebase_info(&tb);
    if (tb.denom == 0) return ticks;
    return @intCast(@as(u128, ticks) * tb.numer / tb.denom);
}

pub fn usageOf(pid: i32) ?Usage {
    var info: RusageInfoV4 = undefined;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V4, &info) != 0) return null;
    return .{
        .pid = pid,
        .cpu_ns = ticksToNs(info.user_time + info.system_time),
        .ended_children_ns = ticksToNs(info.child_user_time + info.child_system_time),
        .instructions = info.instructions,
        .cycles = info.cycles,
        .footprint = info.phys_footprint,
        .reusable = reusableOf(pid),
        .resident = info.resident_size,
        .start_abs = info.proc_start_abstime,
        .peak_interval = info.interval_max_phys_footprint,
        .peak_lifetime = info.lifetime_max_phys_footprint,
    };
}

/// <kern/ledger.h>'s, which the SDK does not ship.
const LedgerTemplate = extern struct { name: [32]u8, group: [32]u8, units: [32]u8 };
const LedgerEntry = extern struct { balance: i64, credit: i64, debit: i64, limit: u64, refill_period: u64, last_refill: u64 };
const ledger_entry_info = 1;
const ledger_template_info = 2;
/// More than any macOS keeps for a task (27.3: 70).
const max_ledger_entries = 256;

/// The bytes of `pid`'s pages that its footprint leaves out although they are
/// resident: those it gave back with MADV_FREE_REUSABLE (GitHub #901). The
/// kernel keeps them in the ledger that the footprint comes from, as
/// "reusable", and there a page stays when it is written again, until someone
/// calls MADV_FREE_REUSE on it. Crane's heap does (kit/posix `commitPages`);
/// macOS's malloc does not. Null when the kernel does not say.
///
/// `ledger` is exported by libsystem_kernel and declared in no public header,
/// so it is found at run time, as `resetPeak` finds its call. XNU
/// (bsd/kern/sys_generic.c, `ledger`; osfmk/kern/ledger.c): the template names
/// the entries in the order the other call gives their values, and a process
/// may ask for any other of its own user.
fn reusableOf(pid: i32) ?u64 {
    const sym = std.c.dlsym(rtld_default, "ledger") orelse return null;
    const ledger: *const fn (c_int, usize, ?*anyopaque, ?*anyopaque) callconv(.c) c_int = @ptrCast(@alignCast(sym));
    var names: [max_ledger_entries]LedgerTemplate = undefined;
    var named: i64 = names.len;
    if (ledger(ledger_template_info, @intFromPtr(&names), &named, null) != 0) return null;
    var entries: [max_ledger_entries]LedgerEntry = undefined;
    var count: i64 = entries.len;
    if (ledger(ledger_entry_info, @intCast(pid), &entries, &count) != 0) return null;
    const n: usize = @intCast(std.math.clamp(@min(named, count), 0, max_ledger_entries));
    for (names[0..n], entries[0..n]) |*name, entry| {
        if (std.mem.eql(u8, std.mem.sliceTo(&name.name, 0), "reusable")) return @intCast(@max(entry.balance, 0));
    }
    return null;
}

/// RTLD_DEFAULT (<dlfcn.h>: `((void *) -2)`): every image the process loaded.
const rtld_default: ?*anyopaque = @ptrFromInt(@as(usize, @bitCast(@as(isize, -2))));

/// Starts `pid`'s phys_footprint interval again: its high-water mark, which
/// RUSAGE_INFO_V4's `ri_interval_max_phys_footprint` reads, becomes its
/// footprint now ([ruling tools3-2], queue 81). The call is libproc's
/// `proc_reset_footprint_interval`, exported by libsystem_kernel but not
/// declared in the SDK's public libproc.h, so it is found at run time
/// (dlsym): a system without it reads no high-water mark, and the sampler's
/// peak stands alone. XNU (apple-oss-distributions/xnu main, read
/// 2026-11-30): libsyscall/wrappers/libproc/libproc.c makes it
/// `proc_rlimit_control(pid, RLIMIT_FOOTPRINT_INTERVAL,
/// FOOTPRINT_INTERVAL_RESET)`; bsd/kern/kern_resource.c allows it for a
/// process of the caller's uid (or root), no entitlement; gather_rusage_info
/// reads the mark without resetting it. False when it cannot.
pub fn resetPeak(pid: i32) bool {
    const sym = std.c.dlsym(rtld_default, "proc_reset_footprint_interval") orelse return false;
    const reset: *const fn (c_int) callconv(.c) c_int = @ptrCast(@alignCast(sym));
    return reset(pid) == 0;
}

/// The pids of `pid`'s children, into `out`; how many.
pub fn children(pid: i32, out: []i32) usize {
    var kids: [proc.max_processes]c_int = undefined;
    const got = proc_listchildpids(pid, &kids, @intCast(@sizeOf(@TypeOf(kids))));
    if (got <= 0) return 0;
    // proc_listchildpids returns a count of pids (not bytes) on current
    // macOS; clamp either way.
    const count: usize = @min(@as(usize, @intCast(got)), kids.len);
    var n: usize = 0;
    for (kids[0..count]) |k| {
        if (k <= 0 or n >= out.len) continue;
        out[n] = k;
        n += 1;
    }
    return n;
}

/// Every pid, into `out`; how many.
pub fn allPids(out: []i32) usize {
    const got = proc_listallpids(out.ptr, @intCast(out.len * @sizeOf(i32)));
    if (got <= 0) return 0;
    return @min(@as(usize, @intCast(got)), out.len);
}

/// A process's name (proc_name: its executable's, at most 2 * MAXCOMLEN).
pub fn nameOf(pid: i32, buf: []u8) error{NoSuchProcess}![]const u8 {
    const len = proc_name(pid, buf.ptr, @intCast(buf.len));
    if (len <= 0) return error.NoSuchProcess;
    return buf[0..@intCast(len)];
}
