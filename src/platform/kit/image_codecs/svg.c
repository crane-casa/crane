/* XML is parsed by Expat; geometry and paints by pinned NanoSVG, whose edges a
 * loop of Crane's own puts on the rows. The private NanoSVG parser entry points
 * are used to feed decoded XML names, attributes and text, avoiding its
 * permissive, non-namespace XML tokenizer.
 *
 * A drawing is a stranger's, and NanoSVG trusts one: it makes ints of any float,
 * writes to memory that it did not get, and has no end to its work. What stands
 * around it here holds it to numbers that an int holds (GitHub #1535), to the
 * decode's memory, and to a number of steps (GitHub #1541). */
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <limits.h>
#include <setjmp.h>
#include <stdint.h>
#include <expat.h>
#include "image_codecs.h"
#define CRANE_CODEC_MEMORY_BY_NAME
#include "codec_memory.h"

/* NanoSVG makes ints of floats that a stranger's drawing gives it. One that no
 * int holds, and one that is no number, have no meaning there in C, and end the
 * process in the build that ships (GitHub #1535). Each of its casts takes what a
 * function of <math.h> gave, so the library has these in place of them: what an
 * int holds is what they always gave, and what it does not is held to what it
 * does. Its other casts are of numbers that it clamps itself. */

/* An opacity: 0 stays 0 whatever its exponent is, where 0 times infinity is no number. */
static double svg_pow(double base, double exponent) {
    double power = pow(base, exponent);
    return power < 1e300 ? power : 1e300;
}

/* The rounding of a color's percent alone, whose number is a byte's after it. */
static float svg_roundf(float value) {
    return value > 0 ? fminf(roundf(value), 255) : 0;
}

/* A radius, or the angle of an arc. One of a billion is none: the squares of an
 * arc's radii are multiplied, which no float holds from there on, and the library
 * draws a straight line for a radius of 0, which is what such an arc looks like. */
static float svg_fabsf(float value) {
    value = fabsf(value);
    return value < 1e9f ? value : 0;
}

/* The rasterizer's: how many pieces a cap has, and where an edge is, 1,024 to a pixel. */
static float svg_int_range(float value) {
    return value > -1e9f ? fminf(value, 1e9f) : value < 0 ? -1e9f : 0;
}
static float svg_floorf(float value) { return svg_int_range(floorf(value)); }
static float svg_ceilf(float value) { return svg_int_range(ceilf(value)); }

/* The library's memory, and the XML parser's, is the decode's (svg.zig). A block
 * has a byte more than was asked for, a 0: of a style with nothing in it NanoSVG
 * reads the one behind its end. */
static void *svg_xml_malloc(size_t size) {
    char *block = size < SIZE_MAX ? crane_codec_malloc(size + 1) : NULL;
    if (block) block[size] = 0;
    return block;
}
static void *svg_xml_realloc(void *old, size_t size) {
    char *block = size < SIZE_MAX ? crane_codec_realloc(old, size + 1) : NULL;
    if (block) block[size] = 0;
    return block;
}

/* NanoSVG does not look at whether it got what it asked for: a list that cannot
 * grow is a null pointer to it, which it writes to. So where there is no memory it
 * is left at once, for the place that called it, and what it had goes with the
 * decode's (codec_memory.zig). */
static void *svg_got(void *block) {
    if (!block) longjmp(*(jmp_buf *)crane_codec_escape(), 1);
    return block;
}
static void *svg_malloc(size_t size) { return svg_got(svg_xml_malloc(size)); }
static void *svg_realloc(void *old, size_t size) { return svg_got(svg_xml_realloc(old, size)); }

#define pow svg_pow
#define roundf svg_roundf
#define fabsf svg_fabsf
#define floorf svg_floorf
#define ceilf svg_ceilf
#define malloc svg_malloc
#define realloc svg_realloc
#define free crane_codec_free
#define NANOSVG_ALL_COLOR_KEYWORDS
#define NANOSVG_IMPLEMENTATION
#include <nanosvg.h>
#define NANOSVGRAST_IMPLEMENTATION
#include <nanosvgrast.h>
#undef pow
#undef roundf
#undef fabsf
#undef floorf
#undef ceilf
#undef malloc
#undef realloc
#undef free

