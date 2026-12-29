//! The build side of kit/image_codecs (src/platform/kit/kit_build.zig): the
//! testing image codecs - libjpeg-turbo, libwebp, dav1d (av1_build.zig), Expat
//! and NanoSVG under the kit's own jpeg.c, webp.c, av1.c and svg.c - built from
//! their pinned sources. Moved whole from the root build.zig (build migration
//! batch P2).
const std = @import("std");
const kit_build = @import("../kit_build.zig");
const av1_build = @import("av1_build.zig");

/// The words that name this part's libraries (kit_build.lint_words).
pub const words = [_][]const u8{ "jpeg", "webp", "dav1d", "nasm", "expat", "nanosvg" };

/// The testing image decoders. Unmodified pinned sources; no tools, test
/// corpus, system JPEG/XML dependency, or build-time interpreter. JPEG has no
/// assembler: its vector code is Zig (jpeg_kernels.zig, through
/// jpeg_vectors.c), on every target, iOS too. What the processor has is asked
/// for each picture, and no global keeps it.
pub fn buildImageCodecs(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, sanitize_c: ?std.zig.SanitizeC, units: *std.Build.Step.Run, prepare: ?kit_build.PrepareC) ?*std.Build.Step.Compile {
    const jpeg = b.lazyDependency("jpeg", .{}) orelse return null;
    const nanosvg = b.lazyDependency("nanosvg", .{}) orelse return null;
    const expat = b.lazyDependency("expat", .{}) orelse return null;
    const webp = buildWebp(b, target, optimize, sanitize_c, units, prepare) orelse return null;
    const av1 = av1_build.build(b, target, optimize, sanitize_c, units, prepare) orelse return null;
    const headers = b.addWriteFiles();
    _ = headers.add("jconfig.h",
        \\#define JPEG_LIB_VERSION 62
        \\#define LIBJPEG_TURBO_VERSION 3.1.3
        \\#define LIBJPEG_TURBO_VERSION_NUMBER 3001003
        \\#define MEM_SRCDST_SUPPORTED 1
        \\#ifndef BITS_IN_JSAMPLE
        \\#define BITS_IN_JSAMPLE 8
        \\#endif
        \\#define C_ARITH_CODING_SUPPORTED 1
        \\#define D_ARITH_CODING_SUPPORTED 1
        \\
    );
    _ = headers.add("jconfigint.h", b.fmt(
        \\#define BUILD "crane-3.1.3"
        \\#define HIDDEN __attribute__((visibility("hidden")))
        \\#define INLINE inline __attribute__((always_inline))
        \\#define THREAD_LOCAL _Thread_local
        \\#define PACKAGE_NAME "libjpeg-turbo"
        \\#define VERSION "3.1.3"
        \\#define SIZEOF_SIZE_T {d}
        \\#define HAVE_BUILTIN_CTZL 1
        \\#define FALLTHROUGH __attribute__((fallthrough));
        \\#ifndef BITS_IN_JSAMPLE
        \\#define BITS_IN_JSAMPLE 8
        \\#endif
        \\#undef C_ARITH_CODING_SUPPORTED
        \\#undef D_ARITH_CODING_SUPPORTED
        \\#if BITS_IN_JSAMPLE == 8
        \\#define C_ARITH_CODING_SUPPORTED 1
        \\#define D_ARITH_CODING_SUPPORTED 1
        \\#endif
        \\
    , .{target.result.ptrBitWidth() / 8}));
    const jpeg_version = b.addConfigHeader(.{ .style = .{ .cmake = jpeg.path("src/jversion.h.in") }, .include_path = "jversion.h" }, .{ .COPYRIGHT_YEAR = "1991-2025" });
    const jpeg_lib = b.addLibrary(.{ .name = "jpeg", .linkage = .static, .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true, .sanitize_c = sanitize_c }) });
    jpeg_lib.root_module.addIncludePath(headers.getDirectory());
    jpeg_lib.root_module.addIncludePath(jpeg.path("src"));
    jpeg_lib.root_module.addConfigHeader(jpeg_version);
    // jinclude.h's PUTENV_S calls setenv(), which glibc declares under
    // -std=c11 only with a feature-test macro (setenv is POSIX, not ISO C).
    // libjpeg-turbo's CMake build compiles with the compiler's default GNU
    // dialect, which implies _DEFAULT_SOURCE; ask for it explicitly here.
    // Apple's libc declares setenv unconditionally.
    if (target.result.os.tag == .linux) jpeg_lib.root_module.addCMacro("_DEFAULT_SOURCE", "1");
    jpeg_lib.root_module.addCSourceFiles(.{ .root = jpeg.path("src"), .files = &jpeg_sources, .flags = &.{"-std=c11"} });
    jpeg_lib.root_module.addCSourceFiles(.{ .root = jpeg.path("src"), .files = &jpeg_vector_sources, .flags = &.{ "-std=c11", "-DWITH_SIMD=1" } });

    const xml_headers = b.addWriteFiles();
    _ = xml_headers.add("expat_config.h", b.fmt(
        \\#define BYTEORDER {d}
        \\#define XML_CONTEXT_BYTES 1024
        \\#define XML_GE 1
        \\#define XML_NS 1
        \\#define HAVE_STDINT_H 1
        \\#define HAVE_STDLIB_H 1
        \\#define HAVE_STRING_H 1
        \\#define HAVE_UNISTD_H 1
        \\#define HAVE_SYS_TYPES_H 1
        \\#define HAVE_FCNTL_H 1
        \\#define HAVE_{s} 1
        \\
    , .{ if (target.result.cpu.arch.endian() == .little) @as(u16, 1234) else 4321, if (target.result.os.tag == .linux) "GETRANDOM" else "ARC4RANDOM_BUF" }));
    const xml_lib = b.addLibrary(.{ .name = "expat", .linkage = .static, .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true, .sanitize_c = sanitize_c }) });
    xml_lib.root_module.addIncludePath(xml_headers.getDirectory());
    xml_lib.root_module.addIncludePath(expat.path("expat/lib"));
    xml_lib.root_module.addCMacro("XML_STATIC", "1");
    // The last flag: "there are multiple known strict aliasing violations within
    // libexpat [...]. These and potentially other cases run the risk of
    // miscompilation(!) with `-O2/-O3/Os` without explicit `-fno-strict-aliasing`", which
    // "is recommended to everyone embedding libexpat" (its Changes for 2.11.0, of code
    // that the pinned version has too; GitHub #1576).
    xml_lib.root_module.addCSourceFiles(.{ .root = expat.path("expat/lib"), .files = &.{ "xcs.c", "xmlparse.c", "xmlrole.c", "xmltok.c", if (target.result.os.tag == .linux) "random_getrandom.c" else "random_arc4random_buf.c" }, .flags = &.{ "-std=c11", "-fno-strict-aliasing" } });

    const lib = b.addLibrary(.{ .name = "crane_image_codecs", .linkage = .static, .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true, .sanitize_c = sanitize_c }) });
    lib.root_module.addIncludePath(headers.getDirectory());
    lib.root_module.addIncludePath(jpeg.path("src"));
    lib.root_module.addIncludePath(expat.path("expat/lib"));
    lib.root_module.addIncludePath(nanosvg.path("src"));
    lib.root_module.addCMacro("XML_STATIC", "1");
    lib.root_module.addCSourceFiles(.{ .root = b.path("src/platform/kit/image_codecs"), .files = &.{ "jpeg.c", "jpeg_encode.c", "jpeg_vectors.c", "svg.c", "webp.c", "webp_encode.c", "av1.c" }, .flags = &.{"-std=c11"} });
    // The JPEG's vector code once more for the processors that have more of it
    // (jpeg_kernels_avx2.zig): compiled as Crane's own is, with every check. As
    // an object of its own it has to say two things that a program under the
    // thread checker needs of it. It may lie anywhere in memory (`pic`): the rest
    // of this archive links the C library, for which Zig makes all code so. And
    // LLVM makes it in Debug as well (`use_llvm`): the table of addresses that
    // Zig's own code generator writes for an object has empty entries, for each of
    // which the checker's symbolizer puts a warning on stderr, where the step that
    // makes the startup snapshot allows nothing.
    if (target.result.cpu.arch == .x86_64) {
        var query = target.query;
        query.cpu_features_add.addFeature(@backingInt(std.Target.x86.Feature.avx2));
        lib.root_module.addObject(b.addObject(.{ .name = "jpeg_kernels_avx2", .use_llvm = true, .root_module = b.createModule(.{
            .root_source_file = b.path("src/platform/kit/image_codecs/jpeg_kernels_avx2.zig"),
            .target = b.resolveTargetQuery(query),
            .optimize = optimize,
            .pic = true,
        }) }));
    }
    lib.root_module.linkLibrary(webp);
    lib.root_module.linkLibrary(av1);
    lib.root_module.linkLibrary(jpeg_lib);
    lib.root_module.linkLibrary(xml_lib);
    if (target.result.os.tag == .linux) lib.root_module.linkSystemLibrary("m", .{});
    lib.installHeader(b.path("src/platform/kit/image_codecs/image_codecs.h"), "image_codecs.h");
    if (prepare) |p| for ([_]*std.Build.Step.Compile{ jpeg_lib, xml_lib, lib }) |part| p.module(part.root_module);
    return lib;
}

