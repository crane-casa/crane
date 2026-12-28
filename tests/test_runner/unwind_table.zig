//! The table that std.debug finds a function in when it unwinds a stack, made
//! once and cheaply at the start of a test process.
//!
//! A test's allocator keeps the stack of every allocation, and to follow one
//! std.debug has to know which function each address is in. It reads that from
//! the program's `.eh_frame`, which lists the functions in no order, so it
//! needs them sorted. A linker writes such a list beside it
//! (`.eh_frame_hdr`). Zig 0.17.1 reads and sorts all functions itself, also
//! where the linker's list is there: SelfInfo/Elf.zig, `loadUnwindSections`,
//! asks `Unwind.prepare` for a list of its own in every case. And the
//! compiler's own linker for x86-64 leaves the list out.
//!
//! A test program with the browser in it has 384,000 functions. Sorting them
//! took 3.7 billion instructions in Debug code, in each of the 7,094 processes
//! of tests/html: 25,000 billion of the suite's 40,650.
//!
//! So the runner makes the list before the first test, without std's readers,
//! in 0.14 billion. What is not as the linkers of this toolchain write it is
//! left alone, and std.debug then does as it always did.
//!
//! In a program that the compiler itself has linked and changed (build.zig's -Dstay), what one library
//! brought ends in the middle of the section with the word that says "the last one", and std.debug
//! stops there: it knew none of Crane's functions, and kept no stack. The program's file says how long
//! the section is, and the list goes to its end.
//!
//! std-only, and only for programs that keep the stacks: one without debug
//! information captures none.

const builtin = @import("builtin");
const std = @import("std");
const Allocator = std.mem.Allocator;
const Unwind = std.debug.Dwarf.Unwind;

/// Whether this program unwinds its stacks by such a table.
pub const used = builtin.object_format == .elf and std.options.allow_stack_tracing and std.debug.SelfInfo != void and std.debug.SelfInfo.can_unwind;

/// Gives std.debug the table of the program that holds `address`, where it has
/// made none yet. `self_info` knows its modules already (`loadModuleListOnce`
/// in runner.zig), and no other thread runs. The libraries of the system are
/// left to std.debug: the largest has 4,000 functions.
pub fn give(self_info: *std.debug.SelfInfo, address: usize) void {
    if (!used) return;
    const module = moduleAt(self_info, address) orelse return;
    if (module.unwind != null) return;
    const unwind = make(module, std.debug.getDebugInfoAllocator()) catch return;
    const Sections = @typeInfo(@typeInfo(@FieldType(Module, "unwind")).optional.child).error_union.payload;
    var sections: Sections = .{ .buf = undefined, .len = 1 };
    sections.buf[0] = unwind;
    module.unwind = sections;
}

// std's own records, whose types it does not name for others.
const Module = if (used) @typeInfo(@FieldType(@FieldType(std.debug.SelfInfo, "modules"), "items")).pointer.child else void;
const Function = @typeInfo(@FieldType(@typeInfo(@FieldType(Unwind, "lookup")).optional.child, "sorted_fdes")).pointer.child;

fn moduleAt(self_info: *std.debug.SelfInfo, address: usize) ?*Module {
    for (self_info.ranges.items) |range| {
        if (address >= range.start and address < range.start + range.len) return &self_info.modules.items[range.module_index];
    }
    return null;
}

/// What std.debug would have made of `module`: the entries that functions
/// share, read by std, and the functions by address.
fn make(module: *const Module, gpa: Allocator) !Unwind {
    const header_bytes = module.gnu_eh_frame orelse return error.NoHeader;
    const header_vaddr: u64 = @intFromPtr(header_bytes.ptr) - module.load_offset;
    const header = try Unwind.EhFrameHeader.parse(header_vaddr, header_bytes, @sizeOf(usize), builtin.cpu.arch.endian());
    const section: [*]const u8 = @ptrFromInt(@as(usize, @intCast(module.load_offset + header.eh_frame_vaddr)));
    return fromSection(section, header.eh_frame_vaddr, lengthOf(header.eh_frame_vaddr), gpa);
}

