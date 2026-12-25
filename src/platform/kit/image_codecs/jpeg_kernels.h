/* Crane's vector code for a JPEG's pixels (jpeg_kernels.zig), as the decoder
 * has it: jpeg.c picks one of these tables for each picture, and
 * jpeg_vectors.c calls through it. */
#ifndef CRANE_JPEG_KERNELS_H
#define CRANE_JPEG_KERNELS_H
struct crane_jpeg_kernels {
    void (*transform)(const short *coefficients, const short *table, unsigned char *const *rows, unsigned column);
    void (*across)(const unsigned char *from, unsigned count, unsigned char *to);
    void (*between)(const unsigned char *nearer, const unsigned char *farther, unsigned count, unsigned char *to);
    void (*colors)(const unsigned char *y, const unsigned char *cb, const unsigned char *cr, unsigned count, unsigned char *to);
    void (*grays)(const unsigned char *y, unsigned count, unsigned char *to);
};
/* The ones for this processor. */
const struct crane_jpeg_kernels *crane_jpeg_kernels(void);
/* What every client_data of the decoder's points at first. */
struct crane_jpeg_client { const struct crane_jpeg_kernels *kernels; };
#endif