/// Those of libjpeg-turbo's sources whose code WITH_SIMD changes in a decoder
/// of 8-bit samples: what asks for vector code (jpeg_vectors.c), the inverse
/// transforms, whose tables it makes 16 bits wide, and the memory manager,
/// which then aligns to 32 bytes. Upstream sets it for the 8-bit files alone
/// too (jconfigint.h.in), and for its encoder's, which Crane links none of.
const jpeg_vector_sources = [_][]const u8{
    "wrapper/jdcolor-8.c",
    "wrapper/jddctmgr-8.c",
    "wrapper/jdmerge-8.c",
    "wrapper/jdsample-8.c",
    "wrapper/jidctflt-8.c",
    "wrapper/jidctfst-8.c",
    "wrapper/jidctint-8.c",
    "wrapper/jidctred-8.c",
    "jmemmgr.c",
};

// The rest of libjpeg-turbo 3.1.3's CMakeLists.txt JPEG_SOURCES, including all sample precisions.
const jpeg_sources = [_][]const u8{
    "jcapimin.c",
    "wrapper/jcapistd-8.c",
    "wrapper/jcapistd-12.c",
    "wrapper/jcapistd-16.c",
    "wrapper/jccoefct-8.c",
    "wrapper/jccoefct-12.c",
    "wrapper/jccolor-8.c",
    "wrapper/jccolor-12.c",
    "wrapper/jccolor-16.c",
    "wrapper/jcdctmgr-8.c",
    "wrapper/jcdctmgr-12.c",
    "wrapper/jcdiffct-8.c",
    "wrapper/jcdiffct-12.c",
    "wrapper/jcdiffct-16.c",
    "jchuff.c",
    "jcicc.c",
    "jcinit.c",
    "jclhuff.c",
    "wrapper/jclossls-8.c",
    "wrapper/jclossls-12.c",
    "wrapper/jclossls-16.c",
    "wrapper/jcmainct-8.c",
    "wrapper/jcmainct-12.c",
    "wrapper/jcmainct-16.c",
    "jcmarker.c",
    "jcmaster.c",
    "jcomapi.c",
    "jcparam.c",
    "jcphuff.c",
    "wrapper/jcprepct-8.c",
    "wrapper/jcprepct-12.c",
    "wrapper/jcprepct-16.c",
    "wrapper/jcsample-8.c",
    "wrapper/jcsample-12.c",
    "wrapper/jcsample-16.c",
    "jctrans.c",
    "jdapimin.c",
    "wrapper/jdapistd-8.c",
    "wrapper/jdapistd-12.c",
    "wrapper/jdapistd-16.c",
    "jdatadst.c",
    "jdatasrc.c",
    "wrapper/jdcoefct-8.c",
    "wrapper/jdcoefct-12.c",
    "wrapper/jdcolor-12.c",
    "wrapper/jdcolor-16.c",
    "wrapper/jddctmgr-12.c",
    "wrapper/jddiffct-8.c",
    "wrapper/jddiffct-12.c",
    "wrapper/jddiffct-16.c",
    "jdhuff.c",
    "jdicc.c",
    "jdinput.c",
    "jdlhuff.c",
    "wrapper/jdlossls-8.c",
    "wrapper/jdlossls-12.c",
    "wrapper/jdlossls-16.c",
    "wrapper/jdmainct-8.c",
    "wrapper/jdmainct-12.c",
    "wrapper/jdmainct-16.c",
    "jdmarker.c",
    "jdmaster.c",
    "wrapper/jdmerge-12.c",
    "jdphuff.c",
    "wrapper/jdpostct-8.c",
    "wrapper/jdpostct-12.c",
    "wrapper/jdpostct-16.c",
    "wrapper/jdsample-12.c",
    "wrapper/jdsample-16.c",
    "jdtrans.c",
    "jerror.c",
    "jfdctflt.c",
    "wrapper/jfdctfst-8.c",
    "wrapper/jfdctfst-12.c",
    "wrapper/jfdctint-8.c",
    "wrapper/jfdctint-12.c",
    "wrapper/jidctflt-12.c",
    "wrapper/jidctfst-12.c",
    "wrapper/jidctint-12.c",
    "wrapper/jidctred-12.c",
    "jmemnobs.c",
    "jpeg_nbits.c",
    "wrapper/jquant1-8.c",
    "wrapper/jquant1-12.c",
    "wrapper/jquant2-8.c",
    "wrapper/jquant2-12.c",
    "wrapper/jutils-8.c",
    "wrapper/jutils-12.c",
    "wrapper/jutils-16.c",
    "jaricom.c",
    "jcarith.c",
    "jdarith.c",
};

