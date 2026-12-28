//! The build of dav1d, kit/image_codecs' AV1 decoder (GitHub #171), from its
//! pinned release: its C, and its vector code, which is assembly. For arm64 that
//! is `.S`, which clang assembles; for x86-64 it is NASM's, so NASM is built for
//! the machine that builds, from its own pinned release, and nothing is asked of
//! the host. NASM is in no program that is shipped.
//!
//! What stands in place of dav1d's meson.build: the sources and the settings are
//! Chromium's (third_party/dav1d/BUILD.gn, dav1d_generated.gni and config/, at
//! 160.0.8195.19), but for its logger, which is not built, and its memory,
//! which is the decode's (codec_memory.h).
const std = @import("std");
const kit_build = @import("../kit_build.zig");

pub fn build(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, sanitize_c: ?std.zig.SanitizeC, units: *std.Build.Step.Run, prepare: ?kit_build.PrepareC) ?*std.Build.Step.Compile {
    const upstream = b.lazyDependency("dav1d", .{}) orelse return null;
    const arch = target.result.cpu.arch;
    const x86 = arch == .x86_64;
    const arm = arch == .aarch64;
    const nasm = if (x86) (buildNasm(b) orelse return null) else null;
    const config = b.addWriteFiles();
    _ = config.add("config.h", configHeader(b, target.result));
    _ = config.add("vcs_version.h", "#define DAV1D_VERSION \"1.5.5\"\n");

    // One library for what is compiled once, and one for each width of a sample:
    // the same files, with another setting.
    var flags: std.ArrayList([]const u8) = .empty;
    flags.appendSlice(b.allocator, &.{ "-std=c99", "-D_GNU_SOURCE", "-D_DARWIN_C_SOURCE", "-DDAV1D_API=", "-DCONFIG_LOG=0", "-fvisibility=hidden", "-fomit-frame-pointer", "-ffast-math" }) catch @panic("OOM");
    if (optimize != .debug) flags.append(b.allocator, "-DNDEBUG") catch @panic("OOM");
    var whole: ?*std.Build.Step.Compile = null;
    for ([_]struct { []const u8, []const []const u8, ?[]const u8 }{
        .{ "dav1d", &sources, null },
        .{ "dav1d_8", &template_sources, "-DBITDEPTH=8" },
        .{ "dav1d_16", &template_sources, "-DBITDEPTH=16" },
    }) |part| {
        const lib = b.addLibrary(.{ .name = part[0], .linkage = .static, .root_module = b.createModule(.{
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .sanitize_c = sanitize_c,
        }) });
        const module = lib.root_module;
        for ([_]std.Build.LazyPath{ config.getDirectory(), upstream.path(""), upstream.path("include"), upstream.path("include/dav1d"), upstream.path("src"), b.path("src/platform/kit/image_codecs") }) |path| module.addIncludePath(path);
        module.addCSourceFiles(.{
            .root = upstream.path("src"),
            .files = part[1],
            .flags = if (part[2]) |depth| std.mem.concat(b.allocator, []const u8, &.{ flags.items, &.{depth} }) catch @panic("OOM") else flags.items,
        });
        // On macOS cpu.c reads a header of the system that has an ALIGN of its own. On
        // x86-64 mc_tmpl.c and ipred_tmpl.c have a decl_fn each.
        kit_build.inUnits(lib, units, &.{ "cpu.c", "mc_tmpl.c" });
        if (whole) |first| first.root_module.linkLibrary(lib) else {
            whole = lib;
            if (x86) module.addCSourceFiles(.{ .root = upstream.path("src"), .files = &.{"x86/cpu.c"}, .flags = flags.items });
            if (arm) {
                module.addCSourceFiles(.{ .root = upstream.path("src"), .files = &.{"arm/cpu.c"}, .flags = flags.items });
                module.addCSourceFiles(.{ .root = upstream.path("src/arm/64"), .files = &arm_sources, .flags = &.{} });
            }
        }
        if (prepare) |p| p.module(module);
    }
    const lib = whole.?;
    if (nasm) |assembler| {
        const settings = b.addWriteFiles();
        const macho = target.result.os.tag.isDarwin();
        const config_asm = settings.add("config.asm", b.fmt(
            \\%define ARCH_X86_32 0
            \\%define ARCH_X86_64 1
            \\%define FORCE_VEX_ENCODING 0
            \\%define PIC 1
            \\%define STACK_ALIGNMENT 16
            \\%define private_prefix dav1d
            \\{s}
        , .{if (macho) "%define PREFIX 1\n" else ""}));
        for (x86_sources) |name| {
            const run = b.addRunArtifact(assembler);
            run.addArgs(&.{ "-f", if (macho) "macho64" else "elf64" });
            // Each file includes config.asm and x86inc.asm by their names, from
            // directories that end in a slash.
            run.addPrefixedDirectoryArg("-I", config_asm.dirname());
            run.addPrefixedDirectoryArg("-I", upstream.path("src"));
            run.addArg("-o");
            lib.root_module.addObjectFile(run.addOutputFileArg(b.fmt("{s}.o", .{name})));
            run.addFileArg(upstream.path(b.fmt("src/x86/{s}.asm", .{name})));
        }
    }
    lib.installHeadersDirectory(upstream.path("include/dav1d"), "dav1d", .{});
    return lib;
}

