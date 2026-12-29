//! The step behind the linker for a Mach-O program (GitHub #1219): the system writes a pointer of its constants when
//! the page that has it is first read, and not all of them each time that a process starts.
//!
//! Where a program lies in memory is known when it starts, so every pointer in its data has to be written then. Zig's
//! linker leaves dyld a list of them (LC_DYLD_INFO_ONLY), and dyld goes through it before the program's first
//! instruction: in the release crane 149,000 pointers, nearly all in constants, which made 2.8 MB that nobody else writes
//! each process's own. With chained fixups (LC_DYLD_CHAINED_FIXUPS) each pointer says where the next one is, and the list
//! is one number for a page. From macOS 13 on dyld hands that to the kernel, which writes a page's pointers as it is first
//! read (XNU osfmk/vm/vm_dyld_pager.c; dyld common/... Loader::setUpPageInLinking). Such a page is clean: the system may
//! drop it and make it again, it is not counted as the process's, and one that nobody reads is never made. Older systems'
//! dyld goes through the chains itself.
//!
//! Chrome, Firefox and Safari are linked so, by LLVM's linker or Apple's (-fixup_chains). Zig's knows no such option.
//!
//! The constants with pointers go to the segment __DATA_CONST with it, which dyld lets nobody write to once the program
//! runs. Nothing else moves: every address, the program's UUID and with it its debug information stay as they were. The
//! format is <mach-o/fixup-chains.h>'s.

const std = @import("std");
const macho = std.macho;
const Allocator = std.mem.Allocator;

pub const Error = error{
    /// It is no 64-bit program for one machine, or a number in it leads out of it.
    NotAProgram,
    /// Its linker left no list of LC_DYLD_INFO_ONLY.
    NoList,
    /// The list says something that no chain can.
    Unexpected,
    /// It is signed with somebody's name: that signature would not hold any more.
    Signed,
} || Allocator.Error;

pub const Report = struct {
    rebases: usize = 0,
    binds: usize = 0,
    /// Bytes that went from __DATA to __DATA_CONST.
    constants: u64 = 0,
};

/// The pages that the kernel links: 16 KB, on every Mac with an Apple processor. (An Intel one's links 4 KB at a time. The
/// program for those keeps the list of its linker: platform_build.finished.)
const page: u64 = 0x4000;

/// Where in an image a pointer is, and what it points to.
const Pointer = struct {
    address: u64,
    offset: u64,
    to: union(enum) { rebase: u64, bind: struct { import: u32, addend: u8 } },

    fn before(_: void, a: Pointer, b: Pointer) bool {
        return a.address < b.address;
    }
};

const Import = struct { library: i64, name: []const u8, is_weak: bool };

const Segment = struct { command: macho.segment_command_64, sections: std.ArrayList(macho.section_64) = .empty };

fn int(comptime T: type, bytes: []const u8, at: u64) Error!T {
    return std.mem.readInt(T, (try part(bytes, at, @sizeOf(T)))[0..@sizeOf(T)], .little);
}

fn part(bytes: []const u8, at: u64, length: u64) Error![]const u8 {
    if (at > bytes.len or length > bytes.len - at) return error.NotAProgram;
    return bytes[@intCast(at)..][0..@intCast(length)];
}

fn read(comptime T: type, bytes: []const u8, at: u64) Error!T {
    return std.mem.bytesToValue(T, (try part(bytes, at, @sizeOf(T)))[0..@sizeOf(T)]);
}

/// The numbers of a list of dyld's: LEB128, and bytes of an operation and its number.
const Reader = struct {
    bytes: []const u8,
    at: usize = 0,

    fn byte(r: *Reader) Error!?u8 {
        if (r.at == r.bytes.len) return null;
        defer r.at += 1;
        return r.bytes[r.at];
    }

    fn number(r: *Reader) Error!u64 {
        var value: u64 = 0;
        var shift: u32 = 0;
        while (try r.byte()) |b| : (shift += 7) {
            if (shift > 63) return error.NotAProgram;
            value |= @as(u64, b & 0x7f) << @intCast(shift);
            if (b & 0x80 == 0) return value;
        }
        return error.NotAProgram;
    }

    fn signed(r: *Reader) Error!i64 {
        var value: u64 = 0;
        var shift: u32 = 0;
        while (try r.byte()) |b| {
            if (shift > 63) return error.NotAProgram;
            value |= @as(u64, b & 0x7f) << @intCast(shift);
            shift += 7;
            if (b & 0x80 != 0) continue;
            if (shift < 64 and b & 0x40 != 0) value |= @as(u64, std.math.maxInt(u64)) << @intCast(shift);
            return @bitCast(value);
        }
        return error.NotAProgram;
    }

    fn text(r: *Reader) Error![]const u8 {
        const end = std.mem.indexOfScalarPos(u8, r.bytes, r.at, 0) orelse return error.NotAProgram;
        defer r.at = end + 1;
        return r.bytes[r.at..end];
    }
};