/// libwebp's decoder and demuxer (GitHub #171), as Chrome builds them
/// (third_party/libwebp/BUILD.gn): with a lock around the one choice of vector
/// code that a process makes, and the conversions to orders of colours that
/// nobody asks for left out. Its memory is the decode's (codec_memory.h). Its
/// asserts are for whoever changes it, so an optimized build has none, as every
/// release of it; the checks for undefined behaviour stand in every mode.
fn buildWebp(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, sanitize_c: ?std.zig.SanitizeC, units: *std.Build.Step.Run, prepare: ?kit_build.PrepareC) ?*std.Build.Step.Compile {
    const upstream = b.lazyDependency("webp", .{}) orelse return null;
    const x86 = target.result.cpu.arch == .x86_64;
    const Part = struct { name: []const u8, feature: ?std.Target.x86.Feature = null, files: []const []const u8 };
    // Code for a processor that has more than the target's every one is a
    // library of its own: the build gives a source file its module's features.
    const parts = [_]Part{
        .{ .name = "webp", .files = &webp_sources },
        .{ .name = "webp_sse41", .feature = .sse4_1, .files = &.{ "dsp/alpha_processing_sse41.c", "dsp/dec_sse41.c", "dsp/lossless_sse41.c", "dsp/upsampling_sse41.c", "dsp/yuv_sse41.c", "dsp/enc_sse41.c", "dsp/lossless_enc_sse41.c" } },
        .{ .name = "webp_avx2", .feature = .avx2, .files = &.{ "dsp/lossless_avx2.c", "dsp/lossless_enc_avx2.c", "../sharpyuv/sharpyuv_avx2.c" } },
    };
    var flags: std.ArrayList([]const u8) = .empty;
    flags.appendSlice(b.allocator, &.{ "-std=c99", "-DWEBP_USE_THREAD=1", "-DWEBP_REDUCE_CSP=1" }) catch @panic("OOM");
    if (optimize != .debug) flags.append(b.allocator, "-DNDEBUG") catch @panic("OOM");
    if (x86) flags.appendSlice(b.allocator, &.{ "-DWEBP_HAVE_SSE2=1", "-DWEBP_HAVE_SSE41=1", "-DWEBP_HAVE_AVX2=1" }) catch @panic("OOM");
    var whole: ?*std.Build.Step.Compile = null;
    for (parts) |part| {
        if (part.feature != null and !x86) continue;
        var query = target.query;
        if (part.feature) |feature| query.cpu_features_add.addFeature(@backingInt(feature));
        const lib = b.addLibrary(.{ .name = part.name, .linkage = .static, .root_module = b.createModule(.{
            .target = if (part.feature == null) target else b.resolveTargetQuery(query),
            .optimize = optimize,
            .link_libc = true,
            .sanitize_c = sanitize_c,
        }) });
        lib.root_module.addIncludePath(upstream.path(""));
        // (sharpyuv's sources say `webp/types.h`.)
        lib.root_module.addIncludePath(upstream.path("src"));
        lib.root_module.addCSourceFiles(.{ .root = upstream.path("src"), .files = part.files, .flags = flags.items });
        kit_build.inUnits(lib, units, &webp_alone);
        if (prepare) |p| p.module(lib.root_module);
        if (whole) |first| first.root_module.linkLibrary(lib) else whole = lib;
    }
    const lib = whole.?;
    lib.root_module.addCSourceFiles(.{ .root = b.path("src/platform/kit/image_codecs"), .files = &.{"webp_utils.c"}, .flags = flags.items });
    lib.installHeadersDirectory(upstream.path("src/webp"), "webp", .{});
    return lib;
}

