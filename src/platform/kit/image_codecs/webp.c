/* libwebp's integration, not a WebP implementation. The library is asked the
 * way Chrome and Firefox ask it (WEBPImageDecoder::UpdateDemuxer and
 * DecodeSingleFrame, nsWebPDecoder::ReadData and ReadSingle), independently
 * written: its demuxer reads the container, so a cut or damaged file has a size
 * where theirs has one, and its incremental decoder the picture, or the first
 * frame of an animation. Its memory is the caller's (codec_memory.h). */
#include <string.h>
#include <webp/decode.h>
#include <webp/demux.h>
#include "image_codecs.h"

int crane_webp_open(const unsigned char *data, size_t length, int which, struct crane_webp *image) {
    WebPData file;
    WebPDemuxState state;
    WebPIterator frame;
    int result = CRANE_CORRUPT;
    memset(image, 0, sizeof(*image));
    file.bytes = data;
    file.size = length;
    WebPDemuxer *demuxer = WebPDemuxPartial(&file, &state);
    if (!demuxer) return CRANE_CORRUPT;
    /* The size of an extended file is known before there is a frame; browsers
     * wait for one. */
    if (state >= WEBP_DEMUX_PARSED_HEADER && WebPDemuxGetFrame(demuxer, which, &frame)) {
        image->width = WebPDemuxGetI(demuxer, WEBP_FF_CANVAS_WIDTH);
        image->height = WebPDemuxGetI(demuxer, WEBP_FF_CANVAS_HEIGHT);
        image->count = WebPDemuxGetI(demuxer, WEBP_FF_FRAME_COUNT);
        image->plays = WebPDemuxGetI(demuxer, WEBP_FF_LOOP_COUNT);
        image->is_animation = (WebPDemuxGetI(demuxer, WEBP_FF_FORMAT_FLAGS) & ANIMATION_FLAG) != 0;
        image->duration = frame.duration > 0 ? (uint32_t)frame.duration : 0;
        image->leaves_nothing = frame.dispose_method == WEBP_MUX_DISPOSE_BACKGROUND;
        image->blends = frame.blend_method == WEBP_MUX_BLEND;
        /* A frame of which nothing but the transparency came has no size of its
         * own yet. One that has it is inside the canvas. */
        if (frame.width > 0 && frame.height > 0) {
            image->x = (uint32_t)frame.x_offset;
            image->y = (uint32_t)frame.y_offset;
            image->frame_width = (uint32_t)frame.width;
            image->frame_height = (uint32_t)frame.height;
            /* A part of the file's own bytes: nothing of the demuxer's. */
            image->frame = frame.fragment.bytes;
            image->frame_length = frame.fragment.size;
        }
        result = CRANE_COMPLETE;
        WebPDemuxReleaseIterator(&frame);
    }
    WebPDemuxDelete(demuxer);
    return result;
}

int crane_webp_decode(const struct crane_webp *image, unsigned char *pixels) {
    WebPDecBuffer output;
    const size_t stride = (size_t)image->width * 4;
    if (!image->frame) return CRANE_TRUNCATED;
    if (!WebPInitDecBuffer(&output)) return CRANE_CORRUPT;
    output.colorspace = MODE_RGBA;
    output.is_external_memory = 1;
    output.u.RGBA.rgba = pixels + image->y * stride + (size_t)image->x * 4;
    output.u.RGBA.stride = (int)stride;
    output.u.RGBA.size = (image->frame_height - 1) * stride + (size_t)image->frame_width * 4;
    WebPIDecoder *decoder = WebPINewDecoder(&output);
    if (!decoder) return CRANE_OOM;
    const VP8StatusCode status = WebPIUpdate(decoder, image->frame, image->frame_length);
    WebPIDelete(decoder);
    switch (status) {
        case VP8_STATUS_OK: return CRANE_COMPLETE;
        case VP8_STATUS_OUT_OF_MEMORY: return CRANE_OOM;
        case VP8_STATUS_SUSPENDED:
        case VP8_STATUS_NOT_ENOUGH_DATA: return CRANE_TRUNCATED;
        default: return CRANE_CORRUPT;
    }
}
