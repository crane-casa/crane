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
 * null where there was no memory. A group hands down what it has until its end, which
 * says whether the group was one that is drawn again in what is not. */
enum { CRANE_SVG_GROUP, CRANE_SVG_SHAPE, CRANE_SVG_GRADIENT, CRANE_SVG_AGAIN };
const char **crane_svg_attributes(struct crane_svg_styles *, int, const char **, size_t *);
int crane_svg_group_end(struct crane_svg_styles *);
/* Whether something in the file refers to the element of this name. Less than 0 where
 * there was no memory. */
int crane_svg_is_named(struct crane_svg_styles *, const char *);
/* svg.c's: a color of NanoSVG's by its name, 0xbbggrr, and less than 0 for none. */
int crane_svg_named_color(const char *);
#endif