/// How long the section at `vaddr` is, as the program's file says; null when that cannot be read.
fn lengthOf(vaddr: u64) ?usize {
    if (builtin.os.tag != .linux or @sizeOf(usize) != 8) return null;
    const linux = std.os.linux;
    const opened = linux.open("/proc/self/exe", .{ .CLOEXEC = true }, 0);
    if (linux.errno(opened) != .SUCCESS) return null;
    const file: linux.fd_t = @intCast(opened);
    defer _ = linux.close(file);
    var header: std.elf.Elf64_Ehdr = undefined;
    if (linux.pread(file, @ptrCast(&header), @sizeOf(@TypeOf(header)), 0) != @sizeOf(@TypeOf(header))) return null;
    var sections: [128]std.elf.Elf64_Shdr = undefined;
    const size = @as(usize, header.e_shnum) * @sizeOf(std.elf.Elf64_Shdr);
    if (header.e_shnum > sections.len or linux.pread(file, @ptrCast(&sections), size, @intCast(header.e_shoff)) != size) return null;
    for (sections[0..header.e_shnum]) |of| if (of.sh_addr == vaddr and of.sh_size > 0) return @intCast(of.sh_size);
    return null;
}

/// The same for a section at `section`, whose address in the file is `vaddr`. Without its `length` it
/// is over where an entry has none.
fn fromSection(section: [*]const u8, vaddr: u64, length: ?usize, gpa: Allocator) !Unwind {
    const sizes = try measure(section, length);

    // std reads the shared entries - there are few of them - from a copy that
    // holds nothing else, and is told where each really is.
    const shared = try gpa.alloc(u8, sizes.shared_bytes + 4);
    errdefer gpa.free(shared);
    const offsets = try gpa.alloc(u64, sizes.shared);
    defer gpa.free(offsets);
    copyShared(section, offsets, shared);
    var unwind: Unwind = .initSection(.eh_frame, vaddr, shared);
    errdefer unwind.deinit(gpa);
    try unwind.prepare(gpa, @sizeOf(usize), builtin.cpu.arch.endian(), false, false);
    // It leaves out an entry that it cannot read.
    if (unwind.cie_list.len != offsets.len) return error.AnotherForm;
    @memcpy(unwind.cie_list.items(.offset), offsets);
    for (unwind.cie_list.items(.cie)) |cie| if (cie.fde_pointer_enc != address_form) return error.AnotherForm;

    const found = try std.heap.page_allocator.alloc(Function, sizes.functions);
    defer std.heap.page_allocator.free(found);
    try readFunctions(section, vaddr, offsets, found);
    const functions = try gpa.alloc(Function, found.len);
    errdefer gpa.free(functions);
    try sort(found, functions);
    unwind.lookup = .{ .sorted_fdes = functions };
    unwind.frame_section.bytes = section[0..sizes.bytes];
    return unwind;
}

/// How every linker of this toolchain writes a function's address: four bytes,
/// as the distance from where they stand.
const address_form: std.dwarf.EH.PE = .{ .type = .sdata4, .rel = .pcrel };

const Sizes = struct { bytes: usize = 0, functions: usize = 0, shared: usize = 0, shared_bytes: usize = 0 };

// An entry is its length in four bytes, then four that are 0 in an entry that
// functions share, and in a function's lead back to the one it shares; a length
// of 0 ends the section, or what one file brought to it. A shared entry goes on with a version and a string,
// and the string says how addresses are written. It is empty in what the
// compiler's own linker fills a gap with, which no function shares.

