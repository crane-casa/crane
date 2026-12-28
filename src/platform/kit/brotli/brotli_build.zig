//! The build side of kit/brotli (src/platform/kit/kit_build.zig): the encoder
//! and the dictionary of Google's pinned Brotli, and its decoder for the test
//! that holds Crane's own to it.
const std = @import("std");
const kit_build = @import("../kit_build.zig");

/// The words that name this part's libraries (kit_build.lint_words).
pub const words = [_][]const u8{"brotli"};

/// Google's pinned RFC 7932 implementation, following upstream CMake's
/// library source sets, for the requested target: what programs have of it.
/// `common` has the dictionary.
pub const BrotliLibraries = struct { common: *std.Build.Step.Compile, encoder: *std.Build.Step.Compile };
pub fn buildBrotli(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, sanitize_c: ?std.zig.SanitizeC, prepare: ?kit_build.PrepareC) ?BrotliLibraries {
    const upstream = b.lazyDependency("brotli", .{}) orelse return null;
    const common = library(b, upstream, "brotlicommon", &brotli_common_sources, target, optimize, sanitize_c, prepare);
    const encoder = library(b, upstream, "brotlienc", &brotli_enc_sources, target, optimize, sanitize_c, prepare);
    // The upstream default calls exit() on OOM; embedders must unwind instead.
    encoder.root_module.addCMacro("BROTLI_ENCODER_CLEANUP_ON_OOM", "1");
    encoder.root_module.linkLibrary(common);
    return .{ .common = common, .encoder = encoder };
}

/// Google's decoder, for compare_test.zig alone: Crane's own is what every
/// program has. In the mode of `libraries`, and with their sanitizer.
pub fn buildDecoder(b: *std.Build, target: std.Build.ResolvedTarget, libraries: BrotliLibraries, prepare: ?kit_build.PrepareC) ?*std.Build.Step.Compile {
    const upstream = b.lazyDependency("brotli", .{}) orelse return null;
    const common = libraries.common.root_module;
    const decoder = library(b, upstream, "brotlidec", &brotli_dec_sources, target, common.optimize.?, common.sanitize_c, prepare);
    decoder.root_module.linkLibrary(libraries.common);
    return decoder;
}

fn library(b: *std.Build, upstream: *std.Build.Dependency, name: []const u8, sources: []const []const u8, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, sanitize_c: ?std.zig.SanitizeC, prepare: ?kit_build.PrepareC) *std.Build.Step.Compile {
    const lib = b.addLibrary(.{
        .name = name,
        .linkage = .static,
        .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true }),
    });
    if (sanitize_c) |sanitizer| lib.root_module.sanitize_c = sanitizer;
    lib.root_module.addIncludePath(upstream.path("c/include"));
    lib.root_module.addCSourceFiles(.{ .root = upstream.path("c"), .files = sources, .flags = &.{"-std=c99"} });
    lib.installHeadersDirectory(upstream.path("c/include/brotli"), "brotli", .{});
    if (prepare) |p| p.module(lib.root_module);
    return lib;
}

const brotli_common_sources = [_][]const u8{
    "common/constants.c",
    "common/context.c",
    "common/dictionary.c",
    "common/platform.c",
    "common/shared_dictionary.c",
    "common/transform.c",
};

const brotli_dec_sources = [_][]const u8{
    "dec/bit_reader.c",
    "dec/decode.c",
    "dec/huffman.c",
    "dec/prefix.c",
    "dec/state.c",
    "dec/static_init.c",
};

const brotli_enc_sources = [_][]const u8{
    "enc/backward_references.c",
    "enc/backward_references_hq.c",
    "enc/bit_cost.c",
    "enc/block_splitter.c",
    "enc/brotli_bit_stream.c",
    "enc/cluster.c",
    "enc/command.c",
    "enc/compound_dictionary.c",
    "enc/compress_fragment.c",
    "enc/compress_fragment_two_pass.c",
    "enc/dictionary_hash.c",
    "enc/encode.c",
    "enc/encoder_dict.c",
    "enc/entropy_encode.c",
    "enc/fast_log.c",
    "enc/histogram.c",
    "enc/literal_cost.c",
    "enc/memory.c",
    "enc/metablock.c",
    "enc/static_dict.c",
    "enc/static_dict_lut.c",
    "enc/static_init.c",
    "enc/utf8_util.c",
};
