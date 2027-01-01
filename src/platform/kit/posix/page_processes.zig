//! A process for a page over POSIX (platform protocol 6.13, capability
//! `page_processes`): the program started again as a child, with one end of a
//! socket pair, and what is said over it. Darwin and Linux.
//!
//! Each of the three browsers starts its page processes from a program of its
//! own and hands them the one door to the browser:
//! - Chrome on Linux asks its zygote, a child it started before any thread, to
//!   fork (content/browser/zygote_host/zygote_communication_linux.cc,
//!   content/zygote/zygote_linux.cc), and starts a helper program with
//!   posix_spawn on macOS (base/process/launch_mac.cc); descriptor 3 and up are
//!   what the child was given (base/posix/global_descriptors.h).
//! - Firefox starts its content processes with fork and exec, from a fork
//!   server on Linux where that is on (ipc/glue/ForkServer.cpp), and with
//!   posix_spawn on macOS (ipc/chromium/src/base/process_util_mac.mm).
//! - WebKit starts them as XPC services on macOS (Source/WebKit/UIProcess/
//!   Launcher/cocoa/ProcessLauncherCocoa.mm) and with a socket pair whose
//!   number stands in the arguments on Linux (Launcher/glib/
//!   ProcessLauncherGLib.cpp).
//! posix_spawn does it on both of ours: nothing of the parent is copied, and the
//! parent may have any number of threads.
//!
//! The channel is a stream socket pair and not a pipe pair: one descriptor each,
//! shut from either end by `shutdown`, which ends a read or a write of another
//! thread on it. The kernel closes it when a process ends, however that ends, so
//! the other end always hears of it.

const std = @import("std");
const builtin = @import("builtin");
const platform = @import("platform");
const meminfo = @import("meminfo.zig");

const c = std.c;
const log = std.log.scoped(.platform);
const Error = platform.Error;
const PageChannel = platform.PageChannel;

const is_darwin = builtin.os.tag.isDarwin();
const is_linux = builtin.os.tag == .linux;

/// Where a page's process finds its end of the channel: the first descriptor
/// behind the three that every program has (Chrome's kPrimaryIPCChannel is 3 as
/// well: base/posix/global_descriptors.h kBaseDescriptor).
const channel_descriptor: c.fd_t = 3;
/// And, where it is to be copied, where it is asked for that.
const copier_descriptor: c.fd_t = 4;

/// How much a socket holds that the other end has not read. macOS gives a stream
/// pair 8 KB (net.local.stream.sendspace), so a body of 2 MB would take 256
/// turns between the two; Linux gives 208 KB. The most that Linux allows a
/// program without rights is net.core.wmem_max, 208 KB as a rule: it takes less
/// than is asked for and says nothing.
const socket_buffer_bytes: c_int = 512 * 1024;

const darwin_so_nosigpipe: u32 = 0x1022;
/// Linux: no SIGPIPE when the other end has gone (macOS: the socket's option).
const no_signal: u32 = if (is_linux) c.MSG.NOSIGNAL else 0;
/// Linux: this write takes what there is room for. macOS looks at no such flag as it
/// writes, only at the descriptor's own (XNU bsd/kern/uipc_socket.c, sosendcheck:
/// SS_NBIO). So there neither end waits by itself, and who is to wait does it in
/// `waitUntil`.
const no_wait: u32 = if (is_darwin) 0 else c.MSG.DONTWAIT;

fn lastError() c.E {
    return @fromBackingInt(@intCast(c._errno().*));
}

fn mapError(err: c.E) Error {
    return switch (err) {
        .ACCES, .PERM => error.AccessDenied,
        .NOMEM, .NOBUFS, .AGAIN, .MFILE, .NFILE => error.OutOfMemory,
        .NOENT => error.NotFound,
        else => error.Io,
    };
}

fn fdOf(channel: PageChannel) c.fd_t {
    return @intCast(channel.handle);
}

fn setCloseOnExec(fd: c.fd_t) void {
    _ = c.fcntl(fd, c.F.SETFD, @as(c_int, c.FD_CLOEXEC));
}

extern "c" fn socketpair(domain: c_uint, kind: c_uint, protocol: c_uint, pair: *[2]c.fd_t) c_int;

pub fn newPageChannelPair() Error![2]PageChannel {
    var pair: [2]c.fd_t = undefined;
    // Closed in any program that another thread starts meanwhile, where the system
    // can say so from the first moment; macOS starts none with what is not named
    // (`spawn_cloexec_default`).
    const kind: c_uint = if (is_linux) c.SOCK.STREAM | c.SOCK.CLOEXEC else c.SOCK.STREAM;
    if (socketpair(c.AF.UNIX, kind, 0, &pair) != 0) return mapError(lastError());
    for (&pair) |*fd| {
        setCloseOnExec(fd.*);
        // Clear of the child's own three and of the channel's place there, so that
        // what the child is given lands on nothing that is still to be given.
        if (fd.* <= channel_descriptor) {
            const moved = c.fcntl(fd.*, c.F.DUPFD_CLOEXEC, @as(c_int, channel_descriptor + 1));
            if (moved < 0) {
                const err = lastError();
                for (pair) |each| _ = c.close(each);
                return mapError(err);
            }
            _ = c.close(fd.*);
            fd.* = moved;
        }
        const size = socket_buffer_bytes;
        _ = c.setsockopt(fd.*, c.SOL.SOCKET, c.SO.SNDBUF, &size, @sizeOf(c_int));
        _ = c.setsockopt(fd.*, c.SOL.SOCKET, c.SO.RCVBUF, &size, @sizeOf(c_int));
        if (is_darwin) {
            const one: c_int = 1;
            _ = c.setsockopt(fd.*, c.SOL.SOCKET, darwin_so_nosigpipe, &one, @sizeOf(c_int));
            const nonblocking: u32 = @bitCast(c.O{ .NONBLOCK = true });
            if (c.fcntl(fd.*, c.F.SETFL, @as(c_int, @bitCast(nonblocking))) < 0) {
                const err = lastError();
                for (pair) |each| _ = c.close(each);
                return mapError(err);
            }
        }
    }
    return .{ .{ .handle = pair[0] }, .{ .handle = pair[1] } };
}