const Program = struct {
    arena: Allocator,
    bytes: []u8,
    segments: std.ArrayList(Segment) = .empty,
    info: macho.dyld_info_command = undefined,
    pointers: std.ArrayList(Pointer) = .empty,
    imports: std.ArrayList(Import) = .empty,

    fn list(p: *const Program, at: u32, size: u32) Error!Reader {
        return .{ .bytes = try part(p.bytes, at, size) };
    }

    fn place(p: *const Program, segment: usize, offset: u64) Error!struct { u64, u64 } {
        if (segment >= p.segments.items.len) return error.NotAProgram;
        const command = p.segments.items[segment].command;
        if (command.filesize < 8 or offset > command.filesize - 8) return error.NotAProgram;
        return .{ command.vmaddr + offset, command.fileoff + offset };
    }

    fn rebase(p: *Program, segment: usize, offset: u64) Error!void {
        const address, const at = try p.place(segment, offset);
        try p.pointers.append(p.arena, .{ .address = address, .offset = at, .to = .{ .rebase = try int(u64, p.bytes, at) } });
    }

    fn readRebases(p: *Program) Error!void {
        var r = try p.list(p.info.rebase_off, p.info.rebase_size);
        var segment: usize = 0;
        var offset: u64 = 0;
        while (try r.byte()) |b| {
            const number = b & macho.REBASE_IMMEDIATE_MASK;
            var times: u64 = 0;
            var between: u64 = 8;
            switch (b & macho.REBASE_OPCODE_MASK) {
                macho.REBASE_OPCODE_DONE => return,
                macho.REBASE_OPCODE_SET_TYPE_IMM => if (number != macho.REBASE_TYPE_POINTER) return error.Unexpected,
                macho.REBASE_OPCODE_SET_SEGMENT_AND_OFFSET_ULEB => {
                    segment = number;
                    offset = try r.number();
                },
                macho.REBASE_OPCODE_ADD_ADDR_ULEB => offset +%= try r.number(),
                macho.REBASE_OPCODE_ADD_ADDR_IMM_SCALED => offset += @as(u64, number) * 8,
                macho.REBASE_OPCODE_DO_REBASE_IMM_TIMES => times = number,
                macho.REBASE_OPCODE_DO_REBASE_ULEB_TIMES => times = try r.number(),
                macho.REBASE_OPCODE_DO_REBASE_ADD_ADDR_ULEB => {
                    times = 1;
                    between +%= try r.number();
                },
                macho.REBASE_OPCODE_DO_REBASE_ULEB_TIMES_SKIPPING_ULEB => {
                    times = try r.number();
                    between +%= try r.number();
                },
                else => return error.Unexpected,
            }
            while (times > 0) : (times -= 1) {
                try p.rebase(segment, offset);
                offset +%= between;
            }
        }
    }

    /// `lazy`: of the functions that dyld used to look up at their first call, each entry behind an end of its own.
    /// (With chains it looks up all of them as the program starts, as with Apple's linker.)
    fn readBinds(p: *Program, r_: Reader, lazy: bool) Error!void {
        var r = r_;
        var segment: usize = 0;
        var offset: u64 = 0;
        var import: Import = .{ .library = 0, .name = "", .is_weak = false };
        var addend: i64 = 0;
        while (try r.byte()) |b| {
            const number = b & macho.BIND_IMMEDIATE_MASK;
            var times: u64 = 0;
            var between: u64 = 8;
            switch (b & macho.BIND_OPCODE_MASK) {
                macho.BIND_OPCODE_DONE => if (!lazy) return,
                macho.BIND_OPCODE_SET_DYLIB_ORDINAL_IMM => import.library = number,
                macho.BIND_OPCODE_SET_DYLIB_ORDINAL_ULEB => import.library = std.math.cast(i64, try r.number()) orelse return error.NotAProgram,
                macho.BIND_OPCODE_SET_DYLIB_SPECIAL_IMM => import.library = if (number == 0) 0 else @as(i64, number) - 16,
                macho.BIND_OPCODE_SET_SYMBOL_TRAILING_FLAGS_IMM => {
                    import.name = try r.text();
                    import.is_weak = number & macho.BIND_SYMBOL_FLAGS_WEAK_IMPORT != 0;
                },
                macho.BIND_OPCODE_SET_TYPE_IMM => if (number != macho.BIND_TYPE_POINTER) return error.Unexpected,
                macho.BIND_OPCODE_SET_ADDEND_SLEB => addend = try r.signed(),
                macho.BIND_OPCODE_SET_SEGMENT_AND_OFFSET_ULEB => {
                    segment = number;
                    offset = try r.number();
                },
                macho.BIND_OPCODE_ADD_ADDR_ULEB => offset +%= try r.number(),
                macho.BIND_OPCODE_DO_BIND => times = 1,
                macho.BIND_OPCODE_DO_BIND_ADD_ADDR_ULEB => {
                    times = 1;
                    between +%= try r.number();
                },
                macho.BIND_OPCODE_DO_BIND_ADD_ADDR_IMM_SCALED => {
                    times = 1;
                    between += @as(u64, number) * 8;
                },
                macho.BIND_OPCODE_DO_BIND_ULEB_TIMES_SKIPPING_ULEB => {
                    times = try r.number();
                    between +%= try r.number();
                },
                else => return error.Unexpected,
            }
            while (times > 0) : (times -= 1) {
                const address, const at = try p.place(segment, offset);
                const which = for (p.imports.items, 0..) |known, i| {
                    if (known.library == import.library and known.is_weak == import.is_weak and std.mem.eql(u8, known.name, import.name)) break i;
                } else new: {
                    try p.imports.append(p.arena, import);
                    break :new p.imports.items.len - 1;
                };
                try p.pointers.append(p.arena, .{ .address = address, .offset = at, .to = .{ .bind = .{ .import = @intCast(which), .addend = std.math.cast(u8, addend) orelse return error.Unexpected } } });
                offset +%= between;
            }
        }
    }

    /// All pointers by address, each once: one that has a name is written by that name.
    fn settle(p: *Program) Error!void {
        const all = p.pointers.items;
        std.mem.sort(Pointer, all, {}, Pointer.before);
        var kept: usize = 0;
        for (all) |pointer| {
            if (kept > 0 and all[kept - 1].address == pointer.address) {
                if (pointer.to == .bind) all[kept - 1] = pointer;
                continue;
            }
            if (pointer.address % 4 != 0 or pointer.address % page > page - 8) return error.Unexpected;
            all[kept] = pointer;
            kept += 1;
        }
        p.pointers.items.len = kept;
    }

    fn segmentNamed(p: *Program, name: []const u8) ?*Segment {
        for (p.segments.items) |*segment| if (std.mem.eql(u8, segment.command.segName(), name)) return segment;
        return null;
    }

    /// The sections in front of the first that the program writes to go from __DATA to __DATA_CONST, if that one begins
    /// a page. How many bytes went.
    fn moveConstants(p: *Program) Error!u64 {
        const constant = p.segmentNamed("__DATA_CONST") orelse return 0;
        const data = p.segmentNamed("__DATA") orelse return 0;
        const written = for (data.sections.items, 0..) |section, i| {
            if (!std.mem.eql(u8, section.sectName(), "__const") and section.type() != macho.S_LAZY_SYMBOL_POINTERS and section.type() != macho.S_NON_LAZY_SYMBOL_POINTERS) break i;
        } else return 0;
        const from = &data.command;
        const cut = data.sections.items[written].addr;
        if (written == 0 or cut % page != 0) return 0;
        // The two lie beside each other, in the file as in memory.
        const between = from.vmaddr -% constant.command.vmaddr;
        if (constant.command.fileoff +% between != from.fileoff or std.mem.alignForward(u64, constant.command.vmsize, page) != between) return 0;
        const moved = cut - from.vmaddr;
        if (moved > from.filesize) return error.NotAProgram;
        for (data.sections.items[0..written]) |section| {
            var its = section;
            its.segname = constant.command.segname;
            try constant.sections.append(p.arena, its);
        }
        data.sections.items = data.sections.items[written..];
        constant.command.vmsize = between + moved;
        constant.command.filesize = between + moved;
        from.vmaddr += moved;
        from.fileoff += moved;
        from.vmsize -= moved;
        from.filesize -= moved;
        return moved;
    }

    /// The pointers' own words, each page's a chain, and what stands in the file for LC_DYLD_CHAINED_FIXUPS.
    fn chain(p: *Program, base: u64) Error![]const u8 {
        var starts: std.ArrayList(u8) = .empty;
        const segments = p.segments.items;
        try append(p.arena, &starts, u32, @intCast(segments.len));
        try starts.appendNTimes(p.arena, 0, 4 * segments.len);
        var next: usize = 0;
        for (segments, 0..) |segment, i| {
            const command = segment.command;
            const first = next;
            while (next < p.pointers.items.len and p.pointers.items[next].address < command.vmaddr + command.vmsize) next += 1;
            const its = p.pointers.items[first..next];
            if (its.len == 0) continue;
            const pages = std.math.cast(u16, std.mem.alignForward(u64, command.filesize, page) / page) orelse return error.Unexpected;
            try starts.appendNTimes(p.arena, 0, std.mem.alignForward(usize, starts.items.len, 8) - starts.items.len);
            std.mem.writeInt(u32, starts.items[4 + 4 * i ..][0..4], @intCast(starts.items.len), .little);
            // dyld_chained_starts_in_segment.
            try append(p.arena, &starts, u32, 22 + 2 * @as(u32, pages));
            try append(p.arena, &starts, u16, @intCast(page));
            try append(p.arena, &starts, u16, pointer_64_offset);
            try append(p.arena, &starts, u64, command.vmaddr - base);
            try append(p.arena, &starts, u32, 0);
            try append(p.arena, &starts, u16, pages);
            const first_of_page = starts.items.len;
            for (0..pages) |_| try append(p.arena, &starts, u16, no_start);
            for (its, 0..) |pointer, k| {
                const at = pointer.address - command.vmaddr;
                const start = starts.items[first_of_page + 2 * @as(usize, @intCast(at / page)) ..][0..2];
                if (std.mem.readInt(u16, start, .little) == no_start) std.mem.writeInt(u16, start, @intCast(at % page), .little);
                const following: u64 = if (k + 1 < its.len and (its[k + 1].address - command.vmaddr) / page == at / page) its[k + 1].address - pointer.address else 0;
                if (following % 4 != 0 or (following != 0 and following < 8)) return error.Unexpected;
                const word: u64 = (following / 4) << 51 | switch (pointer.to) {
                    .rebase => |to| rebased: {
                        const target = (to & std.math.maxInt(u56)) -% base;
                        if (target >> 36 != 0) return error.Unexpected;
                        break :rebased target | (to >> 56) << 36;
                    },
                    .bind => |to| @as(u64, 1) << 63 | @as(u64, to.addend) << 24 | to.import,
                };
                std.mem.writeInt(u64, p.bytes[@intCast(pointer.offset)..][0..8], word, .little);
            }
        }
        if (next != p.pointers.items.len) return error.NotAProgram;
        try starts.appendNTimes(p.arena, 0, std.mem.alignForward(usize, starts.items.len, 4) - starts.items.len);

        var imports: std.ArrayList(u8) = .empty;
        var names: std.ArrayList(u8) = .empty;
        try names.append(p.arena, 0);
        for (p.imports.items) |import| {
            const library = std.math.cast(i8, import.library) orelse return error.Unexpected;
            const name = std.math.cast(u23, names.items.len) orelse return error.Unexpected;
            try append(p.arena, &imports, u32, @as(u8, @bitCast(library)) | @as(u32, @intFromBool(import.is_weak)) << 8 | @as(u32, name) << 9);
            try names.appendSlice(p.arena, import.name);
            try names.append(p.arena, 0);
        }

        // dyld_chained_fixups_header, on a multiple of 8.
        var out: std.ArrayList(u8) = .empty;
        const header = 32;
        for ([_]usize{ 0, header, header + starts.items.len, header + starts.items.len + imports.items.len, p.imports.items.len, import_format, 0, 0 }) |number| try append(p.arena, &out, u32, @intCast(number));
        for ([_][]const u8{ starts.items, imports.items, names.items }) |bytes| try out.appendSlice(p.arena, bytes);
        try out.appendNTimes(p.arena, 0, std.mem.alignForward(usize, out.items.len, 8) - out.items.len);
        return out.items;
    }
};

