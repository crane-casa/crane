# Image codecs

These dependencies follow Crane's nghttp2 source-package pattern: exact URLs
and content hashes in build.zig.zon, C sources compiled by build.zig. No tools
or test corpus are copied into the repository. The source packages are
unmodified; this directory contains only Crane's adapters and licence texts.

| Dependency | Version / commit | Licence |
|---|---|---|
| libjpeg-turbo | 3.1.3 / af9c1c268520a29adf98cad5138dafe612b3d318 | IJG and BSD-style; see licenses/libjpeg-turbo-LICENSE.md and licenses/README.ijg |
| libwebp | 1.6.0 and later, c24a727bd26d5d02c9869eaf9d3683a2b5bceeb7 | BSD-3-Clause, and a patent grant; licenses/libwebp-COPYING.txt and licenses/libwebp-PATENTS.txt |
| dav1d | 1.5.5, its release archive | BSD-2-Clause, and a patent licence; licenses/dav1d-COPYING.txt and licenses/dav1d-PATENTS.txt |
| NASM, for the build alone | 2.16.03, its release archive | BSD-2-Clause; in no program that is shipped |
| NanoSVG | 239e102ec2c691f2902e20ace2ed36ee4a35cfe6 | zlib; licenses/nanosvg-LICENSE.txt |
| Expat | 2.11.0 and later, 13360303a0044aa017ea16c2b2fe1db621f15dba | MIT; licenses/expat-LICENSE.txt |

This software is based in part on the work of the Independent JPEG Group.

A JPEG's header is libjpeg-turbo's on every target. The picture itself, where it
is of the kind that nearly every one is - 8 bits, Huffman coded, in one scan or
in many - is read by Crane's own code (`jpeg_scan.zig`), which gives up at the first thing in a
file that an encoder does not write; then, and for every other kind, the library
reads it.