/// NASM as a program of the machine that builds, as its Makefile lists it; what
/// its configure step asks is answered for any C library (config/unknown.h,
/// config/unconfig.h), but for the few that decide what its headers declare.
fn buildNasm(b: *std.Build) ?*std.Build.Step.Compile {
    const upstream = b.lazyDependency("nasm", .{}) orelse return null;
    const program = b.addExecutable(.{
        .name = "nasm",
        .root_module = b.createModule(.{
            .target = b.graph.host,
            // Its macros take ten times as many instructions as its own compile: 525 billion for
            // the 47 files (GitHub #1453).
            .optimize = .fast,
            .link_libc = true,
            // A tool's code, not a page's: an assembler reads our own files alone.
            .sanitize_c = .off,
        }),
    });
    for ([_][]const u8{ "", "include", "x86", "asm", "disasm", "output" }) |path| program.root_module.addIncludePath(upstream.path(path));
    program.root_module.addCSourceFiles(.{
        .root = upstream.path(""),
        .files = &nasm_sources,
        .flags = &.{
            "-std=c17",
            "-w",
            // It says when it was built, and Zig takes that for a build that is not
            // the same twice.
            "-Wno-date-time",
            "-Dinline=inline",
            "-Drestrict=restrict",
            "-DHAVE_STDC_INLINE=1",
            "-DHAVE_VARIADIC_MACROS=1",
            "-DHAVE_STDINT_H=1",
            "-DHAVE_INTTYPES_H=1",
            "-DHAVE_UINTPTR_T=1",
            "-DHAVE_STDBOOL_H=1",
            "-DHAVE__BOOL=1",
            "-DHAVE_STDNORETURN_H=1",
            "-DHAVE_SNPRINTF=1",
            "-DHAVE_VSNPRINTF=1",
            "-DHAVE_SYS_TYPES_H=1",
        },
    });
    // What the C library's headers declare, which NASM would else do again.
    const host = b.graph.host.result;
    const declared: []const []const u8 = if (host.isGnuLibC())
        &.{"HAVE_MEMPCPY"}
    else if (host.os.tag.isDarwin())
        &.{ "HAVE_STRLCPY", "HAVE_DECL_STRLCPY", "HAVE_STRNLEN", "HAVE_DECL_STRNLEN" }
    else
        &.{};
    for (declared) |name| program.root_module.addCMacro(name, "1");
    return program;
}