/// DYLD_CHAINED_PTR_64_OFFSET: a pointer is where it points to from the program's first byte on, since macOS 12.
const pointer_64_offset = 6;
/// DYLD_CHAINED_PTR_START_NONE.
const no_start = 0xffff;
/// DYLD_CHAINED_IMPORT.
const import_format = 1;

fn append(arena: Allocator, out: *std.ArrayList(u8), comptime T: type, value: T) Allocator.Error!void {
    var bytes: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &bytes, value, .little);
    try out.appendSlice(arena, &bytes);
}

/// `bytes`, a linked program, changed where it lies.
pub fn convert(arena: Allocator, bytes: []u8) Error!Report {
    const header = try read(macho.mach_header_64, bytes, 0);
    if (header.magic != macho.MH_MAGIC_64 or header.filetype != macho.MH_EXECUTE) return error.NotAProgram;
    var p: Program = .{ .arena = arena, .bytes = bytes };
    var base: ?u64 = null;
    var info_at: ?u64 = null;
    var signature: ?macho.linkedit_data_command = null;
    const first = @sizeOf(macho.mach_header_64);
    var at: u64 = first;
    for (0..header.ncmds) |_| {
        const command = try read(macho.load_command, bytes, at);
        if (command.cmdsize < @sizeOf(macho.load_command)) return error.NotAProgram;
        switch (command.cmd) {
            .SEGMENT_64 => {
                var segment: Segment = .{ .command = try read(macho.segment_command_64, bytes, at) };
                for (0..segment.command.nsects) |i| try segment.sections.append(arena, try read(macho.section_64, bytes, at + @sizeOf(macho.segment_command_64) + i * @sizeOf(macho.section_64)));
                if (std.mem.eql(u8, segment.command.segName(), "__TEXT")) base = segment.command.vmaddr;
                try p.segments.append(arena, segment);
            },
            .DYLD_INFO, .DYLD_INFO_ONLY => {
                p.info = try read(macho.dyld_info_command, bytes, at);
                info_at = at;
            },
            .CODE_SIGNATURE => signature = try read(macho.linkedit_data_command, bytes, at),
            else => {},
        }
        at += command.cmdsize;
    }
    const info = p.info;
    if (info_at == null) return error.NoList;

    try p.readRebases();
    try p.readBinds(try p.list(info.bind_off, info.bind_size), false);
    try p.readBinds(try p.list(info.lazy_bind_off, info.lazy_bind_size), true);
    // (The list of weak names is for programs that more than one part defines something in: the first definition is
    // everybody's, and that is the program's own, to which its pointers lead already.)
    try p.settle();

    const moved = try p.moveConstants();
    const fixups = try p.chain(base orelse return error.NotAProgram);
    // They take the place of the lists, all of it, zeros behind them: the program's exported names lie behind that, and
    // Apple's own tools (strip) want no gap.
    if (info.export_off < info.rebase_off or fixups.len > info.export_off - info.rebase_off) return error.Unexpected;
    const room = bytes[info.rebase_off..info.export_off];
    @memset(room, 0);
    @memcpy(room[0..fixups.len], fixups);

    // The commands again: two of 16 bytes where one of 48 was.
    var commands: std.ArrayList(u8) = .empty;
    var number = header.ncmds + 1;
    var segment: usize = 0;
    at = first;
    for (0..header.ncmds) |_| {
        const command = try read(macho.load_command, bytes, at);
        switch (command.cmd) {
            .SEGMENT_64 => {
                var its = p.segments.items[segment];
                segment += 1;
                its.command.nsects = @intCast(its.sections.items.len);
                its.command.cmdsize = @intCast(@sizeOf(macho.segment_command_64) + its.sections.items.len * @sizeOf(macho.section_64));
                try commands.appendSlice(arena, std.mem.asBytes(&its.command));
                try commands.appendSlice(arena, std.mem.sliceAsBytes(its.sections.items));
            },
            .DYLD_INFO, .DYLD_INFO_ONLY => {
                const chains: macho.linkedit_data_command = .{ .cmd = .DYLD_CHAINED_FIXUPS, .dataoff = info.rebase_off, .datasize = @intCast(room.len) };
                try commands.appendSlice(arena, std.mem.asBytes(&chains));
                const exported: macho.linkedit_data_command = .{ .cmd = .DYLD_EXPORTS_TRIE, .dataoff = info.export_off, .datasize = info.export_size };
                if (info.export_size != 0) try commands.appendSlice(arena, std.mem.asBytes(&exported)) else number -= 1;
            },
            else => try commands.appendSlice(arena, try part(bytes, at, command.cmdsize)),
        }
        at += command.cmdsize;
    }
    if (commands.items.len > header.sizeofcmds) return error.Unexpected;
    @memset(bytes[first..][0..header.sizeofcmds], 0);
    @memcpy(bytes[first..][0..commands.items.len], commands.items);
    var changed = header;
    changed.ncmds = number;
    changed.sizeofcmds = @intCast(commands.items.len);
    @memcpy(bytes[0..first], std.mem.asBytes(&changed));

    if (signature) |its| try sign(bytes, its);
    var report: Report = .{ .constants = moved };
    for (p.pointers.items) |pointer| switch (pointer.to) {
        .rebase => report.rebases += 1,
        .bind => report.binds += 1,
    };
    return report;
}