fn measure(section: [*]const u8, length: ?usize) !Sizes {
    @setRuntimeSafety(false);
    @disableInstrumentation();
    var sizes: Sizes = .{};
    while (length == null or sizes.bytes + 4 <= length.?) {
        const entry = section + sizes.bytes;
        const own = word(entry);
        if (own == 0) {
            sizes.bytes += 4;
            if (length == null) break;
            continue;
        }
        // A section of more than 4 GB has another form.
        if (own == std.math.maxInt(u32)) return error.AnotherForm;
        if (length) |all| if (own > all - sizes.bytes - 4) return error.AnotherForm;
        if (word(entry + 4) != 0) {
            sizes.functions += 1;
        } else if (entry[9] != 0) {
            sizes.shared += 1;
            sizes.shared_bytes += 4 + own;
        }
        sizes.bytes += 4 + own;
    }
    return sizes;
}

fn copyShared(section: [*]const u8, offsets: []u64, shared: []u8) void {
    @setRuntimeSafety(false);
    @disableInstrumentation();
    var at: usize = 0;
    var copied: usize = 0;
    var i: usize = 0;
    while (i < offsets.len) {
        const size = 4 + word(section + at);
        if (size > 4 and word(section + at + 4) == 0 and section[at + 9] != 0) {
            offsets[i] = at;
            i += 1;
            @memcpy(shared[copied..][0..size], section[at..]);
            copied += size;
        }
        at += size;
    }
    @memset(shared[copied..], 0);
}

fn readFunctions(section: [*]const u8, vaddr: u64, shared: []const u64, functions: []Function) !void {
    @setRuntimeSafety(false);
    @disableInstrumentation();
    var at: usize = 0;
    var i: usize = 0;
    // Functions that share an entry follow each other.
    var last: usize = std.math.maxInt(usize);
    while (i < functions.len) {
        const back = if (word(section + at) == 0) 0 else word(section + at + 4);
        if (back != 0) {
            const entry = at +% 4 -% back;
            if (entry != last) {
                if (std.sort.binarySearch(u64, shared, @as(u64, entry), order) == null) return error.AnotherForm;
                last = entry;
            }
            const distance: i32 = @bitCast(word(section + at + 8));
            functions[i] = .{ .pc_begin = vaddr +% at +% 8 +% @as(u64, @bitCast(@as(i64, distance))), .fde_offset = at };
            i += 1;
        }
        at += 4 + word(section + at);
    }
}

fn order(wanted: u64, entry: u64) std.math.Order {
    return std.math.order(wanted, entry);
}

inline fn word(at: [*]const u8) u32 {
    return @as(*align(1) const u32, @ptrCast(at)).*;
}

/// `from` by address into `to`: three times by eleven bits of it, the lowest
/// first. `from` is written to as well.
fn sort(from: []Function, to: []Function) !void {
    @setRuntimeSafety(false);
    @disableInstrumentation();
    var lowest: u64 = std.math.maxInt(u64);
    var highest: u64 = 0;
    for (from) |*function| {
        if (function.pc_begin < lowest) lowest = function.pc_begin;
        if (function.pc_begin > highest) highest = function.pc_begin;
    }
    if (from.len > 0 and highest - lowest > std.math.maxInt(u32)) return error.AnotherForm;

    var starts: [3][1 << 11]u32 = @splat(@splat(0));
    for (from) |*function| {
        const key = function.pc_begin - lowest;
        starts[0][key & 0x7ff] += 1;
        starts[1][(key >> 11) & 0x7ff] += 1;
        starts[2][key >> 22] += 1;
    }
    var source = from.ptr;
    var target = to.ptr;
    for (&starts, 0..) |*start, digit| {
        const shift: u6 = @intCast(digit * 11);
        var sum: u32 = 0;
        for (start) |*count| {
            const many = count.*;
            count.* = sum;
            sum += many;
        }
        for (0..from.len) |i| {
            const slot = &start[((source[i].pc_begin - lowest) >> shift) & 0x7ff];
            target[slot.*] = source[i];
            slot.* += 1;
        }
        std.mem.swap([*]Function, &source, &target);
    }
}

const testing = std.testing;