/// config.h, which every file of dav1d includes first: what the target is, and
/// that its memory is the decode's. Memory at a multiple of 64 comes out of
/// malloc, for no function that gives such is said to be there; and no thread is
/// started, so nobody asks dlsym how large its stack has to be.
fn configHeader(b: *std.Build, target: std.Target) []const u8 {
    const x86: u1 = @intFromBool(target.cpu.arch == .x86_64);
    const arm: u1 = @intFromBool(target.cpu.arch == .aarch64);
    const linux: u1 = @intFromBool(target.os.tag == .linux);
    const darwin: u1 = @intFromBool(target.os.tag.isDarwin());
    return b.fmt(
        \\#pragma once
        \\#define ARCH_AARCH64 {[arm]d}
        \\#define ARCH_ARM 0
        \\#define ARCH_LOONGARCH 0
        \\#define ARCH_LOONGARCH32 0
        \\#define ARCH_LOONGARCH64 0
        \\#define ARCH_PPC64LE 0
        \\#define ARCH_RISCV 0
        \\#define ARCH_RV32 0
        \\#define ARCH_RV64 0
        \\#define ARCH_X86 {[x86]d}
        \\#define ARCH_X86_32 0
        \\#define ARCH_X86_64 {[x86]d}
        \\#define CONFIG_16BPC 1
        \\#define CONFIG_8BPC 1
        \\#define CONFIG_ASM_DEBUG 0
        \\#define ENDIANNESS_BIG 0
        \\#define HAVE_ASM {[vectors]d}
        \\#define HAVE_AS_ARCHEXT_DOTPROD_DIRECTIVE {[arm]d}
        \\#define HAVE_AS_ARCHEXT_I8MM_DIRECTIVE {[arm]d}
        \\#define HAVE_AS_ARCHEXT_SVE2_DIRECTIVE {[arm]d}
        \\#define HAVE_AS_ARCHEXT_SVE_DIRECTIVE {[arm]d}
        \\#define HAVE_AS_ARCH_DIRECTIVE {[arm]d}
        \\#define HAVE_AS_FUNC 0
        \\#define HAVE_DOTPROD {[arm]d}
        \\#define HAVE_I8MM {[arm]d}
        \\#define HAVE_SVE {[arm]d}
        \\#define HAVE_SVE2 {[arm]d}
        \\#define HAVE_C11_GENERIC 1
        \\#define HAVE_CLOCK_GETTIME 1
        \\#define HAVE_DLSYM 0
        \\#define HAVE_ELF_AUX_INFO 0
        \\#define HAVE_GETAUXVAL {[linux_arm]d}
        \\#define HAVE_IO_H 0
        \\#define HAVE_ALIGNED_ALLOC 0
        \\#define HAVE_MEMALIGN 0
        \\#define HAVE_POSIX_MEMALIGN 0
        \\#define HAVE_PTHREAD_GETAFFINITY_NP {[linux]d}
        \\#define HAVE_PTHREAD_SETAFFINITY_NP {[linux]d}
        \\#define HAVE_PTHREAD_NP_H 0
        \\#define HAVE_PTHREAD_SETNAME_NP 1
        \\#define HAVE_PTHREAD_SET_NAME_NP 0
        \\#define HAVE_SIGACTION 1
        \\#define HAVE_SYS_TYPES_H 1
        \\#define HAVE_UNISTD_H 1
        \\#define TRIM_DSP_FUNCTIONS 1
        \\#if ARCH_AARCH64
        \\#define AS_ARCH_LEVEL armv{[arm_level]s}
        \\#define PIC 3
        \\#endif
        \\#if {[darwin]d}
        \\#define PREFIX 1
        \\#endif
        \\#ifndef __ASSEMBLER__
        \\#include "codec_memory.h"
        \\#endif
        \\
    , .{ .x86 = x86, .arm = arm, .arm_level = "8.6-a+crc", .vectors = x86 | arm, .linux = linux, .linux_arm = linux & arm, .darwin = darwin });
}

/// Compiled once.
const sources = [_][]const u8{
    "cdf.c",
    "cpu.c",
    "ctx.c",
    "data.c",
    "decode.c",
    "dequant_tables.c",
    "getbits.c",
    "intra_edge.c",
    "itx_1d.c",
    "lf_mask.c",
    "lib.c",
    "log.c",
    "mem.c",
    "msac.c",
    "obu.c",
    "pal.c",
    "picture.c",
    "qm.c",
    "ref.c",
    "refmvs.c",
    "scan.c",
    "tables.c",
    "thread_task.c",
    "warpmv.c",
    "wedge.c",
};

/// Compiled for samples of 8 bits and for those of 16.
const template_sources = [_][]const u8{
    "cdef_apply_tmpl.c",
    "cdef_tmpl.c",
    "fg_apply_tmpl.c",
    "filmgrain_tmpl.c",
    "ipred_prepare_tmpl.c",
    "ipred_tmpl.c",
    "itx_tmpl.c",
    "lf_apply_tmpl.c",
    "loopfilter_tmpl.c",
    "looprestoration_tmpl.c",
    "lr_apply_tmpl.c",
    "mc_tmpl.c",
    "recon_tmpl.c",
};

/// src/arm/64.
const arm_sources = [_][]const u8{
    "cdef.S",
    "cdef16.S",
    "filmgrain.S",
    "filmgrain16.S",
    "ipred.S",
    "ipred16.S",
    "itx.S",
    "itx16.S",
    "lf_mask.S",
    "loopfilter.S",
    "loopfilter16.S",
    "looprestoration.S",
    "looprestoration16.S",
    "looprestoration_common.S",
    "mc.S",
    "mc16.S",
    "mc16_sve.S",
    "mc_dotprod.S",
    "msac.S",
    "refmvs.S",
};