// posix_spawn's two records. Both C libraries of Linux keep them in structures of
// 80 and 336 bytes (glibc spawn.h, musl spawn.h), and nothing here looks into them;
// macOS keeps a pointer in each.
const SpawnRecord = if (is_darwin) ?*anyopaque else extern struct { words: [64]u64 };

extern "c" fn posix_spawn_file_actions_init(actions: *SpawnRecord) c_int;
extern "c" fn posix_spawn_file_actions_destroy(actions: *SpawnRecord) c_int;
extern "c" fn posix_spawn_file_actions_addopen(actions: *SpawnRecord, fd: c.fd_t, path: [*:0]const u8, flags: c_int, mode: c_uint) c_int;
extern "c" fn posix_spawn_file_actions_adddup2(actions: *SpawnRecord, from: c.fd_t, to: c.fd_t) c_int;
extern "c" fn posix_spawnattr_init(attributes: *SpawnRecord) c_int;
extern "c" fn posix_spawnattr_destroy(attributes: *SpawnRecord) c_int;
extern "c" fn posix_spawnattr_setflags(attributes: *SpawnRecord, flags: c_short) c_int;
extern "c" fn posix_spawnattr_setsigmask(attributes: *SpawnRecord, mask: *const c.sigset_t) c_int;
extern "c" fn posix_spawn(pid: *c.pid_t, path: [*:0]const u8, actions: *const SpawnRecord, attributes: *const SpawnRecord, argv: [*:null]const ?[*:0]const u8, envp: [*:null]const ?[*:0]const u8) c_int;

/// macOS, <libproc.h>: the path of a process's program; 0 where it has none any more.
extern "c" fn proc_pidpath(pid: c_int, buffer: *anyopaque, size: u32) c_int;
/// <sys/proc_info.h> PROC_PIDPATHINFO_MAXSIZE; more is refused.
const darwin_most_path = 4 * 1024;

/// <spawn.h>: the child's signal mask is the one given.
const spawn_set_sigmask: c_short = 0x0008;
/// macOS: nothing is open in the child but what the actions name.
const spawn_cloexec_default: c_short = if (is_darwin) 0x4000 else 0;

/// This program's own file: the very one that the process was started from, though another
/// stands under its name by now. A browser that was updated while it runs starts its pages from
/// the program that it is. Linux has a link that names it. macOS says where it is, not which link
/// it was started by; once another file is there, or none, what is `held` is started under a name of
/// its own. (The first message's build id tells a program that is another one all the same.)
fn ownProgram(held: platform.OwnProgram, buffer: []u8) Error![:0]const u8 {
    if (is_linux) return "/proc/self/exe";
    if (!is_darwin) return error.NotSupported;
    const path = whereItIs(buffer);
    if (held.handle < 0) return path orelse error.NotFound;
    if (path) |there| if (isAt(held, there)) return there;
    return nameHeld(held, buffer);
}

/// macOS, by what the system still knows of the file that runs: null, or another file's name, once it has none.
fn whereItIs(buffer: []u8) ?[:0]const u8 {
    const length = proc_pidpath(c.getpid(), buffer.ptr, @intCast(@min(buffer.len, darwin_most_path)));
    if (length <= 0 or length >= buffer.len) return null;
    buffer[@intCast(length)] = 0;
    return buffer[0..@intCast(length) :0];
}

