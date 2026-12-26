/* The style sheets of an SVG picture, and what its elements have of them and of
 * their own (svg_styles.zig). */
#ifndef CRANE_SVG_STYLES_H
#define CRANE_SVG_STYLES_H
#include <stddef.h>
struct crane_svg_styles;
/* What stands in a `<style>`, as it comes, its end, and the end of the last one.
 * 0 where there was no memory. */
int crane_svg_sheet_text(struct crane_svg_styles *, const char *, int);
int crane_svg_sheet_end(struct crane_svg_styles *);
int crane_svg_sheets_read(struct crane_svg_styles *);
/* The names and values of an element, for NanoSVG, and a null behind them, and how
 * long all is that it and its classes say. The list stands until the next call; it is
 * null where there was no memory. */
const char **crane_svg_attributes(struct crane_svg_styles *, const char **, size_t *);
#endif