/// The linker's own signature, without which no program starts on an Apple processor, is a list of the hashes of the file's
/// pages: made again.
fn sign(bytes: []u8, command: macho.linkedit_data_command) Error!void {
    const Sha256 = std.crypto.hash.sha2.Sha256;
    const all = try part(bytes, command.dataoff, command.datasize);
    const number = struct {
        fn of(b: []const u8, at: u64) Error!u32 {
            return std.mem.readInt(u32, (try part(b, at, 4))[0..4], .big);
        }
    }.of;
    // A CS_SuperBlob with one CS_CodeDirectory (<kern/cs_blobs.h>); one with a certificate has more.
    if (try number(all, 0) != macho.CSMAGIC_EMBEDDED_SIGNATURE) return error.NotAProgram;
    if (try number(all, 8) != 1) return error.Signed;
    const directory = try number(all, 16);
    if (try number(all, directory) != macho.CSMAGIC_CODEDIRECTORY) return error.NotAProgram;
    const hashes, const count, const limit = .{ try number(all, directory + 16), try number(all, directory + 28), try number(all, directory + 32) };
    const kind = try part(all, directory + 36, 4);
    if (kind[0] != Sha256.digest_length or kind[1] != macho.CS_HASHTYPE_SHA256 or limit > command.dataoff) return error.Unexpected;
    const size = @as(u64, 1) << @intCast(kind[3] & 31);
    if (count != (@as(u64, limit) + size - 1) / size) return error.NotAProgram;
    _ = try part(all, directory + hashes, @as(u64, count) * Sha256.digest_length);
    for (0..count) |i| {
        const from = i * size;
        Sha256.hash(bytes[from..@min(from + size, limit)], bytes[command.dataoff + directory + hashes + i * Sha256.digest_length ..][0..Sha256.digest_length], .{});
    }
}

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 3) {
        std.debug.print("usage: pointer_chains <the linked program> <the finished one>\n", .{});
        return 2;
    }
    const cwd = std.Io.Dir.cwd();
    const bytes = try cwd.readFileAlloc(io, args[1], arena, .unlimited);
    _ = convert(arena, bytes) catch |err| {
        std.debug.print("pointer_chains: {s}: {t}\n", .{ args[1], err });
        return 1;
    };
    try cwd.writeFile(io, .{ .sub_path = args[2], .data = bytes, .flags = .{ .permissions = .executable_file } });
    return 0;
}