struct crane_svg {
    NSVGparser *svg;
    XML_Parser xml;
    NSVGrasterizer *raster;
    int depth, skip, root, failure;
    double ratio;
    char *text;
    size_t text_length, text_room;
    /* How many styles and gradients the library has in its lists, which it goes along from one end. */
    double styles, gradients;
    const NSVGstyleDeclaration *last_style;
    /* What the drawing has cost until now, and may (`spend`). */
    double steps, most_steps;
    jmp_buf jump;
};

/* The work of a drawing is counted ahead of it, in steps that take a nanosecond
 * or a few each. One that would cost more than it may is broken, as a picture of
 * too many pixels is, and nobody waits for it. */
static int spend(struct crane_svg *self, double steps) {
    self->steps += steps;
    return self->steps <= self->most_steps;
}

static const char *svg_name(const char *name) {
    static const char prefix[] = "http://www.w3.org/2000/svg\x1f";
    return strncmp(name, prefix, sizeof(prefix) - 1) == 0 ? name + sizeof(prefix) - 1 : NULL;
}

static int absolute_dimension(const char **attr, const char *name) {
    for (size_t i = 0; attr[i]; i += 2) {
        if (!strcmp(attr[i], name)) {
            const char *value = attr[i + 1];
            char *tail;
            double number = strtod(value, &tail);
            if (tail == value || number < 0 || !isfinite(number)) return 0;
            while (*tail == ' ' || *tail == '\t' || *tail == '\r' || *tail == '\n') ++tail;
            return !*tail || !strcmp(tail, "px") || !strcmp(tail, "pt") ||
                !strcmp(tail, "pc") || !strcmp(tail, "mm") || !strcmp(tail, "cm") ||
                !strcmp(tail, "in") || !strcmp(tail, "em") || !strcmp(tail, "ex");
        }
    }
    return 0;
}

static double root_size(NSVGparser *p, const char **attr) {
    /* SVG2 8.12 and CSS Images 3 4.3.1-2. The image protocol has no host
     * viewport, so use the default 300 x 150 CSS-pixel object size. */
    int has_width = absolute_dimension(attr, "width");
    int has_height = absolute_dimension(attr, "height");
    double ratio = p->viewWidth > 0 && p->viewHeight > 0 ? p->viewWidth / p->viewHeight : 0;
    if (!has_width && !has_height) {
        p->image->width = 300;
        p->image->height = 150;
        if (ratio > 0) {
            if (ratio > 2) p->image->height = (float)(300 / ratio);
            else p->image->width = (float)(150 * ratio);
        }
    } else if (!has_width) {
        p->image->width = ratio > 0 ? (float)(p->image->height * ratio) : 300;
    } else if (!has_height) {
        p->image->height = ratio > 0 ? (float)(p->image->width / ratio) : 150;
    }
    /* Percentages in child geometry use the viewport, never shape bounds. */
    if (p->viewWidth <= 0) p->viewWidth = p->image->width;
    if (p->viewHeight <= 0) p->viewHeight = p->image->height;
    return has_width || has_height ? -1 : ratio;
}

static void stop(struct crane_svg *self, int failure) {
    self->failure = failure;
    XML_StopParser(self->xml, XML_FALSE);
}

/* What the library does with an element beyond reading it once: it looks at every
 * style for each word of a `class`, and has the stops of a gradient in order. */
static double element_steps(const struct crane_svg *self, const char *name, const char **attr) {
    double steps = 100;
    if (!strcmp(name, "stop") && self->svg->gradients) steps += self->svg->gradients->nstops;
    for (size_t i = 0; attr[i]; i += 2) {
        if (strcmp(attr[i], "class")) continue;
        for (const char *at = attr[i + 1]; *at; ++at)
            if (!nsvg__isspace(at[0]) && nsvg__isspace(at[1])) steps += 10 * self->styles;
    }
    return steps;
}

