/* XML is parsed by Expat; geometry and paints by pinned NanoSVG, whose edges a
 * loop of Crane's own puts on the rows. The private NanoSVG parser entry points
 * are used to feed decoded XML names and attributes, avoiding its permissive,
 * non-namespace XML tokenizer. Styles are Crane's own (svg_styles.zig), and
 * NanoSVG sees none.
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
/* As the library is built (image_codecs_build.zig): what it has against entities. */
#define XML_GE 1
#include <expat.h>
#include "image_codecs.h"
#include "svg_styles.h"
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

/* The library's memory is the decode's (svg.zig). NanoSVG does not look at whether
 * it got what it asked for: a list that cannot grow is a null pointer to it, which
 * it writes to. So where there is no memory it is left at once, for the place that
 * called it, and what it had goes with the decode's (codec_memory.zig). */
static void *svg_got(void *block) {
    if (!block) longjmp(*(jmp_buf *)crane_codec_escape(), 1);
    return block;
}
static void *svg_malloc(size_t size) { return svg_got(crane_codec_malloc(size)); }
static void *svg_realloc(void *old, size_t size) { return svg_got(crane_codec_realloc(old, size)); }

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
    struct crane_svg_styles *styles;
    XML_Parser xml;
    NSVGrasterizer *raster;
    /* Where the reader is: how deep, in which element whose own are not drawn, whether
     * that is a foreignObject, and in which `<style>`. */
    int depth, hidden, foreign, sheet, root, failure;
    /* What the groups have that the library has no room for (`group_start`). */
    NSVGattrib *deeper;
    size_t deep, deep_room;
    double ratio;
    /* What the XML parser does for each tag because of the document type (`declared`). */
    double tag_steps;
    /* How many gradients the library has in its list, which it goes along from one end. */
    double gradients;
    /* What the drawing has cost until now, and may (`spend`); how long its file is, and
     * whether the names in it have been gathered (`is_shown`). */
    double steps, most_steps, length;
    int names;
    jmp_buf jump;
};

/* The work of a drawing is counted ahead of it, in steps that take a nanosecond
 * or a few each. One that would cost more than it may is broken, as a picture of
 * too many pixels is, and nobody waits for it. */
static int spend(struct crane_svg *self, double steps) {
    self->steps += steps;
    return self->steps <= self->most_steps;
}

/* Of a byte that says something: two make a line, which is a curve to the library. */
static const double text_steps = 16;
/* To look at one gradient after the other for a name. */
static const double name_steps = 10;

int crane_svg_named_color(const char *name) {
    for (size_t i = 0; i < sizeof(nsvg__colors) / sizeof(nsvg__colors[0]); ++i)
        if (!strcmp(nsvg__colors[i].name, name)) return (int)nsvg__colors[i].color;
    return -1;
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
    if (has_width != has_height && ratio <= 0) return has_width ? -2 : -3;
    /* Two sizes one of which is 0 have no ratio, and the viewBox has (CSS Values 4, "degenerate ratio"). */
    if (has_width && has_height && ratio > 0 && (p->image->width <= 0 || p->image->height <= 0)) return -4 - ratio;
    return has_width || has_height ? -1 : ratio;
}

static void stop(struct crane_svg *self, int failure) {
    self->failure = failure;
    XML_StopParser(self->xml, XML_FALSE);
}

/* The XML parser's own work, which is a square where the file wants it to be. For each
 * tag, shown or not, it goes along all attributes that the document type declares for
 * the element (CVE-2026-141595 is a part of that), and takes longer with one that is a
 * namespace or in one, whose name it reads and writes anew. Here each tag has what all
 * elements have. */
static void declared(void *user, const char *element, const char *attribute, const char *type, const char *value, int required) {
    struct crane_svg *self = user;
    const int of_namespace = strchr(attribute, ':') || !strcmp(attribute, "xmlns");
    (void)element;
    (void)type;
    (void)required;
    self->tag_steps += of_namespace ? 128 + 2 * (value ? (double)strlen(value) : 0) : 4;
}

/* A tag has been read; the names of its attributes have those of their namespaces. */
static int spend_tag(struct crane_svg *self, const char **attr) {
    double steps = 20 + self->tag_steps;
    for (size_t i = 0; attr[i]; i += 2) steps += 4 * (double)strlen(attr[i]);
    if (spend(self, steps)) return 1;
    stop(self, CRANE_CORRUPT);
    return 0;
}

/* The style sheets, wherever they stand: they hold for what is before them too, and
 * are read before all else. */