/// Those in no unit (kit_build.zig `inUnits`): each of the first three has functions, or a structure, of the same name as a file before it, and what only an encoder has shares names with
/// the decoder's files and with one another.
const webp_alone = [_][]const u8{ "demux/demux.c", "dsp/filters_neon.c", "dsp/filters_sse2.c", "dsp/enc_sse41.c", "dsp/lossless_enc_sse41.c", "dsp/lossless_enc_avx2.c" } ++ webp_encoder;

/// libwebp's src/dec, src/demux, src/dsp (libwebpdspdecode) and src/utils
/// Makefile.am, what a decoder is, and what an encoder has beside that; a file
/// for another processor is empty.
const webp_sources = webp_decoder ++ webp_encoder;

const webp_decoder = [_][]const u8{
    "dec/alpha_dec.c",
    "dec/buffer_dec.c",
    "dec/frame_dec.c",
    "dec/idec_dec.c",
    "dec/io_dec.c",
    "dec/quant_dec.c",
    "dec/tree_dec.c",
    "dec/vp8_dec.c",
    "dec/vp8l_dec.c",
    "dec/webp_dec.c",
    "demux/demux.c",
    "dsp/alpha_processing.c",
    "dsp/alpha_processing_neon.c",
    "dsp/alpha_processing_sse2.c",
    "dsp/cpu.c",
    "dsp/dec.c",
    "dsp/dec_clip_tables.c",
    "dsp/dec_neon.c",
    "dsp/dec_sse2.c",
    "dsp/filters.c",
    "dsp/filters_neon.c",
    "dsp/filters_sse2.c",
    "dsp/lossless.c",
    "dsp/lossless_neon.c",
    "dsp/lossless_sse2.c",
    "dsp/rescaler.c",
    "dsp/rescaler_neon.c",
    "dsp/rescaler_sse2.c",
    "dsp/upsampling.c",
    "dsp/upsampling_neon.c",
    "dsp/upsampling_sse2.c",
    "dsp/yuv.c",
    "dsp/yuv_neon.c",
    "dsp/yuv_sse2.c",
    "utils/bit_reader_utils.c",
    "utils/color_cache_utils.c",
    "utils/filters_utils.c",
    "utils/huffman_utils.c",
    "utils/palette.c",
    "utils/quant_levels_dec_utils.c",
    "utils/random_utils.c",
    "utils/rescaler_utils.c",
    "utils/thread_utils.c",
};