static void start(void *user, const char *qualified, const char **attr) {
    struct crane_svg *self = user;
    const char *name = svg_name(qualified);
    ++self->depth;
    if (self->skip) return;
    if (!self->root) {
        if (!name || strcmp(name, "svg")) return stop(self, CRANE_CORRUPT);
        self->root = 1;
    }
    if (!name) { self->skip = self->depth; return; }
    if (!spend(self, element_steps(self, name, attr))) return stop(self, CRANE_CORRUPT);
    if (setjmp(self->jump)) return stop(self, CRANE_OOM);
    /* NanoSVG treats any svg element as the root. Preserve the outer image's
     * dimensions when it sees a nested viewport, whose common transforms and
     * inherited presentation attributes can still be applied as a group. */
    size_t count = 0;
    int modern_href = 0;
    while (attr[count]) {
        if (!strcmp(attr[count], "href")) modern_href = 1;
        count += 2;
    }
    const char **normalized = svg_malloc((count + 1) * sizeof(*normalized));
    size_t used = 0;
    for (size_t i = 0; i < count; i += 2) {
        const char *key = attr[i];
        int xlink = !strcmp(key, "http://www.w3.org/1999/xlink\x1f" "href");
        if (xlink && modern_href) continue;
        normalized[used++] = xlink || !strcmp(key, "href") ? "xlink:href" : key;
        normalized[used++] = attr[i + 1];
    }
    normalized[used] = NULL;
    nsvg__startElement(self->svg, self->depth > 1 && !strcmp(name, "svg") ? "g" : name, normalized);
    if (self->depth == 1) self->ratio = root_size(self->svg, attr);
    if (!strcmp(name, "linearGradient") || !strcmp(name, "radialGradient")) ++self->gradients;
    crane_codec_free(normalized);
}

static void end(void *user, const char *qualified) {
    struct crane_svg *self = user;
    if (self->skip) {
        if (self->skip == self->depth) self->skip = 0;
    } else {
        if (setjmp(self->jump)) return stop(self, CRANE_OOM);
        const char *name = svg_name(qualified);
        if (name && !strcmp(name, "style") && self->text) {
            nsvg__content(self->svg, self->text);
            for (const NSVGstyleDeclaration *it = self->svg->styles; it != self->last_style; it = it->next) ++self->styles;
            self->last_style = self->svg->styles;
            self->text_length = 0;
            self->text[0] = 0;
        }
        if (name) nsvg__endElement(self->svg, self->depth > 1 && !strcmp(name, "svg") ? "g" : name);
    }
    --self->depth;
}

static void characters(void *user, const char *data, int length) {
    struct crane_svg *self = user;
    if (self->skip || !self->svg->styleFlag || length <= 0) return;
    if ((size_t)length > SIZE_MAX / 4 - self->text_length) return stop(self, CRANE_OOM);
    size_t need = self->text_length + (size_t)length + 1;
    if (need > self->text_room) {
        char *text = svg_xml_realloc(self->text, need * 2);
        if (!text) return stop(self, CRANE_OOM);
        self->text = text;
        self->text_room = need * 2;
    }
    memcpy(self->text + self->text_length, data, (size_t)length);
    self->text_length += (size_t)length;
    self->text[self->text_length] = 0;
}

/* There is nothing to close: whatever this, the library and the parser have is the
 * decode's memory, which goes as a whole. */
struct crane_svg *crane_svg_open(const unsigned char *data, size_t length, double most_steps,
                            double *width, double *height, double *ratio, int *result) {
    static const XML_Memory_Handling_Suite memory = {svg_xml_malloc, svg_xml_realloc, crane_codec_free};
    *result = CRANE_OOM;
    struct crane_svg *self = svg_xml_malloc(sizeof(*self));
    if (!self) return NULL;
    memset(self, 0, sizeof(*self));
    self->most_steps = most_steps;
    crane_codec_escape_to(&self->jump);
    if (setjmp(self->jump)) return NULL;
    self->svg = nsvg__createParser();
    self->xml = XML_ParserCreate_MM(NULL, &memory, "\x1f");
    if (!self->xml) return NULL;
    self->svg->dpi = 96;
    self->svg->attr[0].fontSize = 16;
    self->svg->alignX = NSVG_ALIGN_MID;
    self->svg->alignY = NSVG_ALIGN_MID;
    self->svg->alignType = NSVG_ALIGN_MEET;
    XML_SetUserData(self->xml, self);
    XML_SetElementHandler(self->xml, start, end);
    XML_SetCharacterDataHandler(self->xml, characters);
    /* There is deliberately no external-entity handler: decoding an image
     * neither starts network requests nor executes script. */
    do {
        int n = length > INT_MAX ? INT_MAX : (int)length;
        int final = length == (size_t)n;
        if (XML_Parse(self->xml, (const char *)data, n, final) == XML_STATUS_ERROR) {
            *result = self->failure ? self->failure :
                XML_GetErrorCode(self->xml) == XML_ERROR_NO_MEMORY ? CRANE_OOM : CRANE_CORRUPT;
            return NULL;
        }
        data += n;
        length -= (size_t)n;
    } while (length);
    if (!self->root) { *result = CRANE_CORRUPT; return NULL; }
    *width = self->svg->image->width;
    *height = self->svg->image->height;
    *ratio = self->ratio;
    *result = CRANE_COMPLETE;
    return self;
}