static void sheet_start(void *user, const char *qualified, const char **attr) {
    struct crane_svg *self = user;
    const char *name = svg_name(qualified);
    ++self->depth;
    if (!spend_tag(self, attr) || self->sheet || !name || strcmp(name, "style")) return;
    for (size_t i = 0; attr[i]; i += 2) {
        const char *is = attr[i + 1];
        if (!strcmp(attr[i], "media") && strcmp(is, "") && strcmp(is, "all") && strcmp(is, "screen")) return;
        if (!strcmp(attr[i], "type") && strcmp(is, "") && strcmp(is, "text/css")) return;
    }
    self->sheet = self->depth;
}

static void sheet_text(void *user, const char *data, int length) {
    struct crane_svg *self = user;
    if (self->sheet != self->depth) return;
    if (!spend(self, text_steps * length)) stop(self, CRANE_CORRUPT);
    else if (!crane_svg_sheet_text(self->styles, data, length)) stop(self, CRANE_OOM);
}

static void sheet_end(void *user, const char *qualified) {
    struct crane_svg *self = user;
    (void)qualified;
    if (self->sheet == self->depth) {
        self->sheet = 0;
        if (!crane_svg_sheet_end(self->styles)) stop(self, CRANE_OOM);
    }
    --self->depth;
}

/* What stands in these is drawn, and in no other element: the rest is there to be
 * used elsewhere, or to be read (SVG 2, 3.2.4 and 5; GitHub #1574). */
static int is_group(const char *name) {
    return !strcmp(name, "g") || !strcmp(name, "svg") || !strcmp(name, "a") || !strcmp(name, "switch");
}

/* What stands in these is shown by something else, a symbol by a `use` and a pattern
 * by a paint. There is neither here, and where something in the file has the name of
 * one it is drawn where it stands, as the library has it: that is often the same
 * place. One that nobody names is shown nowhere. The names are gathered when the first
 * is asked for, from the whole file. (Less than 0: the reader has stopped.) */
static int is_shown(struct crane_svg *self, const char *name, const char **attr) {
    const char *id = NULL;
    if (strcmp(name, "symbol") && strcmp(name, "pattern")) return 0;
    for (size_t i = 0; attr[i]; i += 2) if (!strcmp(attr[i], "id")) id = attr[i + 1];
    if (!id) return 0;
    if (!self->names && !spend(self, text_steps * self->length)) {
        stop(self, CRANE_CORRUPT);
        return -1;
    }
    self->names = 1;
    const int named = crane_svg_is_named(self->styles, id);
    if (named < 0) stop(self, CRANE_OOM);
    return named;
}

static int is_shape(const char *name) {
    return !strcmp(name, "path") || !strcmp(name, "rect") || !strcmp(name, "circle") || !strcmp(name, "ellipse") ||
        !strcmp(name, "line") || !strcmp(name, "polyline") || !strcmp(name, "polygon");
}

/* The library has room for what 127 elements in each other have, and with more of them
 * takes one away too many at each end. So the groups that stand deeper are kept here;
 * one place is left for a shape. */
static void group_start(struct crane_svg *self, const char **list) {
    NSVGparser *svg = self->svg;
    if (svg->attrHead < NSVG_MAX_ATTR - 2) {
        nsvg__startElement(svg, "g", list);
        return;
    }
    if (self->deep == self->deep_room) {
        const size_t room = self->deep_room ? self->deep_room * 2 : 64;
        self->deeper = svg_realloc(self->deeper, room * sizeof(*self->deeper));
        self->deep_room = room;
    }
    self->deeper[self->deep++] = *nsvg__getAttr(svg);
    nsvg__parseAttribs(svg, list);
}

static void group_end(struct crane_svg *self) {
    if (self->deep) *nsvg__getAttr(self->svg) = self->deeper[--self->deep];
    else nsvg__endElement(self->svg, "g");
}

/* These are found wherever they stand. */
static int is_gradient(const char *name) {
    return !strcmp(name, "linearGradient") || !strcmp(name, "radialGradient") || !strcmp(name, "stop");
}

/* Which rules hold for an element goes by those that it stands in and behind, drawn or
 * not, so each is looked at. */
static int spend_rules(struct crane_svg *self, const char *qualified, const char **attr) {
    const double steps = crane_svg_element_steps(self->styles, attr);
    if (steps == 0) return 1;
    if (!spend(self, steps)) stop(self, CRANE_CORRUPT);
    else if (!crane_svg_element(self->styles, qualified, attr)) stop(self, CRANE_OOM);
    else return 1;
    return 0;
}