/// This program as std.debug knows it, and what std.debug makes of it itself.
fn programItself() !struct { module: *Module, own: Unwind } {
    const self_info = try std.debug.getSelfDebugInfo();
    // Any question about an address has std.debug look which programs and libraries are loaded. Not
    // for the name: a program that the system's loader started has none.
    _ = try self_info.getModuleSlide(std.Options.debug_io, @returnAddress());
    const module = moduleAt(self_info, @returnAddress()) orelse return error.NoModule;
    const header_bytes = module.gnu_eh_frame orelse return error.NoHeader;
    const header_vaddr: u64 = @intFromPtr(header_bytes.ptr) - module.load_offset;
    const endian = builtin.cpu.arch.endian();
    const header = try Unwind.EhFrameHeader.parse(header_vaddr, header_bytes, @sizeOf(usize), endian);
    var own: Unwind = .initEhFrameHdr(header, header_vaddr, @ptrFromInt(@as(usize, @intCast(module.load_offset + header.eh_frame_vaddr))));
    try own.prepare(testing.allocator, @sizeOf(usize), endian, true, false);
    return .{ .module = module, .own = own };
}

test "every function of the program is found as in the table that std.debug makes" {
    if (!used) return error.SkipZigTest;
    const endian = builtin.cpu.arch.endian();
    var program = try programItself();
    defer program.own.deinit(testing.allocator);

    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const made = try make(program.module, arena.allocator());

    const theirs = program.own.lookup.?.sorted_fdes;
    const ours = made.lookup.?.sorted_fdes;
    try testing.expect(theirs.len > 1000);
    try testing.expectEqual(theirs.len, ours.len);
    for (theirs, ours) |their, our| {
        try testing.expectEqual(their.pc_begin, our.pc_begin);
        // Two entries may begin at one address, and either may come first.
        const their_shared, const their_function = try program.own.getFde(their.fde_offset, endian);
        const our_shared, const our_function = try made.getFde(our.fde_offset, endian);
        try testing.expectEqual(their_function.pc_begin, our_function.pc_begin);
        try testing.expectEqualSlices(u8, their_shared.initial_instructions, our_shared.initial_instructions);
    }
}

test "the process start has given std.debug the table, and a stack is followed by it" {
    if (!used) return error.SkipZigTest;
    const self_info = try std.debug.getSelfDebugInfo();
    const module = moduleAt(self_info, @returnAddress()) orelse return error.NoModule;
    const sections = try (module.unwind orelse return error.NoTable);
    // std's own copy of the section has no end: it reads until the last entry.
    try testing.expect(sections.buf[0].frame_section.bytes.len < std.math.maxInt(u32));

    var buffer: [16]usize = undefined;
    const stack = std.debug.captureCurrentStackTrace(.{}, &buffer);
    try testing.expect(stack.return_addresses.len >= 3);
}

/// A section as a linker writes it, entry by entry.
const Section = struct {
    bytes: [512]u8 = @splat(0),
    len: usize = 0,

    const vaddr = 0x10_0000;
    const endian = builtin.cpu.arch.endian();

    fn entry(section: *Section, body: []const u8) usize {
        const at = section.len;
        std.mem.writeInt(u32, section.bytes[at..][0..4], @intCast(body.len), endian);
        @memcpy(section.bytes[at + 4 ..][0..body.len], body);
        section.len += 4 + body.len;
        return at;
    }

    /// One that functions share: version 1, `string`, then how code and data are
    /// aligned, where the return address is, and how an address is written.
    fn shared(section: *Section, form: std.dwarf.EH.PE) usize {
        return section.entry(&.{ 0, 0, 0, 0, 1, 'z', 'R', 0, 1, 0x78, 16, 1, @bitCast(form), 0, 0, 0 });
    }

    /// What the compiler's own linker writes where there is a gap: an empty string, and no more.
    fn gap(section: *Section) usize {
        return section.entry(&.{ 0, 0, 0, 0, 1, 0, 1, 1, 0, 0, 0, 0 });
    }

    fn function(section: *Section, sharing: usize, address: u64) void {
        var body: [16]u8 = @splat(0);
        const at = section.len;
        std.mem.writeInt(u32, body[0..4], @intCast(at + 4 - sharing), endian);
        std.mem.writeInt(i32, body[4..8], @intCast(@as(i64, @intCast(address)) - @as(i64, @intCast(vaddr + at + 8))), endian);
        std.mem.writeInt(u32, body[8..12], 16, endian);
        _ = section.entry(&body);
    }
};

