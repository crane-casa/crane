#ifndef CRANE_IMAGE_CODECS_H
#define CRANE_IMAGE_CODECS_H
#include <stddef.h>
#include <stdint.h>
enum { CRANE_COMPLETE = 0, CRANE_TRUNCATED = 1, CRANE_CORRUPT = 2, CRANE_OOM = 3 };
struct crane_jpeg;
struct crane_jpeg_kernels;
struct crane_jpeg *crane_jpeg_open(const unsigned char *, size_t, uint32_t *, uint32_t *, int *);
/* The picture's rows as RGBA8, and how many of them there are: memory that a
 * row would fill is left as it was where the data ends before it. */
int crane_jpeg_decode(struct crane_jpeg *, unsigned char *, uint32_t *);
/* Whether the picture is in four inks, and that its rows are to be those: how much there is of each, from none, 0, to all, 255. */
int crane_jpeg_has_inks(const struct crane_jpeg *);
void crane_jpeg_keep_inks(struct crane_jpeg *);
/* The Exif data of the file, behind its "Exif" and two zeros, for as long as the codec; NULL where it has none. */
const unsigned char *crane_jpeg_exif(const struct crane_jpeg *, size_t *);
/* What a picture's scans need of its header, whose memory is the decoder's
 * (jpeg_scan.zig `Plan`, which says what each is). */
struct crane_jpeg_huffman { const unsigned char *lengths, *symbols; };
struct crane_jpeg_plan {
    const unsigned char *data;
    size_t length;
    uint32_t width, height, restart_interval, components, across, down;
    uint32_t is_progressive, scan_components, scan_parts[3], scan_first, scan_last, scan_high, scan_low;
    struct { const uint16_t *table; uint32_t id, dc, ac; } parts[3];
    struct crane_jpeg_huffman dc[4], ac[4];
    const struct crane_jpeg_kernels *kernels;
};
/* 0 for a picture that jpeg_scan.zig does not read. */
int crane_jpeg_plan(const struct crane_jpeg *, struct crane_jpeg_plan *);
void crane_jpeg_close(struct crane_jpeg *);
/* A drawing, whose memory is that of the decode which runs on this thread (codec_memory.h), and goes with it. */
struct crane_svg;
struct crane_svg_styles;
/* Read with its styles (svg_styles.h), of which there may be sheets, and in no more than so many steps. The size, the ratio of
 * its viewBox, 0 with none, and which of the two sizes the file says: the other is by that ratio, or the default one (CSS Images 3 5.1). */
enum { CRANE_SAYS_WIDTH = 1, CRANE_SAYS_HEIGHT = 2 };
struct crane_svg *crane_svg_open(struct crane_svg_styles *, int, const unsigned char *, size_t, double, double *, double *, double *, int *, int *);
/* Onto width x height x 4 bytes that are 0, and in no more than so many steps, those of the reading among them. What is there is no picture unless the answer is
 * CRANE_COMPLETE. */
int crane_svg_render(struct crane_svg *, unsigned char *, int, int, double);
/* A WebP's canvas, and its picture or the first frame of its animation: where
 * that stands on the canvas, and its bytes, which are the file's own. A file
 * that ends before the picture's own header has no `frame`. */
struct crane_webp {
    uint32_t width, height;
    uint32_t x, y, frame_width, frame_height;
    const unsigned char *frame;
    size_t frame_length;
    /* How many frames came, how often they are played (0: without an end), and of this one how many milliseconds it is seen, whether it leaves its place empty then, and whether it is over what is
     * there. */
    uint32_t count, plays, duration;
    int is_animation, leaves_nothing, blends;
};
/* The frame asked for is the first one, 1, or another one. */
int crane_webp_open(const unsigned char *, size_t, int, struct crane_webp *);
/* Onto a canvas of width x height x 4 bytes, of which it writes the frame's
 * place alone: whole when the answer is CRANE_COMPLETE, else some of it. */
int crane_webp_decode(const struct crane_webp *, unsigned char *);
/* One decoded AV1 picture. Its planes stand in the decoder's memory until
 * crane_av1_release: samples of one byte, or of two for 10 and 12 bits. */
struct crane_av1_picture {
    const unsigned char *planes[3];
    /* In bytes, of luma and of both colour planes. */
    ptrdiff_t strides[2];
    uint32_t width, height;
    int depth, monochrome, shift_x, shift_y;
    /* ISO/IEC 23091-2's numbers. */
    int primaries, matrix, full_range;
    void *held;
};
int crane_av1_open(void **, uint32_t, int, int);
int crane_av1_decode(void *, const unsigned char *, size_t, int, struct crane_av1_picture *);
void crane_av1_release(struct crane_av1_picture *);
void crane_av1_close(void *);
/* Rows of a picture from the y-th on, and how many: one at least, or none where there is no memory. They are there until the next are asked for. */
struct crane_rows {
    void *context;
    const unsigned char *(*from)(void *context, uint32_t y, uint32_t *count);
};
/* A file of width x height RGBA8 pixels, with straight alpha: its bytes, a block of the call's own memory (codec_memory.h), where the answer is CRANE_COMPLETE. The
 * JPEG's quality is 1 to 100, and the WebP's 0 to 100. */
int crane_jpeg_encode(const struct crane_rows *, uint32_t, uint32_t, int, unsigned char **, size_t *);
int crane_webp_encode(const unsigned char *, uint32_t, uint32_t, float, int, unsigned char **, size_t *);
#endif