pub fn holdOwnProgram() platform.OwnProgram {
    if (!is_darwin) return .{};
    var buffer: [darwin_most_path]u8 = undefined;
    const fd = c.open((whereItIs(&buffer) orelse return .{}).ptr, .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
    return .{ .handle = fd };
}

pub fn letOwnProgramGo(own: platform.OwnProgram) void {
    if (!is_darwin or own.handle < 0) return;
    var buffer: [text_bytes]u8 = undefined;
    if (nameFor(own, &buffer)) |name| {
        _ = c.unlink(name.ptr);
        const folder = std.mem.lastIndexOfScalar(u8, name, '/').?;
        buffer[folder] = 0;
        _ = c.rmdir(buffer[0..folder :0].ptr);
    } else |_| {}
    _ = c.close(@intCast(own.handle));
}

fn isAt(held: platform.OwnProgram, path: [:0]const u8) bool {
    var own: c.Stat = undefined;
    var there: c.Stat = undefined;
    if (c.fstat(@intCast(held.handle), &own) != 0 or c.stat(path.ptr, &there) != 0) return false;
    return own.ino == there.ino and own.dev == there.dev;
}

/// macOS, <sys/clonefile.h>: a file more with what `from` has, on the same volume, in a tenth of a millisecond
/// and with no room of its own.
extern "c" fn fclonefileat(from: c.fd_t, folder: c.fd_t, path: [*:0]const u8, flags: u32) c_int;
/// <copyfile.h>, with COPYFILE_DATA.
extern "c" fn fcopyfile(from: c.fd_t, to: c.fd_t, state: ?*anyopaque, flags: u32) c_int;
const copyfile_data: u32 = 1 << 3;
/// <unistd.h> _CS_DARWIN_USER_TEMP_DIR: the user's own folder for what does not last. Nobody else may write there.
extern "c" fn confstr(name: c_int, buffer: ?[*]u8, size: usize) usize;
const darwin_user_temp_dir: c_int = 65537;
extern "c" fn getprogname() [*:0]const u8;

/// The name that `nameHeld` gives: this process's alone.
fn nameFor(held: platform.OwnProgram, buffer: []u8) Error![:0]u8 {
    var own: c.Stat = undefined;
    if (c.fstat(@intCast(held.handle), &own) != 0) return mapError(lastError());
    var folder: [1024]u8 = undefined;
    const length = confstr(darwin_user_temp_dir, &folder, folder.len);
    if (length == 0 or length > folder.len) return error.NotFound;
    return std.fmt.bufPrintSentinel(buffer, "{s}crane-{d}-{x}/{s}", .{ folder[0 .. length - 1], c.getpid(), own.ino, getprogname() }, 0) catch error.OutOfMemory;
}

/// macOS starts a program by its path alone, and a file that is only held has none: it gets one. That stays until
/// `letOwnProgramGo`: a program whose file goes as it starts is ended by the system as often as not, and the
/// system looks a new file through before it runs for the first time, which takes it most of a second.
fn nameHeld(held: platform.OwnProgram, buffer: []u8) Error![:0]const u8 {
    const name = try nameFor(held, buffer);
    if (c.access(name.ptr, c.X_OK) == 0) return name;
    const folder = std.mem.lastIndexOfScalar(u8, name, '/').?;
    buffer[folder] = 0;
    if (c.mkdir(buffer[0..folder :0].ptr, 0o700) != 0 and lastError() != .EXIST) return mapError(lastError());
    buffer[folder] = '/';
    // (Another thread may have been here meanwhile.)
    if (fclonefileat(@intCast(held.handle), c.AT.FDCWD, name.ptr, 0) == 0 or lastError() == .EXIST) return name;
    // It is on another volume, or on one that has no such copies.
    var unfinished: [text_bytes]u8 = undefined;
    const part = std.fmt.bufPrintSentinel(&unfinished, "{s}.{x}", .{ name, @intFromPtr(&unfinished) }, 0) catch return error.OutOfMemory;
    const to = c.open(part.ptr, .{ .ACCMODE = .WRONLY, .CREAT = true, .EXCL = true, .CLOEXEC = true }, @as(c_uint, 0o700));
    if (to < 0) return mapError(lastError());
    const failed = fcopyfile(@intCast(held.handle), to, null, copyfile_data) != 0;
    _ = c.close(to);
    if (!failed and c.rename(part.ptr, name.ptr) == 0) return name;
    const err = mapError(lastError());
    _ = c.unlink(part.ptr);
    return err;
}

/// Linux: the words that started this program, up to its own name, where the system's loader was told to start it
/// (`ld.so [option]... program`, ld.so(8)): the loader is what /proc/self/exe names then, and it starts a page's process
/// in the same way. How many there are; 0: the system started the program itself, and gave it the loader's place.
fn loadersWords(text: []u8, used: *usize, words: []?[*:0]const u8) Error!usize {
    if (!is_linux or builtin.link_mode != .dynamic or c.getauxval(std.elf.AT.BASE) != 0) return 0;
    var buffer: [text_bytes / 2]u8 = undefined;
    const fd = c.open("/proc/self/cmdline", .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
    if (fd < 0) return 0;
    defer _ = c.close(fd);
    const length = c.read(fd, &buffer, buffer.len);
    if (length <= 0) return 0;
    var given = std.mem.splitScalar(u8, buffer[0..@intCast(length)], 0);
    // Its options that have their value in the next word. (musl's take it behind a `=` as well.)
    const with_value = [_][]const u8{ "--library-path", "--glibc-hwcaps-prepend", "--glibc-hwcaps-mask", "--inhibit-rpath", "--audit", "--preload", "--argv0" };
    var count: usize = 0;
    // (The first is the loader's own name.)
    var is_value = true;
    while (given.next()) |word| {
        if (count == words.len) return error.OutOfMemory;
        words[count] = (try copyText(text, used, word)).ptr;
        count += 1;
        if (!is_value and !std.mem.startsWith(u8, word, "--")) return count;
        is_value = !is_value and for (with_value) |option| {
            if (std.mem.eql(u8, word, option)) break true;
        } else false;
    }
    return 0;
}

/// How many arguments a page's process may be given, and how many bytes they and
/// the program's path are: what it needs comes in the channel's first message.
const max_arguments = 30;
const text_bytes = 16 * 1024;
/// And how many words the system's loader may stand in front of them (`loadersWords`).
const max_loader_words = 20;

pub fn pageProcessRoom() platform.PageProcessRoom {
    var memory: u64 = std.process.totalSystemMemory() catch 0;
    var most: u64 = std.math.maxInt(u32);
    var limit: c.rlimit = undefined;
    if (c.getrlimit(.NPROC, &limit) == 0) most = @min(most, limit.cur);
    const container = meminfo.ownContainerAllows();
    if (container.memory) |bytes| memory = @min(memory, bytes);
    if (container.tasks) |tasks| most = @min(most, tasks);
    // (Linux counts threads for a user and for a container, macOS a user's processes.)
    return .{ .memory = memory, .processes = @intCast(most), .threads = if (is_linux) @intCast(most) else std.math.maxInt(u32) };
}

pub fn startPageProcess(options: *const platform.PageProcessOptions) Error!platform.PageProcess {
    var text: [text_bytes]u8 = undefined;
    var used: usize = 0;
    const is_own = options.program.len == 0;
    const program: [:0]const u8 = if (is_own) blk: {
        const own = try ownProgram(options.own, &text);
        used = own.len + 1;
        break :blk own;
    } else try copyText(&text, &used, options.program.slice());

    var argv: [max_loader_words + max_arguments + 1]?[*:0]const u8 = @splat(null);
    var given = if (is_own) try loadersWords(&text, &used, argv[0..max_loader_words]) else 0;
    if (given == 0) {
        argv[0] = if (is_linux and is_own) (try whereOwnProgramIs(&text, &used)).ptr else program.ptr;
        given = 1;
    }
    const arguments = options.arguments.slice();
    if (arguments.len > max_arguments) return error.OutOfMemory;
    for (arguments, given..) |argument, i| argv[i] = (try copyText(&text, &used, argument.slice())).ptr;

    if (options.is_copied and page_process_copies == .unsupported) return error.NotSupported;
    const nothing: PageChannel = .{ .handle = -1 };
    const is_given = options.channel.handle >= 0;
    const pair: [2]PageChannel = if (is_given) .{ nothing, options.channel } else try newPageChannelPair();
    // The child's end is the child's alone from here.
    defer if (!is_given) pageChannelClose(pair[1]);
    errdefer if (!is_given) pageChannelClose(pair[0]);
    const copier: [2]PageChannel = if (options.is_copied) try newCopierPair() else .{ nothing, nothing };
    defer if (options.is_copied) pageChannelClose(copier[1]);
    errdefer if (options.is_copied) pageChannelClose(copier[0]);

    var actions: SpawnRecord = undefined;
    if (posix_spawn_file_actions_init(&actions) != 0) return error.OutOfMemory;
    defer _ = posix_spawn_file_actions_destroy(&actions);
    // What the browser's program writes and reads is its clients': the page of a
    // --dump-dom, an MCP client's stdio. A page's process has its errors alone.
    const read_only: c_int = 0;
    const write_only: c_int = 1;
    if (posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", read_only, 0) != 0) return error.OutOfMemory;
    if (posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", write_only, 0) != 0) return error.OutOfMemory;
    if (posix_spawn_file_actions_adddup2(&actions, 2, 2) != 0) return error.OutOfMemory;
    if (posix_spawn_file_actions_adddup2(&actions, fdOf(pair[1]), channel_descriptor) != 0) return error.OutOfMemory;
    if (options.is_copied and posix_spawn_file_actions_adddup2(&actions, fdOf(copier[1]), copier_descriptor) != 0) return error.OutOfMemory;

    var attributes: SpawnRecord = undefined;
    if (posix_spawnattr_init(&attributes) != 0) return error.OutOfMemory;
    defer _ = posix_spawnattr_destroy(&attributes);
    const none = std.mem.zeroes(c.sigset_t);
    if (posix_spawnattr_setsigmask(&attributes, &none) != 0) return error.Io;
    if (posix_spawnattr_setflags(&attributes, spawn_set_sigmask | spawn_cloexec_default) != 0) return error.Io;

    var pid: c.pid_t = 0;
    var surroundings: [1024]?[*:0]const u8 = undefined;
    const failed = posix_spawn(&pid, program.ptr, &actions, &attributes, @ptrCast(&argv), environmentOf(&surroundings));
    if (failed != 0) return mapError(@fromBackingInt(@intCast(failed)));
    return .{ .id = pid, .channel = pair[0], .copier = copier[0] };
}

/// The path of `name`, or, where that has no folder, of the program of that name that lies beside this one.
fn besideOwnProgram(text: []u8, used: *usize, name: []const u8) Error![:0]const u8 {
    if (std.mem.indexOfScalar(u8, name, '/') != null) return copyText(text, used, name);
    var buffer: [darwin_most_path]u8 = undefined;
    const own: []const u8 = if (is_linux) blk: {
        const length = c.readlink("/proc/self/exe", &buffer, buffer.len);
        if (length <= 0) return error.NotFound;
        break :blk buffer[0..@intCast(length)];
    } else whereItIs(&buffer) orelse return error.NotFound;
    const folder = std.mem.lastIndexOfScalar(u8, own, '/') orelse return error.NotFound;
    var path: [text_bytes]u8 = undefined;
    return copyText(text, used, std.fmt.bufPrint(&path, "{s}/{s}", .{ own[0..folder], name }) catch return error.OutOfMemory);
}

/// A pipe, its end for reading first, clear of what the started program has its own descriptors for.
fn newPipe() Error![2]c.fd_t {
    var ends: [2]c.fd_t = undefined;
    // Closed from the first moment in what another thread starts meanwhile: that one would hold this pipe open.
    if ((if (is_linux) c.pipe2(&ends, .{ .CLOEXEC = true }) else c.pipe(&ends)) != 0) return mapError(lastError());
    for (&ends) |*fd| {
        setCloseOnExec(fd.*);
        if (fd.* > copier_descriptor) continue;
        const moved = c.fcntl(fd.*, c.F.DUPFD_CLOEXEC, @as(c_int, copier_descriptor + 1));
        if (moved < 0) {
            const err = lastError();
            for (ends) |each| _ = c.close(each);
            return mapError(err);
        }
        _ = c.close(fd.*);
        fd.* = moved;
    }
    return ends;
}

/// Where a browser finds its DevTools pipe: what it reads, and what it writes. Puppeteer and Playwright give Chrome's there.
const devtools_read_descriptor: c.fd_t = 3;
const devtools_write_descriptor: c.fd_t = 4;

pub fn startDrivenBrowser(options: *const platform.DrivenBrowserOptions) Error!platform.DrivenBrowser {
    var text: [text_bytes]u8 = undefined;
    var used: usize = 0;
    const program = try besideOwnProgram(&text, &used, options.program.slice());
    const arguments = options.arguments.slice();
    if (arguments.len > max_arguments) return error.OutOfMemory;
    var argv: [max_arguments + 2]?[*:0]const u8 = @splat(null);
    argv[0] = program.ptr;
    for (arguments, 1..) |argument, i| argv[i] = (try copyText(&text, &used, argument.slice())).ptr;

    var pipes: [3][2]c.fd_t = undefined;
    var made: usize = 0;
    errdefer for (pipes[0..made]) |ends| for (ends) |fd| {
        _ = c.close(fd);
    };
    while (made < pipes.len) : (made += 1) pipes[made] = try newPipe();
    const commands, const answers, const errors = pipes;

    var actions: SpawnRecord = undefined;
    if (posix_spawn_file_actions_init(&actions) != 0) return error.OutOfMemory;
    defer _ = posix_spawn_file_actions_destroy(&actions);
    const read_only: c_int = 0;
    const write_only: c_int = 1;
    if (posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", read_only, 0) != 0) return error.OutOfMemory;
    if (posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", write_only, 0) != 0) return error.OutOfMemory;
    for ([_][2]c.fd_t{ .{ errors[1], 2 }, .{ commands[0], devtools_read_descriptor }, .{ answers[1], devtools_write_descriptor } }) |its| {
        if (posix_spawn_file_actions_adddup2(&actions, its[0], its[1]) != 0) return error.OutOfMemory;
    }

    var attributes: SpawnRecord = undefined;
    if (posix_spawnattr_init(&attributes) != 0) return error.OutOfMemory;
    defer _ = posix_spawnattr_destroy(&attributes);
    const none = std.mem.zeroes(c.sigset_t);
    if (posix_spawnattr_setsigmask(&attributes, &none) != 0) return error.Io;
    if (posix_spawnattr_setflags(&attributes, spawn_set_sigmask | spawn_cloexec_default) != 0) return error.Io;

    var pid: c.pid_t = 0;
    const failed = posix_spawn(&pid, program.ptr, &actions, &attributes, @ptrCast(&argv), @ptrCast(c.environ));
    if (failed != 0) return mapError(@fromBackingInt(@intCast(failed)));
    // The browser's ends are its own from here.
    for ([_]c.fd_t{ commands[0], answers[1], errors[1] }) |fd| _ = c.close(fd);
    return .{ .id = pid, .pipe = .{ .read = .{ .handle = answers[0] }, .write = .{ .handle = commands[1] } }, .errors = .{ .handle = errors[0] } };
}

/// macOS: one pool of blocks for all processors, in place of one for each, and no pools beside it. A page's process has
/// three threads and little to share out: 0.9 MB of its 9.7 were pages that a pool had begun and not filled. Apple's
/// allocator has the setting for its own small programs, and one that does not know the name goes on without it. (Chrome
/// sets another one of its settings for its processes in the same way: MallocNanoZone in chrome/app/app-Info.plist.)
const one_pool = "MallocSpaceEfficient=1";

/// The environment that a page's process has: this one's, whose own word goes first, and what is for such a process alone.
fn environmentOf(buffer: *[1024]?[*:0]const u8) [*:null]const ?[*:0]const u8 {
    const own: [*:null]const ?[*:0]const u8 = @ptrCast(c.environ);
    if (!is_darwin) return own;
    const entries = std.mem.span(own);
    if (entries.len + 2 > buffer.len) return own;
    @memcpy(buffer[0..entries.len], entries);
    buffer[entries.len] = one_pool;
    buffer[entries.len + 1] = null;
    return buffer[0 .. entries.len + 1 :null].ptr;
}

// ---------------------------------------------------------------------------
// Copies (Linux)
// ---------------------------------------------------------------------------
//
// A process that has made its engine and its Browser, and has no page, is copied for each page, so that
// the kernel shares every page of memory between them until one writes to it. That is Chrome's zygote
// (content/zygote/zygote_linux.cc; Android's, for each app) and Firefox's fork server
// (ipc/glue/ForkServer.cpp); both copy before the engine has an isolate, this one behind that, which is
// where most of the memory is. Safari on macOS starts a program for each page, and so do the other two
// there: a process that is a copy may not use Apple's libraries.
//
// The copies' address space is laid out alike, as Chrome's on Linux: whoever has read one page's
// knows the next one's (Lee et al., "From Zygote to Morula: Fortifying Weakened ASLR on Android", 2014).

/// (The checker of threads has threads of its own, and ends a copy that starts another. Another C library
/// than glibc has its threads' numbers elsewhere: `copyForTheBrowser`.)
pub const page_process_copies: platform.Support = if (is_linux and builtin.target.isGnuLibC() and !builtin.sanitize_thread) .native else .unsupported;

/// How long a copy may take. As a rule it is there in less than a millisecond.
const copy_give_up_ms = 5_000;

/// A message at a time, and no name: `inheritedPageChannel` tells it by its kind.
const copier_kind: c_uint = c.SOCK.SEQPACKET;

fn newCopierPair() Error![2]PageChannel {
    var pair: [2]c.fd_t = undefined;
    if (socketpair(c.AF.UNIX, copier_kind | c.SOCK.CLOEXEC, 0, &pair) != 0) return mapError(lastError());
    for (&pair) |*fd| if (fd.* <= copier_descriptor) {
        const moved = c.fcntl(fd.*, c.F.DUPFD_CLOEXEC, @as(c_int, copier_descriptor + 1));
        if (moved < 0) {
            const err = lastError();
            for (pair) |each| _ = c.close(each);
            return mapError(err);
        }
        _ = c.close(fd.*);
        fd.* = moved;
    };
    return .{ .{ .handle = pair[0] }, .{ .handle = pair[1] } };
}

/// Whether this process was given a copier.
fn hasCopier() bool {
    var kind: c_int = 0;
    var size: c.socklen_t = @sizeOf(c_int);
    return c.getsockopt(copier_descriptor, c.SOL.SOCKET, c.SO.TYPE, &kind, &size) == 0 and kind == @as(c_int, @intCast(copier_kind));
}

/// One descriptor beside a message (cmsg(3): SCM_RIGHTS).
const OneDescriptor = extern struct {
    length: usize = @sizeOf(usize) + 2 * @sizeOf(c_int) + @sizeOf(c_int),
    level: c_int = c.SOL.SOCKET,
    kind: c_int = 1,
    descriptor: c_int,
    padding: c_int = 0,
};

pub fn copyPageProcess(copier: PageChannel, channel: PageChannel) Error!i64 {
    if (comptime page_process_copies == .unsupported) return error.NotSupported;
    // An answer that comes later still would be taken for the next one's.
    errdefer pageChannelShutdown(copier);
    const word: [1]u8 = .{0};
    const part = [1]c.iovec_const{.{ .base = &word, .len = word.len }};
    const beside: OneDescriptor = .{ .descriptor = fdOf(channel) };
    const message: c.msghdr_const = .{ .name = null, .namelen = 0, .iov = &part, .iovlen = part.len, .control = &beside, .controllen = @sizeOf(OneDescriptor), .flags = 0 };
    if (c.sendmsg(fdOf(copier), &message, no_signal | no_wait) < 0) return switch (mapError(lastError())) {
        // Nobody was asked: that one has gone.
        error.Io => error.NotFound,
        else => |err| err,
    };
    var one = [_]c.pollfd{.{ .fd = fdOf(copier), .events = c.POLL.IN, .revents = 0 }};
    if (c.poll(&one, one.len, copy_give_up_ms) <= 0) return error.Io;
    var answer: i32 = 0;
    const got = c.recv(fdOf(copier), std.mem.asBytes(&answer), @sizeOf(i32), no_wait);
    // It went, and had not read what it was asked: Linux says so then, in place of the end.
    if (got < 0 and lastError() == .CONNRESET) return error.NotFound;
    if (got != @sizeOf(i32)) return error.Io;
    if (answer > 0) return answer;
    return for (refusals, 1..) |refused, number| {
        if (answer == -@as(i32, @intCast(number))) break refused;
    } else error.Io;
}

/// Why there is no copy, as who asked for one is told: its place here, below 0, stands for the copy's number.
const refusals = [_]Error{ error.NotSupported, error.Busy, error.OutOfMemory, error.AccessDenied };

pub fn waitForPageCopy(copier: PageChannel) Error!PageChannel {
    if (comptime page_process_copies == .unsupported) return error.NotSupported;
    var word: [1]u8 = undefined;
    var part = [1]std.posix.iovec{.{ .base = &word, .len = word.len }};
    var beside: OneDescriptor = .{ .descriptor = -1 };
    while (true) {
        var message: c.msghdr = .{ .name = null, .namelen = 0, .iov = &part, .iovlen = part.len, .control = &beside, .controllen = @sizeOf(OneDescriptor), .flags = 0 };
        const got = c.recvmsg(fdOf(copier), &message, 0);
        if (got < 0 and lastError() == .INTR) continue;
        if (got <= 0 or message.controllen < @sizeOf(usize) + 3 * @sizeOf(c_int)) return error.NotFound;
        return .{ .handle = beside.descriptor };
    }
}

/// `copyPageProcess`'s answer.
fn sayCopied(copier: PageChannel, copied: Error!c.pid_t) void {
    const answer: i32 = copied catch |err| for (refusals, 1..) |refused, number| {
        if (refused == err) break -@as(i32, @intCast(number));
    } else -1;
    _ = c.send(fdOf(copier), std.mem.asBytes(&answer), @sizeOf(i32), no_signal);
}

pub fn copyThisProcess(copier: PageChannel, channel: PageChannel, threads: u32) Error!bool {
    if (comptime page_process_copies == .unsupported) return error.NotSupported;
    const copy = copyWith(threads) catch |err| {
        sayCopied(copier, err);
        return err;
    };
    if (copy != 0) {
        sayCopied(copier, copy);
        return false;
    }
    _ = c.close(fdOf(copier));
    _ = c.dup2(fdOf(channel), channel_descriptor);
    setCloseOnExec(channel_descriptor);
    _ = c.close(fdOf(channel));
    nameItself();
    return true;
}

/// A copy, if no thread is there that nobody knows of. (A lock that such a one held would be held in the
/// copy for good.)
fn copyWith(threads: u32) Error!c.pid_t {
    const has = try threadCount();
    if (has == threads) return copyForTheBrowser();
    var names: [256]u8 = undefined;
    log.warn("this process has {d} threads and knows of {d}, so it is not copied:{s}", .{ has, threads, threadNames(&names) });
    return error.Busy;
}

/// The names of this process's threads, for whoever looks for the one that is too many: proc_pid_task(5).
fn threadNames(buffer: []u8) []const u8 {
    var names: std.Io.Writer = .fixed(buffer);
    const threads = c.opendir("/proc/self/task") orelse return "";
    defer _ = c.closedir(threads);
    while (c.readdir(threads)) |thread| {
        const number = std.mem.sliceTo(&thread.name, 0);
        var path: [64]u8 = undefined;
        if (number[0] == '.') continue;
        const fd = c.open(std.fmt.bufPrintSentinel(&path, "/proc/self/task/{s}/comm", .{number}, 0) catch continue, c.O{ .ACCMODE = .RDONLY, .CLOEXEC = true });
        if (fd < 0) continue;
        defer _ = c.close(fd);
        var name: [16]u8 = undefined;
        const got = c.read(fd, &name, name.len);
        if (got > 0) names.print(" {s}", .{std.mem.trimEnd(u8, name[0..@intCast(got)], "\n")}) catch break;
    }
    return names.buffered();
}

/// How many threads this process has: proc_pid_stat(5), field 20.
fn threadCount() Error!u32 {
    var buffer: [1024]u8 = undefined;
    const fd = c.open("/proc/self/stat", c.O{ .ACCMODE = .RDONLY, .CLOEXEC = true });
    if (fd < 0) return mapError(lastError());
    defer _ = c.close(fd);
    const got = c.read(fd, &buffer, buffer.len);
    if (got <= 0) return error.Io;
    const text = buffer[0..@intCast(got)];
    // The second field is a name in parentheses, and may have any byte in it.
    var fields = std.mem.tokenizeScalar(u8, text[(std.mem.lastIndexOfScalar(u8, text, ')') orelse return error.Io) + 1 ..], ' ');
    for (3..20) |_| _ = fields.next();
    return std.fmt.parseInt(u32, fields.next() orelse return error.Io, 10) catch error.Io;
}

/// fork(2), whose child is the browser's and not this process's (CLONE_PARENT): the browser waits for a
/// page's process however it came to be. 0 in the copy.
///
/// The C library's own fork has no such word, and does two things more: it repairs the locks of its
/// allocator, which no other thread holds here, and tells the kernel where the library keeps the
/// thread's number, which is written there anew for the copy (a mutex knows its owner by it). So does this
/// one. Chrome's zygote copies itself past the library as well (base/process/launch_posix.cc,
/// ForkWithFlags).
fn copyForTheBrowser() Error!c.pid_t {
    const linux = std.os.linux;
    // What the kernel clears as the thread ends, for one that joins it. (Nobody joins a process's first thread: a
    // kernel without CONFIG_CHECKPOINT_RESTORE, which does not say where that is, is as good.)
    var cleared: usize = 0;
    if (linux.errno(linux.prctl(@backingInt(linux.PR.GET_TID_ADDRESS), @intFromPtr(&cleared), 0, 0, 0)) != .SUCCESS) cleared = 0;
    const number = placeOfNumber(cleared);
    var flags: usize = linux.CLONE.PARENT;
    if (cleared != 0) flags |= linux.CLONE.CHILD_CLEARTID;
    const made = switch (builtin.cpu.arch) {
        // clone(2): the last two stand the other way round on x86-64.
        .x86_64 => linux.syscall5(.clone, flags, 0, 0, cleared, 0),
        else => linux.syscall5(.clone, flags, 0, 0, 0, cleared),
    };
    switch (linux.errno(made)) {
        .SUCCESS => {},
        else => |err| return mapError(err),
    }
    if (made == 0) if (number) |its| {
        its.* = linux.gettid();
    };
    return @intCast(made);
}

/// Where the C library has the calling thread's number, by which others send it signals: the engine's profiler looks at
/// the thread that runs the page in that way. A copy's is another one, and `fork` alone would see to it. glibc
/// tells debuggers the place, under a name of its own: how many bits, how many of them, and how far behind
/// `pthread_self`. Before 2.34 that name is in another library, and the place is the one that the kernel clears;
/// from 2.43 on it is not. Null: neither says where. The copy's thread has its old number there then, which is no
/// other's as long as the process lives that was copied.
fn placeOfNumber(cleared: usize) ?*c.pid_t {
    const own = std.os.linux.gettid();
    if (c.dlsym(null, "_thread_db_pthread_tid")) |name| {
        const field: *const [3]u32 = @ptrCast(@alignCast(name));
        const at: *c.pid_t = @ptrFromInt(@intFromPtr(c.pthread_self()) + field[2]);
        if (field[0] == @bitSizeOf(c.pid_t) and at.* == own) return at;
    }
    if (cleared == 0) return null;
    const at: *c.pid_t = @ptrFromInt(cleared);
    return if (at.* == own) at else null;
}

/// Linux: where this program's file is, for whoever reads a list of processes. (What starts it is
/// the link, which means the same file wherever that is by now.)
fn whereOwnProgramIs(text: []u8, used: *usize) Error![:0]const u8 {
    var buffer: [4096]u8 = undefined;
    const length = c.readlink("/proc/self/exe", &buffer, buffer.len);
    if (length <= 0) return copyText(text, used, "/proc/self/exe");
    return copyText(text, used, buffer[0..@intCast(length)]);
}

fn copyText(text: []u8, used: *usize, value: []const u8) Error![:0]const u8 {
    if (std.mem.indexOfScalar(u8, value, 0) != null) return error.NotFound;
    if (value.len + 1 > text.len - used.*) return error.OutOfMemory;
    const at = used.*;
    @memcpy(text[at..][0..value.len], value);
    text[at + value.len] = 0;
    used.* = at + value.len + 1;
    return text[at..][0..value.len :0];
}

pub fn inheritedPageChannel() Error!platform.InheritedPageChannel {
    if (c.fcntl(channel_descriptor, c.F.GETFD, @as(c_int, 0)) < 0) return error.NotFound;
    // No program that this process starts gets it: the browser would wait for that
    // one's end too (the crash reporter's).
    setCloseOnExec(channel_descriptor);
    var inherited: platform.InheritedPageChannel = .{ .channel = .{ .handle = channel_descriptor } };
    if (is_linux and hasCopier()) {
        setCloseOnExec(copier_descriptor);
        inherited.copier = .{ .handle = copier_descriptor };
    }
    // What else the browser had open and did not mark is none of a page's: a listener,
    // a file of the profile. macOS did not hand it on. (Chrome closes them as well:
    // base/posix/unix_domain_socket.cc and process/launch_posix.cc, CloseSuperfluousFds.)
    if (is_linux) closeFrom(if (inherited.copier.handle >= 0) copier_descriptor + 1 else channel_descriptor + 1);
    if (is_linux) standBeforeTheBrowser();
    if (is_linux) nameItself();
    // Who asks for the end asks all of the browser's processes at once: a terminal at Ctrl-C and
    // when it goes away, a service manager with SIGTERM (systemd's KillMode=control-group,
    // its default). It is the browser's to answer: it ends its pages in their order, and what
    // they write in `pagehide` is kept. Chrome's child processes ignore SIGINT and SIGHUP and
    // Firefox's SIGINT, and end by SIGTERM (160.0.8195.19 and 162.0, /proc/<pid>/status); Safari's are
    // the system's own. SIGKILL ends one page.
    var ignore: c.Sigaction = std.mem.zeroes(c.Sigaction);
    ignore.handler = .{ .handler = c.SIG.IGN };
    for ([_]c.SIG{ .INT, .QUIT, .HUP, .TERM, .PIPE }) |signal| _ = c.sigaction(signal, &ignore, null);
    return inherited;
}

/// When the system's memory is out, Linux ends the process that it would get most back from,
/// each one's own word (0 to 1000 are thousandths of the memory) added to what it holds. A page's
/// says enough that a page goes and never its browser. Chrome's renderers say 300 (content/
/// browser/child_process_launcher_helper_linux.cc, content/public/common/content_constants.cc
/// kLowestRendererOomScore), Firefox's content processes 100 to 233 by how hidden they are
/// (hal/linux/LinuxProcessPriority.cpp). macOS has no such word for a program that is no
/// app of the user's: it ends whoever holds most.
fn standBeforeTheBrowser() void {
    const fd = c.open("/proc/self/oom_score_adj", c.O{ .ACCMODE = .WRONLY, .CLOEXEC = true });
    if (fd < 0) return;
    defer _ = c.close(fd);
    _ = c.write(fd, oom_score, oom_score.len);
}

const oom_score = "300";

/// Linux has a name of 15 bytes for each process, that of the file that it was started from: here a
/// link's, "exe". A page's has its program's, and that it is a page's.
fn nameItself() void {
    var line: [1024]u8 = undefined;
    const fd = c.open("/proc/self/cmdline", c.O{ .ACCMODE = .RDONLY, .CLOEXEC = true });
    if (fd < 0) return;
    defer _ = c.close(fd);
    const got = c.read(fd, &line, line.len);
    if (got <= 0) return;
    const program = std.fs.path.basename(std.mem.sliceTo(line[0..@intCast(got)], 0));
    const suffix = "-page";
    var name: [16]u8 = @splat(0);
    const own = program[0..@min(program.len, name.len - 1 - suffix.len)];
    @memcpy(name[0..own.len], own);
    @memcpy(name[own.len..][0..suffix.len], suffix);
    _ = std.os.linux.prctl(@backingInt(std.os.linux.PR.SET_NAME), @intFromPtr(&name), 0, 0, 0);
}

/// Every descriptor from `first` on, closed. Before any thread.
fn closeFrom(first: c.fd_t) void {
    const linux = std.os.linux;
    if (linux.errno(linux.close_range(first, std.math.maxInt(i32), .{ .UNSHARE = false, .CLOEXEC = false })) == .SUCCESS) return;
    // Linux before 5.9.
    var limit: c.rlimit = undefined;
    const last: c.fd_t = if (c.getrlimit(.NOFILE, &limit) == 0) @intCast(@min(limit.cur, 65536)) else 1024;
    var fd = first;
    while (fd < last) : (fd += 1) _ = c.close(fd);
}

pub fn waitPageProcess(id: i64) platform.PageProcessEnd {
    var status: c_int = 0;
    while (true) {
        const got = c.waitpid(@intCast(id), &status, 0);
        if (got == id) break;
        // Nobody else waits for a child of this program's: it has gone, and its end
        // is not known.
        if (got < 0 and lastError() != .INTR) return .{ .how = .unknown, .code = 0 };
    }
    const bits: u32 = @bitCast(status);
    if (c.W.IFEXITED(bits)) return .{ .how = .exited, .code = c.W.EXITSTATUS(bits) };
    if (c.W.IFSIGNALED(bits)) return .{ .how = .signaled, .code = @intCast(@backingInt(c.W.TERMSIG(bits))) };
    return .{ .how = .unknown, .code = 0 };
}

pub fn killPageProcess(id: i64) void {
    _ = c.kill(@intCast(id), .KILL);
}

/// Stand until `fd` can be read or written, or the other end has gone.
fn waitUntil(fd: c.fd_t, events: i16) void {
    var one = [_]c.pollfd{.{ .fd = fd, .events = events, .revents = 0 }};
    _ = c.poll(&one, one.len, -1);
}

/// Whoever reads waits in `poll` (`waitUntil`), not in recv: on macOS because the descriptor does not
/// wait (`no_wait`), on Linux by this. A socket has one queue there of who waits for it, and recv
/// leaves it for whatever happens to the socket, the other end's taking of a message too, so that the reader of
/// a channel that is written to at the same end woke twice for each message (net/unix/af_unix.c,
/// unix_stream_data_wait and unix_write_space; read December 28, 2026), each time for some 7,000
/// instructions of the system's. poll leaves it for what it asked for alone. Counted, for 1,000 messages that
/// went the other way: in recv 1,000 needless wake-ups on Linux 7.0 and none on macOS 27.3, in poll
/// none on either.
const read_flags: u32 = if (is_linux) c.MSG.DONTWAIT else 0;

pub fn pageChannelRead(channel: PageChannel, buffer: []u8) Error!usize {
    while (true) {
        const got = c.recv(fdOf(channel), buffer.ptr, buffer.len, read_flags);
        if (got >= 0) return @intCast(got);
        switch (lastError()) {
            .INTR => continue,
            .AGAIN => waitUntil(fdOf(channel), c.POLL.IN),
            // The other process ended with something unread.
            .CONNRESET, .PIPE, .NOTCONN => return 0,
            else => |err| return mapError(err),
        }
    }
}

pub fn pageChannelWrite(channel: PageChannel, head: platform.Bytes, body: platform.Bytes, waits: bool) Error!usize {
    const total = head.len + body.len;
    var written: usize = 0;
    while (written < total) {
        const parts = [2]c.iovec_const{
            .{ .base = head.ptr + @min(written, head.len), .len = head.len - @min(written, head.len) },
            .{ .base = body.ptr + (written -| head.len), .len = body.len - (written -| head.len) },
        };
        const first: usize = if (parts[0].len == 0) 1 else 0;
        const count: usize = if (parts[1].len == 0) 1 - first else 2 - first;
        const message: c.msghdr_const = .{
            .name = null,
            .namelen = 0,
            .iov = parts[first..].ptr,
            .iovlen = @intCast(count),
            .control = null,
            .controllen = 0,
            .flags = 0,
        };
        const sent = c.sendmsg(fdOf(channel), &message, if (waits) no_signal else no_signal | no_wait);
        if (sent >= 0) {
            written += @intCast(sent);
            continue;
        }
        switch (lastError()) {
            .INTR => continue,
            // (NOBUFS: macOS, while it has no memory for the copy.)
            .AGAIN, .NOBUFS => if (waits) waitUntil(fdOf(channel), c.POLL.OUT) else return written,
            else => return error.Io,
        }
    }
    return written;
}

/// Each half by itself: macOS does nothing for both at once where one is over already (XNU bsd/kern/uipc_socket.c,
/// soshutdownlock_final), as the other end's shutdown leaves the reading one, and who waits for room to write would go on
/// waiting.
pub fn pageChannelShutdown(channel: PageChannel) void {
    for ([_]c_int{ c.SHUT.WR, c.SHUT.RD }) |half| _ = c.shutdown(fdOf(channel), half);
}

pub fn pageChannelClose(channel: PageChannel) void {
    _ = c.close(fdOf(channel));
}
