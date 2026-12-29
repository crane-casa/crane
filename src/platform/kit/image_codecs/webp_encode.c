/* libwebp's encoder, asked for a picture that is in memory whole: lossy with a
 * quality, or lossless. Its file is in the caller's memory (codec_memory.h). */
#include <setjmp.h>
#include <webp/encode.h>
#include "image_codecs.h"
#define CRANE_CODEC_MEMORY_BY_NAME
#include "codec_memory.h"

int crane_webp_encode(const unsigned char *pixels, uint32_t width, uint32_t height, float quality, int lossless, unsigned char **bytes, size_t *length) {
    WebPConfig config;
    WebPPicture picture;
    WebPMemoryWriter writer;
    /* Without memory it is left at once (webp_utils.c): the encoder says that it
     * had none, but adds to the address that it did not get before it looks
     * (predictor_enc.c, GetBestPredictorsAndSubSampling). */
    jmp_buf jump;
    if (setjmp(jump)) return CRANE_OOM;
    crane_codec_escape_to(&jump);
    if (!WebPConfigInit(&config) || !WebPPictureInit(&picture)) return CRANE_CORRUPT;
    WebPMemoryWriterInit(&writer);
    /* The effort, of 0 to 6: a page in a tenth of a second or two (Chrome has
     * the same two numbers, SkWebpEncoderImpl.cpp). */
    config.method = lossless ? 0 : 3;
    config.lossless = lossless;
    config.quality = quality;
    picture.use_argb = lossless;
    picture.width = (int)width;
    picture.height = (int)height;
    picture.writer = WebPMemoryWrite;
    picture.custom_ptr = &writer;
    int ok = WebPPictureImportRGBA(&picture, pixels, (int)(width * 4)) && WebPEncode(&config, &picture);
    int result = ok ? CRANE_COMPLETE : picture.error_code == VP8_ENC_ERROR_OUT_OF_MEMORY || picture.error_code == VP8_ENC_ERROR_BITSTREAM_OUT_OF_MEMORY ? CRANE_OOM : CRANE_CORRUPT;
    WebPPictureFree(&picture);
    crane_codec_escape_to(NULL);
    if (!ok) {
        WebPMemoryWriterClear(&writer);
        return result;
    }
    *bytes = writer.mem;
    *length = writer.size;
    return CRANE_COMPLETE;
}