/* NanoSVG stores raster edges in signed 22.10 fixed point. Look at its flattened
 * edges before floats become ints, with headroom for scanline increments. A
 * decode beyond that representation is partial, not a process-terminating C
 * conversion. */
static int raster_number(float value) {
    return isfinite(value) && fabsf(value) <= (float)(INT_MAX / NSVG__FIX / 8);
}

static int raster_paint(const NSVGpaint *paint) {
    if (paint->type != NSVG_PAINT_LINEAR_GRADIENT && paint->type != NSVG_PAINT_RADIAL_GRADIENT) return 1;
    const NSVGgradient *gradient = paint->gradient;
    for (int i = 0; i < 6; ++i) if (!raster_number(gradient->xform[i])) return 0;
    for (int i = 0; i < gradient->nstops; ++i) if (!isfinite(gradient->stops[i].offset)) return 0;
    return 1;
}

static int raster_shape(const NSVGshape *shape) {
    if (!raster_number(shape->strokeWidth) || !raster_number(shape->miterLimit) ||
        !raster_number(shape->strokeDashOffset) || !isfinite(shape->opacity) ||
        !raster_paint(&shape->fill) || !raster_paint(&shape->stroke)) return 0;
    for (int i = 0; i < shape->strokeDashCount; ++i)
        if (!raster_number(shape->strokeDashArray[i])) return 0;
    for (const NSVGpath *path = shape->paths; path; path = path->next)
        for (int i = 0; i < path->npts; ++i)
            if (!raster_number(path->pts[2 * i]) || !raster_number(path->pts[2 * i + 1])) return 0;
    return 1;
}

/* Whether the library can go along a line in its dashes. It makes the edges of
 * them one by one, and where a dash is less than the next number that a float can
 * have there it goes nowhere, and never ends. Of so many nobody sees one: such a
 * line is drawn whole, as Skia draws one of more than a million dashes. */
static int raster_dashes(const NSVGrasterizer *raster, const NSVGshape *shape) {
    float pattern = 0, largest = 0, length = 0;
    for (int i = 0; i < shape->strokeDashCount; ++i) {
        pattern += shape->strokeDashArray[i];
        largest = fmaxf(largest, shape->strokeDashArray[i]);
    }
    /* A curve is no longer than the way from one of its points to the next. */
    for (const NSVGpath *path = shape->paths; path; path = path->next)
        for (int i = 0; i + 1 < path->npts; ++i)
            length += hypotf(path->pts[2 * i + 2] - path->pts[2 * i], path->pts[2 * i + 3] - path->pts[2 * i + 1]);
    float edges = 4 + 2 * (float)nsvg__curveDivs(shape->strokeWidth * 0.5f, NSVG_PI, raster->tessTol);
    return largest >= 0.125f && length / pattern * (float)shape->strokeDashCount * edges < 4e6f;
}

/* The rasterizer. A row is five lines, and each has the edges that cross it, in
 * order from the left; what lies between them is covered. That, the numbers and
 * their rounding are NanoSVG's, whose pictures these are. How the edges come into
 * their order is not: it exchanges neighbours until none is wrong, and looks for
 * the place of a new one from the left, which for many edges on a line takes
 * their square (GitHub #1541). */
struct crossing {
    int x, dx;
    float ends;
    int direction;
};

/* `n` crossings in order from the left, equal ones as they stand; `room` has as many. */
static void raster_order(struct crossing *list, struct crossing *room, int n) {
    /* From one line to the next few change places: each that stands wrong goes to
     * its own, as long as that is not much. */
    int i = 1, moves = 8 * n;
    for (; i < n && moves > 0; ++i) {
        if (list[i - 1].x <= list[i].x) continue;
        struct crossing it = list[i];
        int to = i;
        for (; to > 0 && moves > 0 && list[to - 1].x > it.x; --to, --moves) list[to] = list[to - 1];
        list[to] = it;
    }
    if (moves > 0) return;
    struct crossing *from = list, *into = room;
    for (int width = 1; width < n; width *= 2) {
        for (int low = 0; low < n; low += 2 * width) {
            int left = low, middle = low + width < n ? low + width : n, right = middle;
            int stop_at = middle + width < n ? middle + width : n;
            for (int to = low; to < stop_at; ++to)
                into[to] = left < middle && (right >= stop_at || from[left].x <= from[right].x) ? from[left++] : from[right++];
        }
        struct crossing *other = from;
        from = into;
        into = other;
    }
    if (from != list) memcpy(list, from, (size_t)n * sizeof(*list));
}