static void start(void *user, const char *qualified, const char **attr) {
    struct crane_svg *self = user;
    const char *name = svg_name(qualified);
    ++self->depth;
    if (!spend_tag(self, attr) || !spend_rules(self, qualified, attr)) return;
    if (!self->root) {
        if (!name || strcmp(name, "svg")) return stop(self, CRANE_CORRUPT);
        self->root = 1;
    }
    /* An svg is drawn in a foreignObject as well, and nothing else in there is. */
    const int again = self->foreign && self->hidden == self->depth - 1 && name && !strcmp(name, "svg");
    if (again) self->hidden = self->foreign = 0;
    const int hidden = self->hidden != 0, group = name && is_group(name), gradient = name && is_gradient(name);
    if (!hidden && !group) {
        const int shown = name ? is_shown(self, name, attr) : 0;
        if (shown) return;
        self->hidden = self->depth;
        self->foreign = name && !strcmp(name, "foreignObject");
    }
    if (!gradient && (hidden || (!group && !(name && is_shape(name))))) return;
    size_t length = 0;
    const char **list = crane_svg_attributes(self->styles, again ? CRANE_SVG_AGAIN : group ? CRANE_SVG_GROUP : gradient ? CRANE_SVG_GRADIENT : CRANE_SVG_SHAPE, attr, &length);
    if (!list) return stop(self, CRANE_OOM);
    /* (The library has the stops of a gradient in order, and looks at each for a new one.) */
    const double stops = gradient && self->svg->gradients ? self->svg->gradients->nstops : 0;
    if (!spend(self, 100 + text_steps * (double)length + stops)) return stop(self, CRANE_CORRUPT);
    if (setjmp(self->jump)) return stop(self, CRANE_OOM);
    /* A gradient takes what it has for its parent's as well, which is not given to it. */
    if (gradient) nsvg__pushAttr(self->svg);
    /* The library knows one group. Its svg is the picture, whose dimensions one that
     * stands in it does not change. */
    if (group && self->depth > 1) group_start(self, list);
    else nsvg__startElement(self->svg, name, list);
    if (gradient) nsvg__popAttr(self->svg);
    if (self->depth == 1) self->ratio = root_size(self->svg, attr);
    if (gradient && strcmp(name, "stop")) ++self->gradients;
}

static void end(void *user, const char *qualified) {
    struct crane_svg *self = user;
    /* An empty element ends even where its beginning has stopped the reader. */
    if (self->failure) return;
    crane_svg_element_end(self->styles);
    if (!self->hidden) {
        /* (A symbol or a pattern that is shown has nothing that would end.) */
        if (is_group(svg_name(qualified))) {
            if (crane_svg_group_end(self->styles)) self->hidden = self->depth - 1, self->foreign = 1;
            if (self->depth > 1) group_end(self);
        }
    } else if (self->hidden == self->depth) self->hidden = self->foreign = 0;
    --self->depth;
}

/* The file through the XML parser once: for its style sheets, or for its elements. */
static int read_xml(struct crane_svg *self, const unsigned char *data, size_t length, int sheets) {
    static const XML_Memory_Handling_Suite memory = {crane_codec_malloc, crane_codec_realloc, crane_codec_free};
    self->xml = XML_ParserCreate_MM(NULL, &memory, "\x1f");
    if (!self->xml) return CRANE_OOM;
    self->depth = 0;
    self->tag_steps = 0;
    XML_SetUserData(self->xml, self);
    XML_SetAttlistDeclHandler(self->xml, declared);
    /* An entity's text is no more than ten times the file, once all is eight megabytes.
     * Expat has a hundred, which is seconds for a megabyte; libxml2, with which Chrome
     * reads a drawing, five times after one megabyte. */
    XML_SetBillionLaughsAttackProtectionMaximumAmplification(self->xml, 10);
    if (sheets) XML_SetElementHandler(self->xml, sheet_start, sheet_end);
    else XML_SetElementHandler(self->xml, start, end);
    if (sheets) XML_SetCharacterDataHandler(self->xml, sheet_text);
    /* There is deliberately no external-entity handler: decoding an image
     * neither starts network requests nor executes script. */
    do {
        int n = length > INT_MAX ? INT_MAX : (int)length;
        int final = length == (size_t)n;
        /* Expat reads a file where it lies as well, and goes over it once more then to count
         * its lines, for a question that nobody asks here. Of a buffer of its own it does
         * not count the last part: that was a tenth of all work of a real drawing. */
        void *const part = XML_GetBuffer(self->xml, n);
        if (!part) return CRANE_OOM;
        memcpy(part, data, (size_t)n);
        if (XML_ParseBuffer(self->xml, n, final) == XML_STATUS_ERROR)
            return self->failure ? self->failure :
                XML_GetErrorCode(self->xml) == XML_ERROR_NO_MEMORY ? CRANE_OOM : CRANE_CORRUPT;
        data += n;
        length -= (size_t)n;
    } while (length);
    XML_ParserFree(self->xml);
    return CRANE_COMPLETE;
}