/// src/x86, `.asm`.
const x86_sources = [_][]const u8{
    "cdef16_avx2",
    "cdef16_avx512",
    "cdef16_sse",
    "cdef_avx2",
    "cdef_avx512",
    "cdef_sse",
    "cpuid",
    "filmgrain16_avx2",
    "filmgrain16_avx512",
    "filmgrain16_sse",
    "filmgrain_avx2",
    "filmgrain_avx512",
    "filmgrain_sse",
    "ipred16_avx2",
    "ipred16_avx512",
    "ipred16_sse",
    "ipred_avx2",
    "ipred_avx512",
    "ipred_sse",
    "itx16_avx2",
    "itx16_avx512",
    "itx16_sse",
    "itx_avx2",
    "itx_avx512",
    "itx_sse",
    "lf_mask",
    "loopfilter16_avx2",
    "loopfilter16_avx512",
    "loopfilter16_sse",
    "loopfilter_avx2",
    "loopfilter_avx512",
    "loopfilter_sse",
    "looprestoration16_avx2",
    "looprestoration16_avx512",
    "looprestoration16_sse",
    "looprestoration_avx2",
    "looprestoration_avx512",
    "looprestoration_sse",
    "mc16_avx2",
    "mc16_avx512",
    "mc16_sse",
    "mc_avx2",
    "mc_avx512",
    "mc_sse",
    "msac",
    "pal",
    "refmvs",
};

/// NASM's program and the library that it is linked with, but for the one file
/// that its disassembler has in place of the program's.
const nasm_sources = [_][]const u8{
    "asm/nasm.c",
    "stdlib/snprintf.c",
    "stdlib/vsnprintf.c",
    "stdlib/strlcpy.c",
    "stdlib/strnlen.c",
    "stdlib/strrchrnul.c",
    "nasmlib/ver.c",
    "nasmlib/alloc.c",
    "nasmlib/asprintf.c",
    "nasmlib/crc32.c",
    "nasmlib/crc64.c",
    "nasmlib/md5c.c",
    "nasmlib/string.c",
    "nasmlib/nctype.c",
    "nasmlib/file.c",
    "nasmlib/mmap.c",
    "nasmlib/ilog2.c",
    "nasmlib/realpath.c",
    "nasmlib/path.c",
    "nasmlib/filename.c",
    "nasmlib/rlimit.c",
    "nasmlib/readnum.c",
    "nasmlib/numstr.c",
    "nasmlib/zerobuf.c",
    "nasmlib/bsi.c",
    "nasmlib/rbtree.c",
    "nasmlib/hashtbl.c",
    "nasmlib/raa.c",
    "nasmlib/saa.c",
    "nasmlib/strlist.c",
    "nasmlib/perfhash.c",
    "nasmlib/badenum.c",
    "common/common.c",
    "x86/insnsa.c",
    "x86/insnsb.c",
    "x86/insnsd.c",
    "x86/insnsn.c",
    "x86/regs.c",
    "x86/regvals.c",
    "x86/regflags.c",
    "x86/regdis.c",
    "x86/disp8.c",
    "x86/iflag.c",
    "asm/error.c",
    "asm/floats.c",
    "asm/directiv.c",
    "asm/directbl.c",
    "asm/pragma.c",
    "asm/assemble.c",
    "asm/labels.c",
    "asm/parser.c",
    "asm/preproc.c",
    "asm/quote.c",
    "asm/pptok.c",
    "asm/listing.c",
    "asm/eval.c",
    "asm/exprlib.c",
    "asm/exprdump.c",
    "asm/stdscan.c",
    "asm/strfunc.c",
    "asm/tokhash.c",
    "asm/segalloc.c",
    "asm/rdstrnum.c",
    "asm/srcfile.c",
    "asm/warnings.c",
    "macros/macros.c",
    "output/outform.c",
    "output/outlib.c",
    "output/legacy.c",
    "output/nulldbg.c",
    "output/nullout.c",
    "output/outbin.c",
    "output/outaout.c",
    "output/outcoff.c",
    "output/outelf.c",
    "output/outobj.c",
    "output/outas86.c",
    "output/outdbg.c",
    "output/outieee.c",
    "output/outmacho.c",
    "output/codeview.c",
    "disasm/disasm.c",
    "disasm/sync.c",
};
