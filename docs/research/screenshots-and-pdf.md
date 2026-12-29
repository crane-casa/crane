# Pictures and PDF of a page

The design for GitHub #717. First version, 2026-12-27. What stands already is on this branch: the display list's format (`src/picture/display_list`), a plain
drawer that every other part is held to (`src/picture/plain`), and the judge (`tools/picture_judge`).

**In one paragraph.** The layout writes what is to be seen of a page as a flat list of commands, the display list. A raster makes pixels of it, a PDF writer a document,
and a host that has a renderer of its own takes the list, or the whole job, through the platform protocol. The raster is Crane's own, in Zig, by exact area coverage, and a 2D
canvas draws with it too, so that there is one. There is one paint order, the one that a click is answered with today. Who asks for no picture pays with the size of
the program and with nothing else.

## 1. What it is worth, counted

WPT's manifest here has 29,416 reftests and 453 print reftests. A reftest is right when two pages look the same. Crane runs none of them today, because it has no pictures.

| | Reftests | Print reftests |
|---|---|---|
| All | 29,416 | 453 |
| Chrome 159 passes | 25,462 | 411 |
| Firefox 162 passes | 23,420 | 308 |
| Safari 27.3 passes | 22,842 | not run |
| All three pass | 20,698 | - |

(wpt.fyi: the stable runs of December 27 for Chrome and Safari, of December 18 for Firefox.)

**What they need**, read from the test files, their references and their style sheets; a file counts once, for the last thing in this list that it needs:

| | Files | All three pass | Of those, right with today's layout |
|---|---|---|---|
| Boxes, borders, text and pictures alone | 20,268 | 15,089 | 11,567 |
| Effects: transforms, gradients, round corners, clip paths, `border-image`, filters, opacity, shadows, blending, masks | 2,536 | 1,685 | 832 |
| Drawings (SVG) | 2,344 | 1,534 | 170 |
| Lines from top to bottom (`writing-mode`) | 2,288 | 1,584 | 583 |
| A canvas | 810 | 256 | 219 |
| Video, view transitions, MathML, worklets | 1,170 | 550 | 146 |
| **All** | **29,416** | **20,698** | **13,517** |

**The last column is an estimate, and this is how it was made.** A script drew the 44,647 pages of all tests and references (16 of them did not answer in time) in Crane's release build from what a page can ask: which elements are at a place and in which order,
where each letter is, the used colours, borders and backgrounds, a picture's pixels. A letter was a mark with the colour that its character, its size and its width give, so that two
pages with the same letters in the same places were the same. Each test was compared with its reference. 15,718 of the 29,416 were as they should be, 13,517 of the 20,698 that all three
browsers pass. It is no picture: edges, letters' shapes and what the script did not know (gaps' decorations, `::first-line`'s fonts, `clip`) are not in it, and 359 of the 15,718 are pages with
one colour alone, which are right without much being drawn. No page ended the browser.

So the order of the work: **the first step is worth more than all the others together**, and after it the layout is what is missing most, not the drawing. Among the effects the order by what all
three pass is transforms (529 files that need nothing else of the list, 409 of them right), gradients (259, 90), round corners (223, 91), several at once (196, 54), clip paths (108, 50), `border-image` (97, 31),
filters (92, 37), opacity (81, 51), shadows (72, 14), blending (20, 4), masks (8, 1). In transforms it is the drawing that is missing, in the others the script drew them badly or not at all.

What is missing most where the first step is enough and the pages came out wrong: how form controls look (380 files), `::first-letter` and `::first-line` (323), what `shape-outside` does to lines (90), `::highlight` (68).

Beside the reftests: the 453 print reftests come with the PDF's pages; and `html/canvas`, whose tests ask for pixels that Crane does not paint today (section 2), gets them from the same raster.

## 2. What there is, and what is shared

