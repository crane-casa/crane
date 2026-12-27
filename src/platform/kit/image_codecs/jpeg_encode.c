/* libjpeg-turbo's compressor, a baseline JPEG in YCbCr at 96 dpi. It asks for
 * the picture's rows as it goes. Its file is in the caller's memory
 * (codec_memory.h). */
#include <stdint.h>
#include <stdio.h>
#include <setjmp.h>
#include <jpeglib.h>
#include <jerror.h>
#include "image_codecs.h"
#include "codec_memory.h"

struct encoder {
    struct jpeg_compress_struct codec;
    struct jpeg_error_mgr error;
    struct jpeg_destination_mgr to;
    jmp_buf jump;
    int failure;
    unsigned char *bytes, *row;
    size_t room;
};

static void encode_fatal(j_common_ptr common) {
    struct encoder *self = common->client_data;
    self->failure = common->err->msg_code == JERR_OUT_OF_MEMORY ? CRANE_OOM : CRANE_CORRUPT;
    longjmp(self->jump, 1);
}
static void encode_message(j_common_ptr common, int level) { (void)common; (void)level; }
static void encode_quiet(j_common_ptr common) { (void)common; }
static void begin(j_compress_ptr codec) { (void)codec; }
static void end(j_compress_ptr codec) { (void)codec; }

/* The room is full: twice as much. */
static boolean grow(j_compress_ptr codec) {
    struct encoder *self = codec->client_data;
    unsigned char *more = self->room <= SIZE_MAX / 2 ? realloc(self->bytes, self->room * 2) : NULL;
    if (!more) {
        self->failure = CRANE_OOM;
        longjmp(self->jump, 1);
    }
    self->bytes = more;
    self->to.next_output_byte = more + self->room;
    self->to.free_in_buffer = self->room;
    self->room *= 2;
    return TRUE;
}

/* A row on opaque black (HTML 4.12.5.5): the format has no transparency. Its
 * own where every pixel is opaque. */
static const unsigned char *on_black(struct encoder *self, const unsigned char *from, uint32_t width) {
    uint32_t x = 0;
    while (x < width && from[4 * (size_t)x + 3] == 255) ++x;
    if (x == width) return from;
    for (x = 0; x < width; ++x, from += 4) {
        unsigned char *to = self->row + 4 * (size_t)x;
        for (int i = 0; i < 3; ++i) to[i] = (unsigned char)((from[i] * from[3] + 127u) / 255u);
        to[3] = 255;
    }
    return self->row;
}

/* A picture up to this many pixels has Huffman tables of its own, a tenth
 * smaller: for that the library keeps six bytes of each until it has seen the
 * last. A larger one has the format's own tables, and is never there whole. */
static const uint64_t most_pixels_twice = 1u << 24;

int crane_jpeg_encode(const struct crane_rows *rows, uint32_t width, uint32_t height, int quality, unsigned char **bytes, size_t *length) {
    struct encoder *self = calloc(1, sizeof(*self));
    if (!self) return CRANE_OOM;
    self->codec.err = jpeg_std_error(&self->error);
    self->codec.client_data = self;
    self->error.error_exit = encode_fatal;
    self->error.emit_message = encode_message;
    self->error.output_message = encode_quiet;
    if (setjmp(self->jump)) {
        int failure = self->failure;
        jpeg_destroy_compress(&self->codec);
        free(self->row);
        free(self->bytes);
        free(self);
        return failure;
    }
    /* jpeg_destroy_compress takes one that was not made to its end. */
    jpeg_create_compress(&self->codec);
    self->room = 16384 + (size_t)width * height / 4;
    self->bytes = malloc(self->room);
    self->row = malloc((size_t)width * 4);
    if (!self->bytes || !self->row) {
        self->failure = CRANE_OOM;
        longjmp(self->jump, 1);
    }
    self->to.init_destination = begin;
    self->to.empty_output_buffer = grow;
    self->to.term_destination = end;
    self->to.next_output_byte = self->bytes;
    self->to.free_in_buffer = self->room;
    self->codec.dest = &self->to;
    self->codec.image_width = width;
    self->codec.image_height = height;
    self->codec.input_components = 4;
    self->codec.in_color_space = JCS_EXT_RGBX;
    jpeg_set_defaults(&self->codec);
    jpeg_set_quality(&self->codec, quality, TRUE);
    /* The colours as fine as the brightness where the quality is high, as
     * Firefox has it (nsJPEGEncoder): a letter in a colour has soft edges
     * otherwise. Below it a colour for four pixels, the library's own way. */
    if (quality >= 90) self->codec.comp_info[0].h_samp_factor = self->codec.comp_info[0].v_samp_factor = 1;
    self->codec.optimize_coding = (uint64_t)width * height <= most_pixels_twice;
    self->codec.density_unit = 1;
    self->codec.X_density = self->codec.Y_density = 96;
    jpeg_start_compress(&self->codec, TRUE);
    while (self->codec.next_scanline < height) {
        uint32_t count = 0;
        const unsigned char *some = rows->from(rows->context, self->codec.next_scanline, &count);
        if (!some) {
            self->failure = CRANE_OOM;
            longjmp(self->jump, 1);
        }
        for (; count; --count, some += (size_t)width * 4) {
            /* The library reads a row and writes nothing to it. */
            JSAMPROW row = (JSAMPROW)on_black(self, some, width);
            jpeg_write_scanlines(&self->codec, &row, 1);
        }
    }
    jpeg_finish_compress(&self->codec);
    *bytes = self->bytes;
    *length = self->room - self->to.free_in_buffer;
    jpeg_destroy_compress(&self->codec);
    free(self->row);
    free(self);
    return CRANE_COMPLETE;
}