test "functions in no order, two shared entries and a gap: each is found by its address" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var section: Section = .{};
    const first = section.shared(address_form);
    section.function(first, 0x3000);
    section.function(first, 0x1000);
    _ = section.gap();
    const second = section.shared(address_form);
    section.function(second, 0x2000);
    section.function(first, 0x4000);

    // The last entry of one library in the middle, and what fills up behind it.
    section.len += 8;
    section.function(second, 0x5000);

    const all = try fromSection(&section.bytes, Section.vaddr, section.len, arena.allocator());
    const to_the_first_end = try fromSection(&section.bytes, Section.vaddr, null, arena.allocator());
    for ([_]Unwind{ all, to_the_first_end }, [_]usize{ 5, 4 }) |made, known| {
        for ([_]u64{ 0x1000, 0x2000, 0x3000, 0x4000, 0x5000 }, 0..) |address, i| {
            const found = try made.lookupPc(address + 4, 8, Section.endian);
            if (i >= known) {
                // std.debug asks the last function below an address, and its length then.
                _, const function = try made.getFde(found.?, Section.endian);
                try testing.expect(address >= function.pc_begin + function.pc_range);
                continue;
            }
            const shared, const function = try made.getFde(found.?, Section.endian);
            try testing.expectEqual(address, function.pc_begin);
            try testing.expectEqual(@as(u64, 16), function.pc_range);
            try testing.expectEqual(@as(u8, 16), shared.return_address_register);
        }
    }
    // A length that ends inside an entry is none of a section's.
    try testing.expectError(error.AnotherForm, fromSection(&section.bytes, Section.vaddr, section.len - 4, arena.allocator()));
}

test "a section in another form is left to std.debug" {
    // Eight bytes that hold a function's address itself: no linker here writes that.
    var absolute: Section = .{};
    _ = absolute.shared(.{ .type = .absptr, .rel = .abs });
    try testing.expectError(error.AnotherForm, fromSection(&absolute.bytes, Section.vaddr, null, testing.allocator));

    // A function that shares what fills a gap: such an entry says the same.
    var with_gap: Section = .{};
    _ = with_gap.shared(address_form);
    with_gap.function(with_gap.gap(), 0x1000);
    try testing.expectError(error.AnotherForm, fromSection(&with_gap.bytes, Section.vaddr, null, testing.allocator));

    // How a section of more than 4 GB begins.
    var large: Section = .{};
    std.mem.writeInt(u32, large.bytes[0..4], std.math.maxInt(u32), Section.endian);
    try testing.expectError(error.AnotherForm, fromSection(&large.bytes, Section.vaddr, null, testing.allocator));
}

test "the sort: addresses in every order, and some twice" {
    var random: std.Random.DefaultPrng = .init(testing.random_seed);
    var from: [3000]Function = undefined;
    for (&from, 0..) |*function, i| function.* = .{ .pc_begin = 0x5555_0000_0000 + random.random().uintLessThan(u64, if (i % 2 == 0) 1 << 32 else 1 << 10), .fde_offset = i };
    var expected = from;
    std.mem.sort(Function, &expected, {}, struct {
        fn lessThan(_: void, a: Function, b: Function) bool {
            return a.pc_begin < b.pc_begin;
        }
    }.lessThan);
    var to: [from.len]Function = undefined;
    try sort(&from, &to);
    // Both keep the order of equal ones.
    for (expected, to) |a, b| try testing.expectEqual(a, b);

    var none: [0]Function = .{};
    try sort(&none, &none);
    var far = [_]Function{ .{ .pc_begin = 0, .fde_offset = 0 }, .{ .pc_begin = 1 << 33, .fde_offset = 0 } };
    try testing.expectError(error.AnotherForm, sort(&far, to[0..2]));
}
