# AVIF fixtures (GitHub #171)

Each `<name>.avif` was made with `avifenc` of libavif 1.4.1 (libaom 3.13.3) from a small picture, and each
`<name>.png` beside it is what Chrome 160.0.8195.19 (headless, x86-64 Linux) gives for it: of a picture without
transparency the pixels that a 2D canvas reads, of one with it the pixels of `ImageDecoder` with
`premultiplyAlpha: "none"`, which no premultiplication has rounded, turned as the picture is (an `ImageDecoder`
does not turn them; the canvas's opacity says how they lie). `chrome-answers.txt` is what an `<img>` of that Chrome
says of seven of them, cut at every length and with each byte damaged
(`tests/platform/img171_picture_checks.zig` reads it). One of its 19,222 answers is Crane's: `no-colors.avif` with the
highest bit of byte 116 turned, whose picture seems to begin 128 bytes later and to end after the file. Of a file with
no word on its colours Chrome looks for the AV1 data's own, further and further into them while it does not find them,
and here comes to the end of the file: an `error` event. Crane asks for the first 64 bytes and lets the decoder look, so
the picture has its size and nothing drawn, as every other one whose data are damaged.

The pictures, 8 bits a sample (`clamp` is to 0..255 and drops the fraction). `soft`, `soft-alpha`, `large` and `one`
are those of [the WebP fixtures](../webp/README.md); the others:

| Name | Size | Pixel at x, y |
|---|---|---|
| shifted, shifted-alpha | 37 x 23 | soft, soft-alpha at x + 3, y + 1 |
| wide | 200 x 150 | soft at x/2, y/3 + x/9 in whole numbers |
| wide-alpha | 200 x 150 | wide, with an alpha of (x + 2y) mod 256 |

Every command begins `avifenc -j 1 -s 6`.

| Fixture | The rest of the command |
|---|---|
| 420, 422, 444, grey | `-q 70 -y 420` (`422`, `444`, `400`) `soft.png` |
| 420-129x70 | `-q 50 -y 420 large.png` |
| 420-1x1 | `-q 70 -y 420 one.png` |
| 420-10 to grey-12 | `-q 70 -d 10` (`12`) `-y 420` (`422`, `444`, `400`) `soft.png` |
| tiles | `-q 50 -y 420 --tilecolslog2 1 --tilerowslog2 1 wide.png` |
| limited, limited-10, grey-limited | `-q 70 -y 420 -r limited`, `-q 70 -d 10 -y 444 -r limited`, `-q 70 -y 400 -r limited`, each of `soft.png` |
| bt709, bt709-limited | `-q 70 -y 444 --cicp 1/13/1`, `-q 70 -y 420 -r limited --cicp 1/13/1`, of `soft.png` |
| bt2020, bt2020-limited | `-q 70 -y 444 --cicp 1/13/9`, `-q 70 -d 10 -y 420 -r limited --cicp 1/13/9`, of `soft.png` |
| smpte240, ycgco | `-q 70 -y 444 --cicp 1/13/7` (`1/13/8`) `soft.png` |
| lossless, identity-10 | `--lossless`, `-q 90 -d 10 -y 444 --cicp 1/13/0`, of `soft.png` |
| no-colors | 420, with the type of its `colr` box made `free` |
| alpha, alpha-10, alpha-12, alpha-grey | `-q 70 --qalpha 80 -y 420`, `-d 10 -y 444`, `-d 12 -y 420`, `-y 400`, of `soft-alpha.png` |
| alpha-premultiplied | `-q 90 --qalpha 100 -y 444 -p soft-alpha.png` |
| grid, grid-444, grid-alpha | `-q 40 -y 420 --grid 2x2 wide.png`, `-q 40 -y 444 -d 10 --grid 3x1 wide.png`, `-q 40 --qalpha 40 -y 420 --grid 2x1 wide-alpha.png` |
| turned-1, turned-2, turned-3 | `-q 70 -y 420 --irot 1` (`2`, `3`) `soft.png` |
| mirrored-0, mirrored-1, turned-mirrored | `-q 70 -y 420` with `--imir 0`, `--imir 1`, `--irot 1 --imir 0`, of `soft.png` |
| cut, cut-inside | `-q 70 -y 420 --crop 0,0,22,12` (`4,2,22,12`) `soft.png` |
| cut-turned | `-q 70 -y 444 --crop 0,0,21,13 --irot 3 --imir 1 soft-alpha.png` |
| sequence | `-q 60 -y 420 --fps 10 soft.png shifted.png soft.png` |
| sequence-alpha | `-q 60 --qalpha 60 -y 420 --fps 10 soft-alpha.png shifted-alpha.png` |
| layers | `-q 60 -y 420 --progressive large.png` |
| extended | `-q 70 -y 420 --clli 400,100 --pasp 1,1 soft-alpha.png`, with `--exif` of "II*", a zero, 8 as four bytes, and six zeros, and `--xmp` of `<x:xmpmeta/>` |
| grain | `-q 50 -y 420 -a film-grain-test=1 large.png` |