const testing = std.testing;

/// A program as Zig's linker leaves it: a page of commands, one of constants, and three of data, of which two are constants as
/// well and the last is written to; then its lists, its exported names and its signature.
const Linked = struct {
    const base = 0x100000000;
    const lists = 5 * page;
    const exports = lists + 0x800;
    const signed = lists + 0x900;
    /// Where the directory has its hashes, and how many pages the file has up to its signature.
    const slots = 88;
    const hashed = 6;
    const total = signed + 20 + slots + hashed * 32;

    // In the third segment: the first pointer, of a function that dyld looked up at its first call, and others by each of
    // the operations; the last eight bytes of two pages are among them.
    const rebases = [_]u8{ macho.REBASE_OPCODE_SET_TYPE_IMM | macho.REBASE_TYPE_POINTER, macho.REBASE_OPCODE_SET_SEGMENT_AND_OFFSET_ULEB | 3, 0 } ++
        [_]u8{ macho.REBASE_OPCODE_DO_REBASE_IMM_TIMES | 2, macho.REBASE_OPCODE_ADD_ADDR_IMM_SCALED | 1, macho.REBASE_OPCODE_DO_REBASE_ULEB_TIMES, 1 } ++
        [_]u8{ macho.REBASE_OPCODE_ADD_ADDR_ULEB, 0x80, 0x02, macho.REBASE_OPCODE_DO_REBASE_ADD_ADDR_ULEB, 0xd0, 0x7d } ++
        [_]u8{ macho.REBASE_OPCODE_DO_REBASE_ULEB_TIMES_SKIPPING_ULEB, 2, 0xf8, 0x7f, macho.REBASE_OPCODE_SET_SEGMENT_AND_OFFSET_ULEB | 3, 0x90, 0x80, 0x02 } ++
        [_]u8{ macho.REBASE_OPCODE_DO_REBASE_IMM_TIMES | 1, macho.REBASE_OPCODE_DONE };
    const rebased = [_]u64{ 0, 8, 0x18, 0x120, 0x3ff8, 0x7ff8, 0x8010 };
    const binds = [_]u8{ macho.BIND_OPCODE_SET_DYLIB_ORDINAL_IMM | 1, macho.BIND_OPCODE_SET_SYMBOL_TRAILING_FLAGS_IMM } ++ "_malloc\x00".* ++
        [_]u8{ macho.BIND_OPCODE_SET_TYPE_IMM | macho.BIND_TYPE_POINTER, macho.BIND_OPCODE_SET_SEGMENT_AND_OFFSET_ULEB | 2, 0, macho.BIND_OPCODE_DO_BIND_ADD_ADDR_IMM_SCALED | 1 } ++
        [_]u8{ macho.BIND_OPCODE_SET_DYLIB_SPECIAL_IMM | 0xe, macho.BIND_OPCODE_SET_SYMBOL_TRAILING_FLAGS_IMM | macho.BIND_SYMBOL_FLAGS_WEAK_IMPORT } ++ "_maybe\x00".* ++
        [_]u8{ macho.BIND_OPCODE_SET_ADDEND_SLEB, 0x10, macho.BIND_OPCODE_DO_BIND, macho.BIND_OPCODE_DONE };
    const lazy = [_]u8{ macho.BIND_OPCODE_SET_SEGMENT_AND_OFFSET_ULEB | 3, 0, macho.BIND_OPCODE_SET_DYLIB_ORDINAL_ULEB, 2, macho.BIND_OPCODE_SET_SYMBOL_TRAILING_FLAGS_IMM } ++
        "_free\x00".* ++ [_]u8{ macho.BIND_OPCODE_DO_BIND, macho.BIND_OPCODE_DONE, macho.BIND_OPCODE_DONE };
    /// Every pointer once the program runs, by address.
    const expected =
        \\100004000 _malloc of 1
        \\100004010 _maybe of -2, weak, and 16
        \\100008000 _free of 2
        \\100008008 200
        \\100008018 300
        \\100008120 400
        \\10000bff8 500
        \\10000fff8 600
        \\100010010 7f00000000000700
        \\
    ;

    fn make(arena: Allocator) ![]u8 {
        const bytes = try arena.alloc(u8, total);
        @memset(bytes, 0);
        var commands: std.ArrayList(u8) = .empty;
        const Section = struct { []const u8, u64, u64, u32 };
        for ([_]struct { []const u8, u64, u64, u64, []const Section }{
            .{ "__PAGEZERO", 0, base, 0, &.{} },
            .{ "__TEXT", base, page, 0, &.{} },
            .{ "__DATA_CONST", base + page, 0x20, page, &.{.{ "__got", 0, 0x20, macho.S_NON_LAZY_SYMBOL_POINTERS }} },
            .{ "__DATA", base + 2 * page, 3 * page, 2 * page, &.{ .{ "__la_symbol_ptr", 0, 8, macho.S_LAZY_SYMBOL_POINTERS }, .{ "__const", 8, 2 * page - 8, macho.S_REGULAR }, .{ "__data", 2 * page, page, macho.S_REGULAR } } },
            .{ "__LINKEDIT", base + 5 * page, total - lists, lists, &.{} },
        }) |one| {
            const name, const address, const size, const offset, const sections = one;
            var segment: macho.segment_command_64 = .{
                .cmdsize = @intCast(@sizeOf(macho.segment_command_64) + sections.len * @sizeOf(macho.section_64)),
                .segname = @splat(0),
                .vmaddr = address,
                .vmsize = size,
                .fileoff = offset,
                .filesize = if (address == 0) 0 else size,
                .nsects = @intCast(sections.len),
            };
            @memcpy(segment.segname[0..name.len], name);
            try commands.appendSlice(arena, std.mem.asBytes(&segment));
            for (sections) |its| {
                var section: macho.section_64 = .{ .sectname = @splat(0), .segname = segment.segname, .addr = address + its[1], .size = its[2], .offset = @intCast(offset + its[1]), .flags = its[3] };
                @memcpy(section.sectname[0..its[0].len], its[0]);
                try commands.appendSlice(arena, std.mem.asBytes(&section));
            }
        }
        const info: macho.dyld_info_command = .{
            .rebase_off = lists,
            .rebase_size = rebases.len,
            .bind_off = lists + 0x100,
            .bind_size = binds.len,
            .lazy_bind_off = lists + 0x200,
            .lazy_bind_size = lazy.len,
            .export_off = exports,
            .export_size = 8,
        };
        const uuid: macho.uuid_command = .{ .uuid = @splat(7) };
        const signature: macho.linkedit_data_command = .{ .cmd = .CODE_SIGNATURE, .dataoff = signed, .datasize = total - signed };
        try commands.appendSlice(arena, std.mem.asBytes(&info));
        try commands.appendSlice(arena, std.mem.asBytes(&uuid));
        try commands.appendSlice(arena, std.mem.asBytes(&signature));
        const header: macho.mach_header_64 = .{ .cputype = macho.CPU_TYPE_ARM64, .filetype = macho.MH_EXECUTE, .ncmds = 8, .sizeofcmds = @intCast(commands.items.len) };
        for ([_]struct { usize, []const u8 }{
            .{ 0, std.mem.asBytes(&header) }, .{ @sizeOf(macho.mach_header_64), commands.items }, .{ lists, &rebases }, .{ lists + 0x100, &binds }, .{ lists + 0x200, &lazy }, .{ exports, "exported" },
        }) |list| @memcpy(bytes[list[0]..][0..list[1].len], list[1]);
        for (rebased, 1..) |offset, i| std.mem.writeInt(u64, bytes[2 * page + offset ..][0..8], base + i * 0x100, .little);
        // One that has a mark in its first byte.
        bytes[4 * page + 0x10 + 7] = 0x7f;
        // A blob with one directory of the hashes of pages of 16 KB.
        for ([_]u32{ macho.CSMAGIC_EMBEDDED_SIGNATURE, total - signed, 1, 0, 20, macho.CSMAGIC_CODEDIRECTORY, total - signed - 20, 0x20400, 2, slots, 0, 0, hashed, signed }, 0..) |number, i| {
            std.mem.writeInt(u32, bytes[signed + 4 * i ..][0..4], number, .big);
        }
        bytes[signed + 20 + 36 ..][0..4].* = .{ 32, macho.CS_HASHTYPE_SHA256, 0, 14 };
        return bytes;
    }

    /// What dyld makes of a program's chains: a line for each pointer, as `expected` has them.
    fn follow(arena: Allocator, bytes: []const u8) ![]const u8 {
        var out: std.Io.Writer.Allocating = .init(arena);
        var segments: std.ArrayList(macho.segment_command_64) = .empty;
        var chains: []const u8 = &.{};
        var at: u64 = @sizeOf(macho.mach_header_64);
        for (0..(try read(macho.mach_header_64, bytes, 0)).ncmds) |_| {
            const command = try read(macho.load_command, bytes, at);
            if (command.cmd == .SEGMENT_64) try segments.append(arena, try read(macho.segment_command_64, bytes, at));
            if (command.cmd == .DYLD_CHAINED_FIXUPS) {
                const its = try read(macho.linkedit_data_command, bytes, at);
                chains = try part(bytes, its.dataoff, its.datasize);
            }
            at += command.cmdsize;
        }
        const starts, const imports, const names = .{ try int(u32, chains, 4), try int(u32, chains, 8), try int(u32, chains, 12) };
        try testing.expectEqual(segments.items.len, try int(u32, chains, starts));
        for (segments.items, 0..) |segment, i| {
            const own = try int(u32, chains, starts + 4 + 4 * i);
            if (own == 0) continue;
            const from = starts + own;
            try testing.expectEqual(segment.vmaddr - base, try int(u64, chains, from + 8));
            for (0..try int(u16, chains, from + 20)) |k| {
                var in_page: u64 = try int(u16, chains, from + 22 + 2 * k);
                if (in_page == no_start) continue;
                while (true) {
                    try testing.expect(in_page <= page - 8);
                    const word = try int(u64, bytes, segment.fileoff + k * page + in_page);
                    try out.writer.print("{x} ", .{segment.vmaddr + k * page + in_page});
                    if (word >> 63 == 1) {
                        const import = try int(u32, chains, imports + 4 * (word & 0xffffff));
                        try out.writer.print("{s} of {d}{s}", .{ std.mem.sliceTo(chains[names + (import >> 9) ..], 0), @as(i8, @bitCast(@as(u8, @truncate(import)))), if (import >> 8 & 1 == 1) ", weak" else "" });
                        if (word >> 24 & 0xff != 0) try out.writer.print(", and {d}", .{word >> 24 & 0xff});
                    } else try out.writer.print("{x}", .{(word & 0xfffffffff) | (word >> 36 & 0xff) << 56});
                    try out.writer.writeByte('\n');
                    const next = (word >> 51 & 0xfff) * 4;
                    if (next == 0) break;
                    in_page += next;
                }
            }
        }
        return out.written();
    }
};

