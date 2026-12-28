# The picture of a page

What it is, its parts, its steps: [docs/research/screenshots-and-pdf.md](../../docs/research/screenshots-and-pdf.md) (GitHub #717). `AGENTS.md` at the root is the rulebook;
this file says what is particular here. The parts stand by themselves so far: nothing in Crane uses them, and what this file says of `paint.zig`, `box_paint.zig`, `page_picture.zig` and `--screenshot`
is how they will be used.

- **Every part compiles and tests alone, in seconds, without the browser, the engine or the bindings.** A part imports `std`, `invariant` and the parts before it in build.zig's `picture_parts`, and nothing
  else: a new one is a line there.
  `zig build picture-test -j2` runs them all, `zig build picture-test-display_list -j2` one.
- **Quicker still**, on the machine where you compile, from the repository's root (one part, with its imports by hand):

  ```
  zig test --dep display_list --dep glyphs -Mroot=src/picture/plain/root.zig --dep invariant -Mdisplay_list=src/picture/display_list/root.zig --dep invariant -Mglyphs=src/picture/glyphs/root.zig -Minvariant=src/base/invariant.zig
  ```

- **Who writes the list**: the renderer walks the boxes (`src/platform/kit/html_layout/paint.zig`), and what is seen of each box comes from `src/dom/box_paint.zig`, which reads the styles and has `box/` make the
  commands. `box/` knows CSS values and nothing of a document, so its tests make a style from a line of CSS: `zig build picture-test-box -j2`. It is no part of `picture_parts`, for it needs the module `css`.
- **Who draws it**: `raster/`, for everything that a person or an agent gets (`src/html/page_picture.zig` `pixels`).
- **The list is the contract** (`display_list/root.zig`). A change of it is a change for everybody: ask first, raise `file.version`, and let the plain drawer, the lines of text and a sample say it too.
- **The plain drawer is what is right** (`plain/`): slow, short, written as the specifications say. A part that draws is held to it, on the ten samples and on random lists. Where the two differ, find out which is wrong before you change either.
- **A list may come from a stranger.** `check` stands between a file and everybody else; who reads a checked list asks nothing twice. A font's bytes and a picture's are a stranger's always.
- **The judge says whether a change is better**: `zig build picture-judge`, then `picture_judge score --references=<folder>` (`tools/picture_judge/main.zig` has the rest). A number that got worse is a reason to stop.
- **The list of a real page**: `crane --screenshot=<file>.cdl <address>` in a Debug build writes it, and `picture_judge draw` reads it.
- `CRANE_PICTURES=<folder>` before the plain drawer's tests has them write the ten samples as pictures. Look at them.