/* There is nothing to close: whatever this, the library and the parser have is the
 * decode's memory, which goes as a whole. */
struct crane_svg *crane_svg_open(struct crane_svg_styles *styles, int sheets, const unsigned char *data, size_t length,
                            double most_steps, double *width, double *height, double *ratio, int *result) {
    *result = CRANE_OOM;
    struct crane_svg *self = crane_codec_malloc(sizeof(*self));
    if (!self) return NULL;
    memset(self, 0, sizeof(*self));
    self->styles = styles;
    self->most_steps = most_steps;
    self->length = (double)length;
    crane_codec_escape_to(&self->jump);
    if (setjmp(self->jump)) return NULL;
    self->svg = nsvg__createParser();
    self->svg->dpi = 96;
    self->svg->attr[0].fontSize = 16;
    self->svg->alignX = NSVG_ALIGN_MID;
    self->svg->alignY = NSVG_ALIGN_MID;
    self->svg->alignType = NSVG_ALIGN_MEET;
    if (sheets) {
        *result = read_xml(self, data, length, 1);
        if (*result != CRANE_COMPLETE) return NULL;
        *result = CRANE_OOM;
        if (!crane_svg_sheets_read(styles)) return NULL;
    }
    *result = read_xml(self, data, length, 0);
    if (*result != CRANE_COMPLETE) return NULL;
    *width = self->svg->image->width;
    *height = self->svg->image->height;
    *ratio = self->ratio;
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

/* Takes the curves out of a path that go nowhere. The library halves a curve until
 * it is straight, which a point never is: it takes such a one in two thousand pieces,
 * and has nothing at the end. One that comes back to where it began has moved when it
 * is farther from there than a few of the numbers that a float has at the place. */
static void drop_still(NSVGpath *path) {
    int kept = 1;
    for (int i = 0; i + 3 < path->npts; i += 3) {
        const float *at = &path->pts[2 * i];
        const float x = at[6] - at[0], y = at[7] - at[1], near = 2e-6f * (1 + fabsf(at[0]) + fabsf(at[1]));
        if (x * x + y * y < 1e-30f && fabsf(at[2] - at[0]) <= near && fabsf(at[3] - at[1]) <= near &&
            fabsf(at[4] - at[0]) <= near && fabsf(at[5] - at[1]) <= near) continue;
        memmove(&path->pts[2 * kept], at + 2, 6 * sizeof(*at));
        kept += 3;
    }
    path->npts = kept;
}

/* A line in dashes. The library makes them one by one, and where a dash is less than
 * the next number that a float can have there it goes nowhere, and never ends. Of so
 * many nobody sees one: such a line is drawn whole, as Skia draws one of more than a
 * million dashes. The others are counted here, for not each has an edge. */
static int dashes_ready(struct crane_svg *self, NSVGshape *shape) {
    float pattern = 0, largest = 0, length = 0;
    for (int i = 0; i < shape->strokeDashCount; ++i) {
        pattern += shape->strokeDashArray[i];
        largest = fmaxf(largest, shape->strokeDashArray[i]);
    }
    /* A curve is no longer than the way from one of its points to the next. */
    for (const NSVGpath *path = shape->paths; path; path = path->next)
        for (int i = 0; i + 1 < path->npts; ++i)
            length += hypotf(path->pts[2 * i + 2] - path->pts[2 * i], path->pts[2 * i + 3] - path->pts[2 * i + 1]);
    const float edges = 4 + 2 * (float)nsvg__curveDivs(shape->strokeWidth * 0.5f, NSVG_PI, self->raster->tessTol);
    const float dashes = length / pattern * (float)shape->strokeDashCount;
    if (largest >= 0.125f && dashes * edges < 4e6f) return spend(self, 20 * (double)dashes);
    shape->strokeDashCount = 0;
    return 1;
}

/* What is done with every shape before one is drawn. 0 where the drawing is broken. */
static int shape_ready(struct crane_svg *self, NSVGshape *shape) {
    if (!raster_shape(shape)) return 0;
    for (NSVGpath *path = shape->paths; path; path = path->next) drop_still(path);
    if (shape->strokeWidth <= 0.01f) shape->stroke.type = NSVG_PAINT_NONE;
    return shape->stroke.type == NSVG_PAINT_NONE || shape->strokeDashCount == 0 || dashes_ready(self, shape);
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

/* The edges in `raster`, their y in lines and in order of where they begin, in
 * `paint`. What is covered of a row is all 0 before it, and after it again. */
static void raster_edges(NSVGrasterizer *raster, NSVGcachedPaint *paint, char fill_rule) {
    const int weight = 255 / NSVG__SUBSAMPLES, all = raster->nedges;
    struct crossing *active = svg_malloc((size_t)all * sizeof(*active));
    struct crossing *room = svg_malloc((size_t)all * sizeof(*room));
    int n = 0, next = 0;
    for (int y = 0; y < raster->height && (n > 0 || next < all); ++y) {
        if (n == 0) {
            /* To the row above that of the next edge. */
            const float row = floorf(raster->edges[next].y0 / NSVG__SUBSAMPLES) - 2;
            if (row >= (float)raster->height) break;
            if (row > (float)y) y = (int)row;
        }
        const float first = (float)(y * NSVG__SUBSAMPLES) + 0.5f;
        if (n == 0 && raster->edges[next].y0 > first + (NSVG__SUBSAMPLES - 1)) continue;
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
        if (left > right) continue;
        nsvg__scanlineSolid(&raster->bitmap[(size_t)y * (size_t)raster->stride] + (size_t)left * 4, right - left + 1, &raster->scanline[left], left, y, 0, 0, 1, paint);
        memset(&raster->scanline[left], 0, (size_t)(right - left + 1));
    }
    crane_codec_free(room);
    crane_codec_free(active);
}

/* The edges that the library has just made: their numbers looked at, their y made
 * lines, and what they cost in `paint`. The 256 colors of a gradient are made for the
 * shape, and one is looked for at each pixel. */
static int raster_prepare(struct crane_svg *self, const NSVGpaint *paint) {
    NSVGrasterizer *raster = self->raster;
    const int gradient = paint->type != NSVG_PAINT_COLOR;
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
    return spend(self, 20.0 * raster->nedges + 4 * crossed + (gradient ? 1000 + 4.0 * paint->gradient->nstops + 2 * covered : covered));
}

/* A shape's inside or its line, in its paint. 0 where the drawing is broken. */
static int raster_draw(struct crane_svg *self, NSVGshape *shape, int stroke) {
    NSVGrasterizer *raster = self->raster;
    NSVGpaint *paint = stroke ? &shape->stroke : &shape->fill;
    NSVGcachedPaint colors;
    raster->nedges = 0;
    if (stroke) nsvg__flattenShapeStroke(raster, shape, 1);
    else nsvg__flattenShape(raster, shape, 1);
    if (!raster_prepare(self, paint)) return 0;
    if (raster->nedges == 0) return 1;
    qsort(raster->edges, (size_t)raster->nedges, sizeof(NSVGedge), nsvg__cmpEdge);
    nsvg__initPaint(&colors, paint, shape->opacity);
    raster_edges(raster, &colors, stroke ? NSVG_FILLRULE_NONZERO : shape->fillRule);
    return 1;
}

/* The inverse of a shape's matrix, or 0 where it has none. The library's own takes a
 * small matrix for such a one, and writes nothing then, so that a gradient was
 * placed by what lay on the stack (GitHub #1573, memononen/nanosvg#303). */
static int shape_inverse(float inverse[6], const float matrix[6]) {
    const double determinant = (double)matrix[0] * matrix[3] - (double)matrix[2] * matrix[1];
    if (determinant == 0) return 0;
    const double by = 1.0 / determinant;
    inverse[0] = (float)(matrix[3] * by);
    inverse[1] = (float)(-matrix[1] * by);
    inverse[2] = (float)(-matrix[2] * by);
    inverse[3] = (float)(matrix[0] * by);
    inverse[4] = (float)(((double)matrix[2] * matrix[5] - (double)matrix[3] * matrix[4]) * by);
    inverse[5] = (float)(((double)matrix[1] * matrix[4] - (double)matrix[0] * matrix[5]) * by);
    return 1;
}

/* The gradients in the order of the file, for of two that have one name the first is
 * meant, and each with the stops of the one that it names, or that one names. The
 * library goes along the names for each shape, and for no more than 33 of them. */
static int gradients_ready(struct crane_svg *self) {
    NSVGgradientData *first = NULL;
    for (NSVGgradientData *it = self->svg->gradients, *next; it; it = next) {
        next = it->next;
        it->next = first;
        first = it;
    }
    self->svg->gradients = first;
    for (NSVGgradientData *it = first; it; it = it->next) {
        const NSVGgradientData *from = it;
        /* (More names than there are gradients: they stand in a circle.) */
        for (double names = 0; from && !from->stops && names <= self->gradients; ++names) {
            if (!spend(self, name_steps * self->gradients)) return 0;
            from = nsvg__findGradientData(self->svg, from->ref);
        }
        it->ref[0] = 0;
        if (from) { it->stops = from->stops; it->nstops = from->nstops; }
    }
    return 1;
}

/* A shape's paint, where it is the gradient `name`. */
static int shape_gradient(struct crane_svg *self, NSVGshape *shape, float inverse[6], const char *name, NSVGpaint *paint) {
    float bounds[4];
    if (paint->type != NSVG_PAINT_UNDEF) return 1;
    if (!spend(self, name_steps * self->gradients)) return 0;
    nsvg__getLocalBounds(bounds, shape, inverse);
    paint->gradient = nsvg__createGradient(self->svg, name, bounds, shape->xform, &paint->type);
    if (paint->type == NSVG_PAINT_UNDEF) paint->type = NSVG_PAINT_NONE;
    return 1;
}

/* The colors without their alpha, which has been worked into them. The library divides
 * for each pixel that is not empty, also for a covered one, whose color is what it was;
 * and it goes over the picture once more and gives each empty pixel the color of those
 * beside it. That was a fifth of all work of a real drawing. */
static void colors_apart(unsigned char *pixels, size_t count) {
    for (; count; --count, pixels += 4) {
        const int alpha = pixels[3];
        if (alpha == 0 || alpha == 255) continue;
        for (int i = 0; i < 3; ++i) pixels[i] = (unsigned char)(pixels[i] * 255 / alpha);
    }
}

int crane_svg_render(struct crane_svg *self, unsigned char *pixels, int width, int height, double most_steps) {
    if (!width || !height) return CRANE_COMPLETE;
    NSVGshape *const shapes = self->svg->image->shapes;
    self->most_steps = most_steps;
    if (setjmp(self->jump)) return CRANE_OOM;
    if (!gradients_ready(self)) return CRANE_CORRUPT;
    for (NSVGshape *shape = shapes; shape; shape = shape->next) {
        float inverse[6];
        /* What stands in a matrix without an inverse is not drawn (CSS Transforms 1, 6). */
        if (!shape_inverse(inverse, shape->xform)) shape->flags = 0;
        if (!(shape->flags & NSVG_FLAGS_VISIBLE)) continue;
        if (!shape_gradient(self, shape, inverse, shape->fillGradient, &shape->fill) ||
            !shape_gradient(self, shape, inverse, shape->strokeGradient, &shape->stroke)) return CRANE_CORRUPT;
    }
    nsvg__scaleToViewbox(self->svg, "px");
    NSVGrasterizer *raster = self->raster = nsvgCreateRasterizer();
    raster->bitmap = pixels;
    raster->width = width;
    raster->height = height;
    raster->stride = width * 4;
    raster->scanline = svg_malloc((size_t)width);
    memset(raster->scanline, 0, (size_t)width);
    for (NSVGshape *shape = shapes; shape; shape = shape->next)
        if (shape->flags & NSVG_FLAGS_VISIBLE && !shape_ready(self, shape)) return CRANE_CORRUPT;
    for (NSVGshape *shape = shapes; shape; shape = shape->next) {
        if (!(shape->flags & NSVG_FLAGS_VISIBLE)) continue;
        for (int i = 0; i < 3; ++i) {
            const int order = (shape->paintOrder >> (2 * i)) & 3;
            if (order == NSVG_PAINT_FILL && shape->fill.type != NSVG_PAINT_NONE && !raster_draw(self, shape, 0)) return CRANE_CORRUPT;
            if (order == NSVG_PAINT_STROKE && shape->stroke.type != NSVG_PAINT_NONE && !raster_draw(self, shape, 1)) return CRANE_CORRUPT;
        }
    }
    colors_apart(pixels, (size_t)width * (size_t)height);
    return CRANE_COMPLETE;
}
