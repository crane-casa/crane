# /performance/'s social cards

`card.zig` renders two `card.png` (1200x630, og:image and twitter:image): the live page's (`performance/index.html`,
`renderBars`) and the archived macOS series' (`performance/macos/index.html`, `render`). What does not change from round
to round is a picture drawn once from `source.html` in the WPT site's faces (`../../wpt_site/assets/fonts/`); the numbers
and the bars are drawn onto it by the tool. Nothing in the build runs Chrome.

| File | What it is |
|------|------------|
| `base-linux.png` | 1200x630, `source.html?linux`: the live card without what a round says - the title, the headings of its two bar charts, "a typical page", the five browsers' names in the page's order, footer. The tool draws the bars, the line they stand on, their numbers, the round ("Round 26L", right-aligned) and the number of tests |
| `atlas-linux.png` | 832x640, grey, `source.html?linux-atlas`: that card's glyphs, black on white - Public Sans's tabular digits, point, comma, "s" and "L", and the words "MB", "test", "tests", "Round" as one glyph each - in four cuts (700 and 500 at 25 px, 500 at 24 px, 400 at 22 px), each cut in four rows: a glyph starts at the nearest quarter of a pixel |
| `base.png` | 1200x630, `source.html`: the archived card without its numbers - title, the common-set line ("Geometric means over the" N "workloads every browser ran"; N composited at `common_right`), "Round", the progress line ("Since round 0:", time and memory, their `%` signs), the five browser columns (Chrome, Firefox, Safari, Lightpanda, Ladybird), the two rows and their `%` signs, footer. Its digits are the WPT site's (`tools/wpt_site/card/atlas.png`, its cuts and advances in `tools/wpt_site/card.zig`) |
| `source.html` | the page they are drawn from; `source.html?linux-metrics` writes the glyphs' advances, which are the `Cut`s in `card.zig` |

The positions in `source.html` are constants of `card.zig`: change them together. For the live card: `CHART_X`, `ROW_0`,
`ROW` and `CHART_TITLE_BASELINE` are `chart_x`, `row_0`, `row_height` and `chart_title_baseline`; `GLYPHS`, `cellWidth`,
`CELL_H`, `ORIGIN`, `BASELINE` and `PHASES` are `glyphs`, `cellWidth`, `cell_height`, `cell_origin`, `cell_baseline` and
`phases`; the metrics' `tests_x` is `tests_x`. For the archived one: `COLUMN_RIGHT`, `TIME_BASELINE`, `MEMORY_BASELINE`,
`SINCE_TIME_RIGHT`, `SINCE_MEMORY_RIGHT`, `ROUND_BASELINE` and "Round"'s end are `column_right`, `time_baseline`,
`memory_baseline`, `since_time_right`, `since_memory_right`, `round_baseline` and `round_x`; also `common_right` and
`common_baseline`. `zig build perf-bench-test` checks that each figure lands where its place is and that every glyph has
ink.

## Remaking them

On a pool Mac, never on the Mac that people work at; the page needs its fonts beside it, so copy `tools/perf_bench/card/`
and `tools/wpt_site/assets/fonts/` with their paths. From the copy of `tools/`:

```bash
C="$HOME/crane-browsers/chrome-160.0.8195.19/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing"
F="--headless=new --disable-gpu --hide-scrollbars --allow-file-access-from-files --force-device-scale-factor=1 --virtual-time-budget=5000 --user-data-dir=$PWD/card-prof"
U="file://$PWD/perf_bench/card/source.html"
shot() { perl -e 'alarm 60; exec @ARGV' "$C" $F --window-size="$2" --screenshot="$PWD/$1.png" "$U$3"; }
shot base 1200,720 "" && shot base-linux 1200,720 "?linux" && shot atlas-linux 832,740 "?linux-atlas"
perl -e 'alarm 60; exec @ARGV' "$C" $F --dump-dom "$U?linux-metrics" | grep -o '<pre id="metrics">[^<]*'
rm -rf card-prof
```

Then crop each to its size (a capture at exactly the page's height can lose its bottom rows) and take out what the
decoder does not read; the atlas as 8-bit grey:

```bash
magick base-linux.png -crop 1200x630+0+0 +repage -strip -define png:color-type=2 perf_bench/card/base-linux.png   # base.png the same
magick atlas-linux.png -crop 832x640+0+0 +repage -strip -colorspace Gray -define png:color-type=0 -define png:bit-depth=8 perf_bench/card/atlas-linux.png
```

`alarm`: headless Chrome may write its picture and never exit. Open the images before committing them: a capture taken
before the fonts load shows a fallback face.

- 2026-11-05: `base.png`, Google Chrome 156 on macOS; 2026-11-06 the progress line, 2026-11-25 the fifth column
  (Ladybird), 2026-11-29 the common-set line.
- 2026-12-17: the footer's address, when the GitHub organization was renamed (Google Chrome for Testing 157.0.8103.78):
  rows 0-559 pixel for pixel what they were.
- 2026-12-23: `base-linux.png` and `atlas-linux.png` for the live page's bar charts (GitHub #1057), Google Chrome for
  Testing 160.0.8195.19; `base.png`, drawn again from the changed `source.html`, came out pixel for pixel the same.