For those it is libjpeg-turbo's C decoder, on every target too. Both use Crane's
own vector code, the library where its interface for it asks (`jpeg_vectors.c`,
`jpeg_kernels.zig`):
the inverse transform of a block, the colour samples brought to the picture's
size, and the conversion to RGBA. They are Zig, so no target needs an assembler,
and give the samples that the library's own vector code gives. On x86-64 they are
compiled twice, for every processor and for those with AVX2, and the processor is
asked once a picture; there is no CPU-detection global. No system libjpeg or
native-code test corpus is required. All sample-precision variants are compiled;
static linking discards unused encoder objects. The C adapter scopes its error
manager, suspension source, progress monitor, scanline and decoder to one call.
The library writes a picture's rows where its pixels will stand. The adapter
retains completed rows and leaves unreached pixels transparent on truncated
input. Its design follows
[Blink's JPEGImageReader and OutputRows](https://github.com/chromium/chromium/blob/main/third_party/blink/renderer/platform/image-decoders/jpeg/jpeg_image_decoder.cc),
independently implemented. No browser source is copied.

WebP uses libwebp's demuxer and incremental decoder, asked as Chrome and
Firefox ask them (`webp.c`, `webp.zig`): lossy and lossless pictures, with and
without transparency, and the first frame of an animation. Its vector code is
C with intrinsics - SSE2, SSE4.1 and AVX2, or NEON - and the library picks once
in a process, under a lock of its own; no target needs an assembler. The pin is
the commit that Chromium's main has, not a release: the last one, 1.6.0, is a year
and a half old, and libwebp has repaired since what its decoders do with damaged
pictures. Its pixels are Chrome's, byte for byte
(tests/platform/img171_webp_test.zig).

Both libraries write files too (`encode.zig`, `jpeg_encode.c`, `webp_encode.c`), for a
canvas and for a screenshot: a baseline JPEG with Huffman tables of its own, and a
WebP that is lossy with a quality or lossless. All that libwebp and the JPEG's adapter
ask for comes from the call's own memory, and an encoder that gets none is left at once.
libjpeg-turbo's encoder is its C code; its interface for vector code is not used there.

AVIF is read in Zig but for its AV1 data. `avif_file.zig` reads the boxes, by the
rules that Chrome's parser has; `av1.c` gives the data of each coded picture to
dav1d, one thread and one frame at a time; `avif.zig` puts a grid's tiles together,
cuts, turns and mirrors; and `avif_colors.zig` makes RGBA of the planes with the
arithmetic of libyuv, so that the pixels are Chrome's, sample for sample
(tests/platform/img171_avif_test.zig). libavif and libyuv are not used: a parser of
a stranger's boxes stands better in a language that checks its bounds, and of
libyuv a dozen functions would do.

dav1d's hot loops are assembly, `.S` for arm64 and NASM's for x86-64, so the
checks for undefined behaviour, which stay on, cost its C alone. The build
(`av1_build.zig`) makes NASM from its pinned source for the machine that builds
and asks nothing of the host; NASM is in no program that is shipped.

libwebp, dav1d and NanoSVG take no allocator, so their malloc is Crane's
(`codec_memory.h`, `codec_memory.zig`): each block comes from the allocator of the
decode that runs on the thread, and says whose it is. Expat is given the same one.
A failed allocation is OutOfMemory.

SVG uses Expat's namespace-aware parser to feed NanoSVG's pinned private parser
entry points, followed by its rasterizer. Malformed XML and a non-SVG root fail.
It supports NanoSVG's paths, shapes, fills, strokes, transforms and gradients.
Shapes are drawn where they stand in `svg`, `g`, `a` and `switch`, and in nothing
else (GitHub #1574); of a `switch` each child is. There is no `use` and no pattern, so
a `symbol` and a `pattern` that something in the file names are drawn where they
stand, which is often where browsers show them, and one that nobody names is not. An
`svg` in a `foreignObject` is drawn. A path is drawn until the first error in its data
(`svg_paths.zig`; GitHub #1768). Text, `use`, embedded images, masks, clips, filters
and animation are not drawn, and a rule is not used whose selector asks for an
attribute, or for a pseudo-class that is neither `:root` nor `:first-child`: this is
no complete SVG renderer. Scripts never execute and external resources never load.
Intrinsic/default sizing follows SVG2 8.12 and CSS Images 3 4.3.
The interface currently supplies no host viewport, so the fallback is 300x150.
Style sheets are Crane's own (`svg_styles.zig`; GitHub #1566), and NanoSVG sees
none: it takes any declaration for an attribute, `class` among them, and would read
a class that names itself for ever. A rule holds for what its whole selector asks for
(`svg_selectors.zig`; GitHub #1766): names, ids, classes, the root and the first of
those that stand in an element, and what one stands in or behind. An element is given
one value for each property, the one that CSS chooses, and a color in six digits,
whatever way it was written in (`svg_colors.zig`; GitHub #1575): the library takes
`currentColor`, `transparent` or `hsl()` for gray. The color behind a `url()` that
names nothing is not used.
Whoever changes which shapes are drawn, or in which color, counts first what that
loses: every real drawing at hand, through the program as it ships and the new one
(`damaged_pictures --say=2`), beside Chrome, Firefox and Safari. A drawing that is
right today is right after it
([lesson](../../../../../docs/lessons/testing-count-what-a-change-loses-not-only-what-it-wins.md)).
NanoSVG uses signed fixed-point raster edges. Coordinates outside that
representation return a corrupt, transparent partial image with its known
dimensions; they never reach its float-to-int conversion.
Its other conversions take what pow, roundf, fabsf, floorf and ceilf give, and
`svg.c` has forms of its own of those five for it, whose results an int holds: a
color is at most 255, an arc whose radii are too large is a straight line
(GitHub #1535). A line in dashes too small to be seen, or too many, is drawn
whole; the library would go along it for ever.

A drawing's size says nothing of what it asks for, so its memory and its work have
a bound of their own (`svg.zig`; GitHub #1541), ten times what the largest of 2,157
real ones takes. The work is counted in steps before it is done: for each byte that
says something, each element, each dash, each look for a gradient, each edge and the
lines that it crosses, each pixel. NanoSVG's own rasterizer does not allow that: it
sorts the edges of a row by exchanging neighbours. So the rows are drawn by a loop
of `svg.c`, in the same arithmetic and to the same pixels. A curve of no length, which
the library would halve two thousand times, is taken out first. NanoSVG goes on after
a failed allocation with a null pointer; its malloc does not return then, and it is
left by a jump. Whoever gives the library something new to do asks first what it costs
for the longest file that can be written, and counts it.
Two passes over everything are not made (GitHub #1778): NanoSVG's last one over all
pixels, which divides for each and gives the empty ones a color, and Expat's, which
counts the lines of a file that it reads where it lies.

The native context of libjpeg-turbo uses its own malloc/free and is destroyed on
every return; the returned RGBA8 storage uses the platform caller's allocator.
Tests check size limits before pixel allocation and cleanup when that allocation
fails. Native allocations additionally require `leaks --atExit` verification.

kit/image_decoding selects these decoders for every built-in platform -
darwin, linux and testing (D1, the user 2026-11-09); an adapter may link out to
the OS's decoders instead, its own choice. `zig build platform-image-codecs -j2` builds
the static dependencies alone; add `-Dtarget=aarch64-ios` to cross-compile them.
