//! The JPEG's kernels (jpeg_kernels.zig) once more, for x86-64 processors with
//! AVX2: an object of its own, compiled for those (image_codecs_build.zig), of
//! which jpeg_vectors.c calls nothing where the processor has none.
//!
//! Its checks are the ones that Crane's code has everywhere. One that fails
//! ends the process in a trap, as the checks of the C beside it do: the words
//! and the trace would be a second copy of the code that says them.

const std = @import("std");

pub const panic = std.debug.no_panic;

comptime {
    @import("jpeg_kernels.zig").exportAs("_avx2");
}