/* The crossings from `old` on, new ones, among those before them: `total` in order. */
static void raster_merge(struct crossing *list, struct crossing *room, int old, int total) {
    /* A few go to their places one by one, where NanoSVG has them: before an equal
     * one, unless it is the first of all. */
    if (total - old <= 16) {
        for (; old < total; ++old) {
            struct crossing it = list[old];
            int low = 0, high = old;
            if (old > 0 && it.x >= list[0].x) {
                low = 1;
                while (low < high) {
                    int middle = low + (high - low) / 2;
                    if (list[middle].x < it.x) low = middle + 1; else high = middle;
                }
            }
            memmove(&list[low + 1], &list[low], (size_t)(old - low) * sizeof(*list));
            list[low] = it;
        }
        return;
    }
    raster_order(list + old, room, total - old);
    memcpy(room, list, (size_t)total * sizeof(*list));
    for (int left = 0, right = old, to = 0; to < total; ++to)
        list[to] = right < total && (left >= old || room[right].x <= room[left].x) ? room[right++] : room[left++];
}

/* Where an edge crosses its first line, and how much further on it crosses the
 * next. One that is lower than a line has no next, and may be so level that no int
 * holds how far that would be: what has such an edge is drawn like any other. */
static struct crossing raster_crossing(const NSVGedge *edge, float line) {
    const float lines = edge->y1 - edge->y0;
    const float slope = (edge->x1 - edge->x0) / lines;
    return (struct crossing){
        .x = (int)nsvg__roundf(NSVG__FIX * (edge->x0 + slope * (line - edge->y0))),
        /* round down to avoid going too far */
        .dx = lines < 1 ? 0 : slope < 0 ? (int)(-nsvg__roundf(NSVG__FIX * -slope)) : (int)nsvg__roundf(NSVG__FIX * slope),
        .ends = edge->y1,
        .direction = edge->dir,
    };
}

/* The edges in `raster`, their y in lines and in order of where they begin, in `paint`. */
static void raster_edges(NSVGrasterizer *raster, NSVGcachedPaint *paint, char fill_rule) {
    const int weight = 255 / NSVG__SUBSAMPLES, all = raster->nedges;
    struct crossing *active = svg_malloc((size_t)all * sizeof(*active));
    struct crossing *room = svg_malloc((size_t)all * sizeof(*room));
    int n = 0, next = 0;
    for (int y = 0; y < raster->height && (n > 0 || next < all); ++y) {
        const float first = (float)(y * NSVG__SUBSAMPLES) + 0.5f;
        if (n == 0 && raster->edges[next].y0 > first + (NSVG__SUBSAMPLES - 1)) continue;
        memset(raster->scanline, 0, (size_t)raster->width);
        int left = raster->width, right = 0;
        for (int s = 0; s < NSVG__SUBSAMPLES; ++s) {
            const float line = first + (float)s;
            /* Those that end above the line go, the others are moved on to it. */
            int kept = 0;
            for (int i = 0; i < n; ++i) {
                if (active[i].ends <= line) continue;
                active[kept] = active[i];
                active[kept++].x += active[i].dx;
            }
            n = kept;
            raster_order(active, room, n);
            const int old = n;
            for (; next < all && raster->edges[next].y0 <= line; ++next)
                if (raster->edges[next].y1 > line) active[n++] = raster_crossing(&raster->edges[next], line);
            raster_merge(active, room, old, n);
            for (int i = 0, winding = 0, from = 0; i < n; ++i) {
                const int was = winding;
                winding = fill_rule == NSVG_FILLRULE_EVENODD ? !was : was + active[i].direction;
                if (was == 0) from = active[i].x;
                else if (winding == 0) nsvg__fillScanline(raster->scanline, raster->width, from, active[i].x, weight, &left, &right);
            }
        }
        if (left < 0) left = 0;
        if (right > raster->width - 1) right = raster->width - 1;
        if (left <= right)
            nsvg__scanlineSolid(&raster->bitmap[(size_t)y * (size_t)raster->stride] + (size_t)left * 4, right - left + 1, &raster->scanline[left], left, y, 0, 0, 1, paint);
    }
    crane_codec_free(room);
    crane_codec_free(active);
}

/* The edges that the library has just made: their numbers looked at, their y made
 * lines, and what they cost, with `pixel_steps` for each pixel that they may cover. */