| | Today | From now on |
|---|---|---|
| The order of painting | `html_layout/hit_test.zig` `paintOrder` (CSS 2 Appendix E, CSS Position 4), a flat list of boxes, made when a point is asked for | the one order. The picture walks the same functions, which then also say where a stacking context begins and ends |
| DOMSnapshot's `paintOrders` | always 0: nobody read the order | the place in that order |
| Where a box is seen | `moved.zig` (matrices), `corners.zig`, `clip_paths.zig`, `fragments.clipEdge` | the same, for the list's `transform`, `clip_rect`, `clip_path` |
| Where a letter is | the layout keeps a rectangle for each line of a text; `page_text.zig` goes over the text once more when somebody asks for a letter | the same reading, once for a picture. Nothing is kept for it |
| A canvas | `dom/canvas_2d.zig` paints rectangles and pictures that lie straight, in one colour, and nothing else: no path, no gradient, no letter, no clip, no mode | the raster, on the canvas's own bitmap. It is premultiplied RGBA8 already, as the raster's |
| Paths | `dom/canvas_path.zig`: building, curves to lines, how lines are thick, dashes, whether a point is inside | the raster has its own coverage and stroking; `canvas_path` keeps what a script asks (`isPointInPath`) and gives its commands to the raster as a path |
| SVG | `dom/svg_geometry.zig` knows each shape's outline and matrix; `css/svg_paint.zig` its paint. An SVG *file* in an `<img>` is drawn by the vendored nanosvg | a drawing in the page is written into the list as paths. The file goes on with nanosvg until the list can replace it, which then leaves the program |
| PNG | `kit/image_encoding/png.zig`, for canvases | the same file, made faster (section 6) |
| Letters' shapes | `html_layout/font_ink.zig` has a rectangle for each letter, `kit/sfnt` reads a font's widths, pairs and ligatures. Nobody reads an outline | `src/picture/glyphs` |

