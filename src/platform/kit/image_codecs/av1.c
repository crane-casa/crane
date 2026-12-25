/* dav1d's integration, not an AV1 decoder: the data of one coded picture in, its
 * planes out. Independently written after how CrabbyAvif and Firefox ask it
 * (codecs/dav1d.rs's get_next_image, AOMDecoder's sibling DAV1DDecoder.cpp):
 * one thread, one frame at a time, so that a picture is there when its data are.
 * Its memory is the caller's (codec_memory.h, by config.h). */
#include "codec_memory.h"
#include <errno.h>
#include <dav1d/dav1d.h>
#include "image_codecs.h"

static void leave(const uint8_t *data, void *cookie) {
    (void)data;
    (void)cookie;
}

int crane_av1_open(void **decoder, uint32_t most_pixels, int operating_point, int all_layers) {
    Dav1dSettings settings;
    Dav1dContext *context = NULL;
    dav1d_default_settings(&settings);
    settings.n_threads = 1;
    settings.max_frame_delay = 1;
    settings.logger.callback = NULL;
    settings.frame_size_limit = most_pixels;
    settings.operating_point = operating_point;
    settings.all_layers = all_layers;
    if (dav1d_open(&context, &settings) < 0) return CRANE_OOM;
    *decoder = context;
    return CRANE_COMPLETE;
}

int crane_av1_decode(void *decoder, const unsigned char *bytes, size_t length, int layer, struct crane_av1_picture *picture) {
    Dav1dContext *context = decoder;
    Dav1dData data = {0};
    int result = -1, found = 0;
    Dav1dPicture *held = calloc(1, sizeof(*held));
    if (!held) return CRANE_OOM;
    if (length == 0 || dav1d_data_wrap(&data, bytes, length, leave, NULL) < 0) {
        free(held);
        return CRANE_CORRUPT;
    }
    while (!found) {
        if (data.sz) {
            result = dav1d_send_data(context, &data);
            if (result < 0 && result != DAV1D_ERR(EAGAIN)) break;
        }
        result = dav1d_get_picture(context, held);
        /* Nothing yet: more data, or there is no picture in them. */
        if (result == DAV1D_ERR(EAGAIN) && data.sz) continue;
        if (result < 0) break;
        found = layer < 0 || held->frame_hdr->spatial_id == layer;
        if (!found) dav1d_picture_unref(held);
    }
    dav1d_data_unref(&data);
    /* The next picture is one of its own: nothing of this one is behind it. */
    dav1d_flush(context);
    if (!found) {
        free(held);
        return CRANE_CORRUPT;
    }
    for (int i = 0; i < 3; i++) picture->planes[i] = held->data[i];
    picture->strides[0] = held->stride[0];
    picture->strides[1] = held->stride[1];
    picture->width = (uint32_t)held->p.w;
    picture->height = (uint32_t)held->p.h;
    picture->depth = held->p.bpc;
    picture->monochrome = held->p.layout == DAV1D_PIXEL_LAYOUT_I400;
    picture->shift_x = held->p.layout == DAV1D_PIXEL_LAYOUT_I420 || held->p.layout == DAV1D_PIXEL_LAYOUT_I422;
    picture->shift_y = held->p.layout == DAV1D_PIXEL_LAYOUT_I420;
    picture->primaries = held->seq_hdr->pri;
    picture->matrix = held->seq_hdr->mtrx;
    picture->full_range = held->seq_hdr->color_range;
    picture->held = held;
    return CRANE_COMPLETE;
}

void crane_av1_release(struct crane_av1_picture *picture) {
    dav1d_picture_unref(picture->held);
    free(picture->held);
}

void crane_av1_close(void *decoder) {
    Dav1dContext *context = decoder;
    dav1d_close(&context);
}
