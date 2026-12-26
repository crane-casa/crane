/* libjpeg-turbo's interface for vector code (jsimd.h, jsimddct.h), as far as
 * its decoder asks for it: Crane's kernels (jpeg_kernels.zig) where a picture
 * on a page needs one, and "no" for the rest, which the library's portable C
 * then does. The files of the library that ask are compiled with WITH_SIMD
 * (image_codecs_build.zig); its encoder's are not, and are never linked. */
#include <stddef.h>
#include <stdio.h>
#define JPEG_INTERNALS
#include <jpeglib.h>
#define WITH_SIMD 1
#include <jdct.h>
#include <jsimd.h>
#include <jsimddct.h>
#include "jpeg_kernels.h"

#define KERNELS(suffix) \
    void crane_jpeg_transform##suffix(const short *, const short *, unsigned char *const *, unsigned); \
    void crane_jpeg_across##suffix(const unsigned char *, unsigned, unsigned char *); \
    void crane_jpeg_between##suffix(const unsigned char *, const unsigned char *, unsigned, unsigned char *); \
    void crane_jpeg_colors##suffix(const unsigned char *, const unsigned char *, const unsigned char *, unsigned, unsigned char *); \
    void crane_jpeg_grays##suffix(const unsigned char *, unsigned, unsigned char *); \
    static const struct crane_jpeg_kernels kernels##suffix = { crane_jpeg_transform##suffix, crane_jpeg_across##suffix, crane_jpeg_between##suffix, crane_jpeg_colors##suffix, crane_jpeg_grays##suffix };
KERNELS()

#if defined(__x86_64__)
#include <cpuid.h>
KERNELS(_avx2)
/* A program is compiled for the first processors of its kind. The ones since
 * 2013 have registers of 32 bytes, which an operating system has to keep for a
 * thread that it interrupts and says that it does (XGETBV). */
static int has_avx2(void) {
    unsigned a, b, c, d;
    if (!__get_cpuid(1, &a, &b, &c, &d) || !(c & bit_OSXSAVE) || !(c & bit_AVX)) return 0;
    if (!__get_cpuid_count(7, 0, &a, &b, &c, &d) || !(b & bit_AVX2)) return 0;
    __asm__("xgetbv" : "=a"(a), "=d"(d) : "c"(0));
    return (a & 6) == 6;
}
const struct crane_jpeg_kernels *crane_jpeg_kernels(void) { return has_avx2() ? &kernels_avx2 : &kernels; }
#else
const struct crane_jpeg_kernels *crane_jpeg_kernels(void) { return &kernels; }
#endif

static const struct crane_jpeg_kernels *kernels_of(j_decompress_ptr cinfo) {
    return ((const struct crane_jpeg_client *)cinfo->client_data)->kernels;
}

/* The inverse transform of a whole block (JDCT_ISLOW, which jpeg.c asks for).
 * The library asks for a part of one where it makes a smaller picture, and for
 * the two others where the caller chose them; Crane does neither. */
GLOBAL(int) jsimd_can_idct_islow(void) { return 1; }
GLOBAL(void) jsimd_idct_islow(j_decompress_ptr cinfo, jpeg_component_info *compptr, JCOEFPTR coef_block, JSAMPARRAY output_buf, JDIMENSION output_col) {
    kernels_of(cinfo)->transform(coef_block, compptr->dct_table, output_buf, output_col);
}

#define NO_TRANSFORM(name) \
    GLOBAL(int) jsimd_can_idct_##name(void) { return 0; } \
    GLOBAL(void) jsimd_idct_##name(j_decompress_ptr cinfo, jpeg_component_info *compptr, JCOEFPTR coef_block, JSAMPARRAY output_buf, JDIMENSION output_col) { \
        (void)compptr; (void)coef_block; (void)output_buf; (void)output_col; \
        ERREXIT(cinfo, JERR_NOT_COMPILED); \
    }