static int raster_prepare(struct crane_svg *self, double pixel_steps) {
    NSVGrasterizer *raster = self->raster;
    const float lines = (float)raster->height * NSVG__SUBSAMPLES;
    float left = (float)raster->width, right = 0, top = lines, bottom = 0;
    double crossed = 0;
    for (int i = 0; i < raster->nedges; ++i) {
        NSVGedge *edge = &raster->edges[i];
        if (!raster_number(edge->x0) || !raster_number(edge->x1) ||
            !raster_number(edge->y0) || !raster_number(edge->y1)) return 0;
        edge->y0 *= NSVG__SUBSAMPLES;
        edge->y1 *= NSVG__SUBSAMPLES;
        const float from = fmaxf(ceilf(edge->y0 - 0.5f), 0), to = fminf(ceilf(edge->y1 - 0.5f), lines);
        if (to <= from) continue;
        crossed += to - from;
        left = fminf(left, fminf(edge->x0, edge->x1));
        right = fmaxf(right, fmaxf(edge->x0, edge->x1));
        top = fminf(top, from);
        bottom = fmaxf(bottom, to);
    }
    left = fmaxf(left, 0);
    right = fminf(right, (float)raster->width);
    const double covered = right > left && bottom > top ? (double)(right - left) * (bottom - top) : 0;
    return spend(self, 20.0 * raster->nedges + 4 * crossed + pixel_steps * covered);
}

/* A shape's inside or its line, in its paint. 0 where the drawing is broken. */
static int raster_draw(struct crane_svg *self, NSVGshape *shape, int stroke) {
    NSVGrasterizer *raster = self->raster;
    NSVGcachedPaint paint;
    raster->nedges = 0;
    if (stroke) nsvg__flattenShapeStroke(raster, shape, 1);
    else nsvg__flattenShape(raster, shape, 1);
    /* A gradient's color is looked for at each pixel. */
    if (!raster_prepare(self, (stroke ? &shape->stroke : &shape->fill)->type == NSVG_PAINT_COLOR ? 1 : 2)) return 0;
    if (raster->nedges == 0) return 1;
    qsort(raster->edges, (size_t)raster->nedges, sizeof(NSVGedge), nsvg__cmpEdge);
    nsvg__initPaint(&paint, stroke ? &shape->stroke : &shape->fill, shape->opacity);
    raster_edges(raster, &paint, stroke ? NSVG_FILLRULE_NONZERO : shape->fillRule);
    return 1;
}

int crane_svg_render(struct crane_svg *self, unsigned char *pixels, int width, int height, double most_steps) {
    if (!width || !height) return CRANE_COMPLETE;
    self->most_steps = most_steps;
    if (setjmp(self->jump)) return CRANE_OOM;
    /* A gradient is looked for from one end of the list, and what it names after it. */
    double shapes = 0;
    for (const NSVGshape *shape = self->svg->image->shapes; shape; shape = shape->next) ++shapes;
    if (!spend(self, 10 * shapes * self->gradients)) return CRANE_CORRUPT;
    nsvg__createGradients(self->svg);
    nsvg__scaleToViewbox(self->svg, "px");
    NSVGrasterizer *raster = self->raster = nsvgCreateRasterizer();
    raster->bitmap = pixels;
    raster->width = width;
    raster->height = height;
    raster->stride = width * 4;
    raster->scanline = svg_malloc((size_t)width);
    for (NSVGshape *shape = self->svg->image->shapes; shape; shape = shape->next) {
        if (!(shape->flags & NSVG_FLAGS_VISIBLE)) continue;
        if (!raster_shape(shape)) return CRANE_CORRUPT;
        const int has_stroke = shape->stroke.type != NSVG_PAINT_NONE && shape->strokeWidth > 0.01f;
        if (has_stroke && shape->strokeDashCount > 0 && !raster_dashes(raster, shape)) shape->strokeDashCount = 0;
        for (int i = 0; i < 3; ++i) {
            const int order = (shape->paintOrder >> (2 * i)) & 3;
            if (order == NSVG_PAINT_FILL && shape->fill.type != NSVG_PAINT_NONE && !raster_draw(self, shape, 0)) return CRANE_CORRUPT;
            if (order == NSVG_PAINT_STROKE && has_stroke && !raster_draw(self, shape, 1)) return CRANE_CORRUPT;
        }
    }
    nsvg__unpremultiplyAlpha(pixels, width, height, width * 4);
    return CRANE_COMPLETE;
}