/// src/enc, the rest of src/dsp and sharpyuv.
const webp_encoder = [_][]const u8{
    "../sharpyuv/sharpyuv.c",
    "../sharpyuv/sharpyuv_cpu.c",
    "../sharpyuv/sharpyuv_csp.c",
    "../sharpyuv/sharpyuv_dsp.c",
    "../sharpyuv/sharpyuv_gamma.c",
    "../sharpyuv/sharpyuv_neon.c",
    "../sharpyuv/sharpyuv_sse2.c",
    "dsp/cost.c",
    "dsp/cost_neon.c",
    "dsp/cost_sse2.c",
    "dsp/enc.c",
    "dsp/enc_neon.c",
    "dsp/enc_sse2.c",
    "dsp/lossless_enc.c",
    "dsp/lossless_enc_neon.c",
    "dsp/lossless_enc_sse2.c",
    "dsp/ssim.c",
    "dsp/ssim_sse2.c",
    "enc/alpha_enc.c",
    "enc/analysis_enc.c",
    "enc/backward_references_cost_enc.c",
    "enc/backward_references_enc.c",
    "enc/config_enc.c",
    "enc/cost_enc.c",
    "enc/filter_enc.c",
    "enc/frame_enc.c",
    "enc/histogram_enc.c",
    "enc/iterator_enc.c",
    "enc/near_lossless_enc.c",
    "enc/picture_csp_enc.c",
    "enc/picture_enc.c",
    "enc/picture_psnr_enc.c",
    "enc/picture_rescale_enc.c",
    "enc/picture_tools_enc.c",
    "enc/predictor_enc.c",
    "enc/quant_enc.c",
    "enc/syntax_enc.c",
    "enc/token_enc.c",
    "enc/tree_enc.c",
    "enc/vp8l_enc.c",
    "enc/webp_enc.c",
    "utils/bit_writer_utils.c",
    "utils/huffman_encode_utils.c",
    "utils/quant_levels_utils.c",
};