NO_TRANSFORM(2x2)
NO_TRANSFORM(4x4)
NO_TRANSFORM(ifast)
NO_TRANSFORM(float)

/* The colour samples, brought to the picture's size. */
GLOBAL(int) jsimd_can_h2v1_fancy_upsample(void) { return 1; }
GLOBAL(void) jsimd_h2v1_fancy_upsample(j_decompress_ptr cinfo, jpeg_component_info *compptr, JSAMPARRAY input_data, JSAMPARRAY *output_data_ptr) {
    for (int row = 0; row < cinfo->max_v_samp_factor; ++row)
        kernels_of(cinfo)->across(input_data[row], compptr->downsampled_width, (*output_data_ptr)[row]);
}

/* The library has the rows above and below at hand (need_context_rows). */
GLOBAL(int) jsimd_can_h2v2_fancy_upsample(void) { return 1; }
GLOBAL(void) jsimd_h2v2_fancy_upsample(j_decompress_ptr cinfo, jpeg_component_info *compptr, JSAMPARRAY input_data, JSAMPARRAY *output_data_ptr) {
    for (int row = 0; 2 * row < cinfo->max_v_samp_factor; ++row) {
        kernels_of(cinfo)->between(input_data[row], input_data[row - 1], compptr->downsampled_width, (*output_data_ptr)[2 * row]);
        kernels_of(cinfo)->between(input_data[row], input_data[row + 1], compptr->downsampled_width, (*output_data_ptr)[2 * row + 1]);
    }
}

#define NO_UPSAMPLE(name) \
    GLOBAL(int) jsimd_can_##name##_upsample(void) { return 0; } \
    GLOBAL(void) jsimd_##name##_upsample(j_decompress_ptr cinfo, jpeg_component_info *compptr, JSAMPARRAY input_data, JSAMPARRAY *output_data_ptr) { \
        (void)compptr; (void)input_data; (void)output_data_ptr; \
        ERREXIT(cinfo, JERR_NOT_COMPILED); \
    }
NO_UPSAMPLE(h2v1)
NO_UPSAMPLE(h2v2)
NO_UPSAMPLE(h1v2_fancy)

/* Both at once, which the library does where the caller wants no fancy one. */
#define NO_MERGED(name) \
    GLOBAL(int) jsimd_can_##name##_merged_upsample(void) { return 0; } \
    GLOBAL(void) jsimd_##name##_merged_upsample(j_decompress_ptr cinfo, JSAMPIMAGE input_buf, JDIMENSION in_row_group_ctr, JSAMPARRAY output_buf) { \
        (void)input_buf; (void)in_row_group_ctr; (void)output_buf; \
        ERREXIT(cinfo, JERR_NOT_COMPILED); \
    }
NO_MERGED(h2v1)
NO_MERGED(h2v2)

/* The colours. jpeg.c asks for no other order of them than RGBA. */
GLOBAL(int) jsimd_can_ycc_rgb(void) { return 1; }
GLOBAL(void) jsimd_ycc_rgb_convert(j_decompress_ptr cinfo, JSAMPIMAGE input_buf, JDIMENSION input_row, JSAMPARRAY output_buf, int num_rows) {
    if (cinfo->out_color_space != JCS_EXT_RGBA) ERREXIT(cinfo, JERR_CONVERSION_NOTIMPL);
    for (int row = 0; row < num_rows; ++row)
        kernels_of(cinfo)->colors(input_buf[0][input_row + row], input_buf[1][input_row + row], input_buf[2][input_row + row], cinfo->output_width, output_buf[row]);
}

GLOBAL(int) jsimd_can_ycc_rgb565(void) { return 0; }
GLOBAL(void) jsimd_ycc_rgb565_convert(j_decompress_ptr cinfo, JSAMPIMAGE input_buf, JDIMENSION input_row, JSAMPARRAY output_buf, int num_rows) {
    (void)input_buf; (void)input_row; (void)output_buf; (void)num_rows;
    ERREXIT(cinfo, JERR_CONVERSION_NOTIMPL);
}