**Two things that a picture needs and Crane has not got:**
- *The outlines of the built-in fonts.* The layout measures with the widths of ten faces of Liberation and DejaVu; the letters themselves are not in the program. They have to be, or a picture has the wrong letters at the right
  places on every machine that has not got these fonts. All characters that the layout has widths of, in twelve faces (the ten and two italic ones): 2.0 MB, 1.15 MB deflated. Licences: SIL OFL 1.1 and Bitstream Vera, both allow it;
  the names of changed files have to be others (OFL's reserved names).
- *The pixels of background pictures.* A page asks for them as browsers do, and Crane drops their bytes and keeps no more than a size, and that only where a layout needs it. Keeping them would cost every page. So the first picture of a document asks for them again, from the cache first
  (`force-cache`), waits for them, and the document keeps them from then on. An `<img>` has its file's bytes already.

## 3. How the browsers do it, and what is published

| | What stands between layout and pixels | Pixels | A picture for a client | PDF |
|---|---|---|---|---|
| Chrome | PaintOps in chunks, with transforms, clips and effects in trees beside them (`platform/graphics/paint/README.md`, `cc/paint/paint_op.h`); sent to the GPU process op by op (`paint_op_writer.h`) | Skia, on the GPU, or on the CPU by analytic coverage (`SkScan_AAAPath.cpp`) | the compositor's own frame, copied; a page that is longer than the window is made as large for a moment (`page_handler.cc`) | Skia's PDF device draws the same ops (`printing/metafile_skia.cc`); pages of other processes are put together by a service |
| Firefox | a display list (`nsDisplayList.h`) made into WebRender's, one block of bytes (`webrender_api/src/display_list.rs`), sent to the GPU process | WebRender: its shaders on the GPU, or as SWGL on the CPU | each process records its own part and one draws them together (`gfx/ipc/CrossProcessPaint.cpp`) | recorded draw calls are played on Skia's PDF device (`PrintTargetSkPDF.cpp`); a JPEG goes in as it is |
| Safari | the layer tree paints into a graphics context (`RenderLayer.cpp`), which may be a display list (`displaylists/DisplayListItem.h`) or send each call to the GPU process | CoreGraphics, or Skia off Apple's systems | the layer tree painted into a bitmap | the same painting into a CoreGraphics PDF context |

All three have a list or a stream that both a raster and a PDF writer read, and all three can send it to another process. That is the shape here too.

**The list.** Blink's trees and Gecko's scroll and clip chains are there so that a page can scroll and animate without being painted again. Crane makes a picture when somebody asks and forgets it, so transforms and clips are commands that hold until their `pop`, as in WebKit, in Skia and in PDF itself.
Its entries are tables of one size without pointers, which neither of the three has: a list from a page's process (#691) is checked in one pass before anybody reads it.

**The raster.** Published ways to draw paths on a CPU without samples:
- *Exact area coverage by a sum along the row*: each edge adds its area to the pixels it crosses, and what is right of it follows from a running sum. FreeType's and AGG's cells, font-rs, Blend2D's analytic rasteriser.
- *Sparse strips*: only the tiles that edges cross are kept, with runs between them (Stampfl, "High-performance 2D graphics rendering on the CPU using sparse strips", ETH Zurich, 2025; Vello CPU). It is quick for large and complicated shapes, spreads over threads, and is a good form to cache. It says of itself that it has "a general weakness for small shape sizes".
- *Skia's analytic scan converter*, by trapezoids; *SWGL*, triangles with precomputed edges.
- Blend2D is the fastest of those that the thesis measures, in nearly every row, with the first way, and by making machine code for its inner loops.

**The choice: the first one, with a row's sum and a mask for each letter that is kept by letter, size and quarter of a pixel.** A page is rectangles on whole pixels, which need no raster at all, and small letters. A trial of 120 lines draws a page of 1280 by 720 with 400 boxes, 4,000 letters and six pictures of 160 by 120
in **25 million instructions**, about 2 ms: 4 for the boxes, 12 for the letters (3.5 million more to make 376 masks once), 10 for the pictures. **The PNG of it takes 920 million**, by the encoder that Crane has. So the raster is not where the time goes; it has to be small, right and easy to check, and the encoder has to become fast.
Sparse strips stay the way to go on if large drawings are slow one day: what goes in and out is the same.

No code is taken for it. (Vello is Apache-2.0 or MIT, Skia BSD: where a piece of theirs is worth having, it can be, with its source named. Blend2D is under the zlib licence, which our rule does not list, so it is read only. WebRender and WebKit's display lists are MPL and BSD/LGPL by file.)

**PDF.** Three ways: Skia's and CoreGraphics' devices, cairo's surface, or a writer of one's own. Skia is a library ten times as large as all of this. A PDF writer over the display list is small, because the list has PDF's own model: a stack of transforms and clips, fills, strokes, pictures, letters by glyph with their text beside them.

## 4. The seam

```
 boxes, styles            (e) kit/html_layout/paint.zig
      |                        asks the source for colours, backgrounds, pictures
      v
 display list             (a) src/picture/display_list      <- a host's own layout may write one
      |
      +---> pixels        (b) src/picture/raster, (g) glyphs ---> (d) PNG, JPEG, WebP
      +---> PDF           (c) src/picture/pdf
      +---> bytes         to another process (#691), to a host's renderer, to the judge
```

- **In the platform protocol (6.9)** two operations, both with the `layout` capability, both optional:
  `displayList(browser, document, ask: PictureAsk, allocator) ?DisplayList`: what the layout has to say of a picture; `ask` names the part of the page, the scale and whether it is for paper. The built-in layout answers it. `drawPage(browser, document, ask, allocator) ?Picture`: a host that has its own renderer gives the pixels
  at once, and then neither the list nor the raster runs. Null: Crane draws the list itself.
- **What the layout asks the source for** is one new optional read, `LayoutSource.paint(node, out)`: the colours, the backgrounds, the borders' styles and the shadows of a box, computed, asked of each box that is in the picture and kept by nobody. The layout's own `LayoutStyle` gets no colour. A source that leaves it null has boxes that are not painted.
- **Another process.** A list is bytes (`file.zig`) and `check` is what a stranger's has to pass. Pictures and fonts go in it; one that is sent again and again will want them by a key, which `Font.key` prepares. A frame that another process has is a `frame` command with an id, in whose place the browser's process draws that frame's list. The raster and the PDF writer run where the browser's process wants: they need nothing of the page.
- **The list's version** is a number in its file. Both ends are of one build; the number is for files that were kept.

## 5. The pieces

Each is a module that compiles and tests alone. Measured today, from the edit to the last test on one of our Linux machines: the display list 1.4 s, the plain drawer 5.7 s, the judge 0.4 s. (b), (c), (d) and (g) need (a) alone; so four people can begin at once.

| | Files | Imports | Done when |
|---|---|---|---|
| **(0) the judge** *(stands)* | `tools/picture_judge/` | (a), the plain drawer, later (b) | below |
| **(a) the display list** *(stands)* | `src/picture/display_list/` | `std` | below |
| **(b) the raster** | `src/picture/raster/` | (a), (g) | the ten samples have their pixels; 10,000 random lists are within 2 of 255 of the plain drawer's picture where no edge is, and within 20 at one; the trial's page in 40 million instructions at most; `draw(list, area, scale)` for a page and `Canvas` (fill, stroke, clip, image, glyphs, on a bitmap that is there) for a 2D context |
| **(g) the letters** | `src/picture/glyphs/`, `tools/fonts/` | `std`, `kit/sfnt`'s reading | outlines of TrueType, CFF and CFF2 with a variable font's settings; the built-in faces as small fonts made by a tool from the released files, with their sum checked; a character's glyph, in the page's font or a built-in one; masks by letter, size and quarter pixel, in at most 4 MB; every font of WPT and the page fonts of our saved sites read without an error; a font damaged at random ends nothing |
| **(c) the PDF writer** *(stands; the pages of a document do not yet)* | `src/picture/pdf/` | (a), (g) | the ten samples as one document, which two readers of others open and draw as the plain drawer does (the judge says so); `pdftotext` gives every text back; a font in it has the used letters alone; what PDF has not got (a projection, some filters) is a picture in it; links and the title are there |
| **(d) the encoders** | `src/platform/kit/image_encoding/`, `kit/image_codecs/` | the vendored libjpeg-turbo and libwebp | PNG in 150 million instructions at most for the trial's page, and no larger than today's by more than a tenth; JPEG and WebP with a quality, which `canvas.toBlob` gets too; each file read back by Crane's own decoder and by two others |
| **(e) the list from the boxes** | `kit/html_layout/paint*.zig`, `hit_test.zig`, `dom/layout_source.zig`, `platform/protocol.zig` | the browser | the judge's made pages as near to a browser as the browsers are to one another, group by group; `git diff` on a page that asks for no picture: no instruction more |
| **(f) the commands** | `devtools/domains/page.zig`, `devtools/mcp/tools/renderer.zig`, `tools/browser_cli.zig` | the browser | `Page.captureScreenshot` with every parameter, MCP's `take_screenshot` for a page, a full page and an element, `crane --screenshot`, `Page.printToPDF`; until (e) stands, with a sample list |

**Who takes what.** Four agents: one (b), one (g), one (c), one (d) and then (f). I keep (0), (a) and (e): it is the box tree's part, and the only one that waits for nobody but me. Where (b) or (g) is late, (e) draws with the plain drawer, slowly; where (c) is late, nothing waits.

**The ten lists made by hand** (`samples.zig`): boxes, borders, letters, pictures, clips, transforms, gradients, tiles, sheets, shadows. Each says which pixels are sure in it, and the plain drawer has all 144 of them.

**The judge.** `picture_judge references` takes a folder of pages through Chrome's and Firefox's own command lines and through a program with a WebKit view for Safari, once, and keeps the pictures outside the repository; 257 made pages, one feature of CSS or HTML each, took 90 seconds in two browsers. `picture_judge score` says of each page in seconds how far Crane's picture is from the nearest browser: the share of what is on the page that is *off*, with a picture of where.
A pixel is off when its colour is none that the other picture has right there or right beside it, so that a letter's grey edge is not, and a missing letter is. Chrome and Firefox are 7.9 of 100 from one another over the 257 pages, 16 on a line of plain text, 0.04 on a border in four colours; a page is good when Crane is as near to one of them as they are to one another.
It takes the browser, or display lists alone (`--lists`), so that the raster can be judged without one.

## 6. The steps, and what each costs

Instructions are for a page of 1280 by 720 with 400 boxes and 4,000 letters. What is measured says so; the rest is expected.

| Step | Has | Instructions | Memory while it is made |
|---|---|---|---|
| 1. **The window as PNG** | backgrounds, borders, text, pictures, round corners, clips by `overflow`; `Page.captureScreenshot`, MCP, `crane --screenshot` | list 10 million, raster 25 million (measured), PNG 150 million (920 today, measured) | 3.7 MB of pixels, 0.5 MB of list, at most 4 MB of letters |
| 2. **More of it** | the full page, a clip, an element, a scale; JPEG, WebP; a page longer than 16,384 pixels in bands | by its area | the pixels; a band of 1 MB where the file can be written as it is made |
| 3. **Effects** | transforms, gradients, opacity, shadows, clip paths, filters, blending, masks, `border-image` | a sheet costs its area three times | a sheet each, of its own size |
| 4. **Drawings, and canvases** | `<svg>` in the page; the 2D context draws with the raster | | none beside the canvas |
| 5. **PDF** | pages, letters that can be marked and copied, fonts with their used letters, links | list and 5 million | the file |
| 6. **Print's own rules** | `@page`, margins, page counters, breaks as print has them: the 453 print reftests | | |

**Step 1 in its parts**, for (e): colours and boxes; borders; text; pictures and backgrounds; what stands in a control; list markers and generated text; the canvas's background that comes from `body`; frames. After each the judge has a group of its pages to say yes to, and the reftests of that kind can be run.
The reftests themselves come right after step 1: the runner opens the page, takes a picture, and compares it with the reference's, with the test's own `fuzzy` allowance. They count from then on as every other test does.

**PDF's pages.** The layout has columns, with everything that a break needs (`columns.zig`: orphans, widows, `break-inside`, tables' heads). A page is a column as high as the paper; the pages are the columns. That is the first version of step 5, and why step 6 is one of its own.

**Tests of our own.** The judge's made pages in one test, a picture each, held to the numbers that they had (a page may not get worse); a few pictures kept as files where the shape matters and no browser is there to ask. Not hundreds of golden files: they would all change with the first repair of a letter's edge.

## 7. What it costs who asks for no picture

- **Instructions: none.** The painting order is made only when somebody asks for a point or a picture, as today. The layout keeps nothing more. The new reads are called by a picture alone. (e)'s gate is the instruction count of a page without one.
- **Memory: none.** No glyph, no list, no mask before the first picture; the pixels go with the answer, and the letters' masks after a rest, as a layout's boxes do. A document that had a picture keeps its background files.
- **The program:** 111.4 MB today without debug information, on x86-64 Linux. The built-in letters add 1.58 MB (fourteen faces; measured), the raster, the list and the PDF writer about 0.5 MB and the two encoders about 0.4 MB (both expected, not measured): **2.5 MB, or 2 in 100.** A build without the capability has none of it (`-Dplatform-without=page_pictures`).

## 8. The dates

- **The window as PNG by the evening of December 30: yes,** if (b) and (g) have an agent today or tomorrow. The trial of the raster took an hour, the plain drawer forty minutes, and the letters it drew are right. What can go wrong is (e): there are many small things in a page. So the date is for boxes, borders, text and pictures of ordinary pages, not for every made page of the judge.
- **Full page, clip, JPEG and WebP on December 31: yes,** they are small.
- **A PDF with text that can be copied by January 2: yes for the text, no for all of print.** One long page, or pages cut as columns are, are possible by then. `@page`, margins and page counters are not, and nor is a PDF that passes the print reftests: those I would not promise before January 8.
- **The reftests** can run on December 31. I would put that before the effects: 11,567 of them are waiting for nothing else, and each group that fails says what to do next.

## 9. Questions for the integrator

1. The built-in fonts in the program: 1.15 MB for twelve faces, or 0.5 MB for the seven of Liberation, with DejaVu's letters missing on a machine without them? (I would take the twelve.)
2. The reftests' place in the count: 29,416 tests beside the 1.99 million subtests change nothing in the headline. A line of their own on the site?
3. `crane --screenshot=<file>` as the command line's name, as in Chrome and Firefox?