test "each pointer of a linked program is in its page's chain, and leads where it led" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const bytes = try Linked.make(arena);
    const report = try convert(arena, bytes);
    try testing.expectEqualStrings(Linked.expected, try Linked.follow(arena, bytes));
    try testing.expectEqual(Report{ .rebases = 6, .binds = 3, .constants = 2 * page }, report);
    // The names that it exports are where they were.
    try testing.expectEqualStrings("exported", bytes[Linked.exports..][0..8]);
    // It has no list of the old kind any more.
    try testing.expectError(error.NoList, convert(arena, bytes));
}

test "the constants are where nobody writes to, and what is written to begins a page behind them" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const bytes = try Linked.make(arena);
    _ = try convert(arena, bytes);
    var out: std.Io.Writer.Allocating = .init(arena);
    var at: u64 = @sizeOf(macho.mach_header_64);
    for (0..9) |_| {
        const command = try read(macho.load_command, bytes, at);
        if (command.cmd == .SEGMENT_64) {
            const segment = try read(macho.segment_command_64, bytes, at);
            try out.writer.print("{s} {x} {x} from {x}:", .{ segment.segName(), segment.vmaddr, segment.vmsize, segment.fileoff });
            for (0..segment.nsects) |i| {
                const section = try read(macho.section_64, bytes, at + @sizeOf(macho.segment_command_64) + i * @sizeOf(macho.section_64));
                try testing.expectEqualStrings(segment.segName(), section.segName());
                try out.writer.print(" {s} {x}", .{ section.sectName(), section.addr });
            }
        } else try out.writer.print("{t}", .{command.cmd});
        try out.writer.writeByte('\n');
        at += command.cmdsize;
    }
    try testing.expectEqualStrings(
        \\__PAGEZERO 0 100000000 from 0:
        \\__TEXT 100000000 4000 from 0:
        \\__DATA_CONST 100004000 c000 from 4000: __got 100004000 __la_symbol_ptr 100008000 __const 100008008
        \\__DATA 100010000 4000 from 10000: __data 100010000
        \\__LINKEDIT 100014000 a2c from 14000:
        \\DYLD_CHAINED_FIXUPS
        \\DYLD_EXPORTS_TRIE
        \\UUID
        \\CODE_SIGNATURE
        \\
    , out.written());
}

test "the signature has the hashes of the pages as they are now, and one with a name is not touched" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const bytes = try Linked.make(arena);
    _ = try convert(arena, bytes);
    for (0..Linked.hashed) |i| {
        var hash: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes[i * page .. @min((i + 1) * page, Linked.signed)], &hash, .{});
        try testing.expectEqualSlices(u8, &hash, bytes[Linked.signed + 20 + Linked.slots + 32 * i ..][0..32]);
    }
    const named = try Linked.make(arena);
    std.mem.writeInt(u32, named[Linked.signed + 8 ..][0..4], 2, .big);
    try testing.expectError(error.Signed, convert(arena, named));
}

test "what is no program, or ends too soon, is an error" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const bytes = try Linked.make(arena);
    try testing.expectError(error.NotAProgram, convert(arena, bytes[0..20]));
    try testing.expectError(error.NotAProgram, convert(arena, bytes[0 .. 3 * page]));
    bytes[0] = 0;
    try testing.expectError(error.NotAProgram, convert(arena, bytes));
}
