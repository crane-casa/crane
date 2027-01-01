# The picture of a page

What it is, its parts, its steps: [docs/research/screenshots-and-pdf.md](../../docs/research/screenshots-and-pdf.md) (GitHub #717). `AGENTS.md` at the root is the rulebook;
this file says what is particular here.

- **Every part compiles and tests alone, in seconds, without the browser, the engine or the bindings.** A part imports `std`, `invariant` and the parts before it in build.zig's `picture_parts`, and nothing
  else: a new one is a line there.
  `zig build picture-test -j2` runs them all, `zig build picture-test-display_list -j2` one. `-Dspec=html` has them beside the html tests, and no other directory's run does.
- **Quicker still**, on the machine where you compile, from the repository's root (one part, with its imports by hand):

  ```
  zig test --dep display_list --dep glyphs -Mroot=src/picture/plain/root.zig --dep invariant -Mdisplay_list=src/picture/display_list/root.zig --dep invariant -Mglyphs=src/picture/glyphs/root.zig -Minvariant=src/base/invariant.zig
  ```

- **Who writes the list**: the renderer walks the boxes (`src/platform/kit/html_layout/paint.zig`), and what is seen of each box comes from `src/dom/box_paint.zig`, which reads the styles and has `box/` make the
  commands. `box/` knows CSS values and nothing of a document, so its tests make a style from a line of CSS: `zig build picture-test-box -j2`. It is no part of `picture_parts`, for it needs the module `css`.
- **Who draws it**: `raster/`, for everything that a person or an agent gets (`src/html/page_picture.zig` `pixels`).
- **Who writes a document of it**: `pdf/`, a list as pages with letters that can be marked and copied, and links. A reader of our own proves little, so ask other people's: `picture_judge pdf --out=a.pdf
  --pictures=<folder>` writes the samples, or any lists, and beside them how each has to look; poppler (`pdftoppm -r 96`, `pdftotext`), PDFium and Apple's (Preview) then have to show that, and qpdf and Ghostscript to
  find nothing wrong. Three things that a reader does not say and shows wrong are written at their code: a mask whose box does not begin at 0, a mask in a form that is no group, and sharp pictures made larger.
- **The list is the contract** (`display_list/root.zig`). A change of it is a change for everybody: ask first, raise `file.version`, and let the plain drawer, the lines of text and a sample say it too.
- **The plain drawer is what is right** (`plain/`): slow, short, written as the specifications say. A part that draws is held to it, on the ten samples and on random lists. Where the two differ, find out which is wrong before you change either.
- **A list may come from a stranger.** `check` stands between a file and everybody else; who reads a checked list asks nothing twice. A font's bytes and a picture's are a stranger's always.
- **The judge says whether a change is better**: `zig build picture-judge`, then `picture_judge score --references=<folder>` (`tools/picture_judge/main.zig` has the rest). A number that got worse is a reason to stop.
- **The list of a real page**: `crane --screenshot=<file>.cdl <address>` in a Debug build writes it, and `picture_judge draw` reads it.
- `CRANE_PICTURES=<folder>` before the plain drawer's tests has them write the ten samples as pictures. Look at them.
