# WebP fixtures (GitHub #171)

Each `<name>.webp` was made with the tools of libwebp 1.6.0 from a small picture, and each `<name>.png`
beside it is what Chrome 160.0.8195.19 (headless, x86-64 Linux) gives for it: of a picture without
transparency the pixels that a 2D canvas reads, of one with it the pixels of `ImageDecoder` with
`premultiplyAlpha: "none"`, which no premultiplication has rounded. libwebp's own `dwebp` gives the same.
`chrome-answers.txt` is what an `<img>` of that Chrome says of eleven of them, cut at every length and with
each byte damaged (`tests/platform/img171_picture_checks.zig` reads it). Chrome 160 has libwebp 68dd1c30, Crane the
commit that Chromium's main has (`build.zig.zon`). Both versions' demuxers, asked with the same 12,401 files, give
Chrome 160's answers and Crane's; they differ in 45, where the table has the newer one's:

- `extended`, cut at 78 to 82: no size, until the bytes that say how large the picture itself is are there;
- `animated` and `animated-first-smaller`, with one of the four bytes damaged that name the picture's chunk in one of
  their frames: no picture (an animation with a frame that has nothing in it), where the older one leaves the frame empty.

The pictures, RGB or RGBA, 8 bits a sample (`clamp` is to 0..255 and drops the fraction):

| Name | Size | Pixel at x, y |
|---|---|---|
| soft | 37 x 23 | (230, 30, 40) where 8 <= x < 17 and 5 <= y < 12, else clamp(128 + 90 sin(x/5) + 30 cos(y/3)), clamp(40 + 6x - 2y), clamp(220 - 7y + 20 sin((x+y)/4)) |
| soft-alpha | 37 x 23 | soft, with an alpha of clamp((9x + 5y) mod 296) |
| few | 37 x 23 | one of red, (0, 128, 0), blue at an alpha of 128 and nothing, by (x/5 + y/4) mod 4 in whole numbers |
| two | 19 x 11 | (10, 20, 200) where x + y is a multiple of 3, else (250, 200, 10) |
| one | 1 x 1 | (12, 200, 77) |
| large | 129 x 70 | soft's rule |
| frame-a | 20 x 14 | soft at x + 9, y + 3 |
| frame-b | 20 x 14 | soft at y + 9, x + 3, with an alpha of 90 where x <= 6 |

| Fixture | Command |
|---|---|
| lossy | `cwebp -q 80 soft.png` |
| lossy-1x1 | `cwebp -q 80 one.png` |
| lossy-129x70 | `cwebp -q 60 -segments 4 -sns 80 -f 60 large.png` |
| lossy-simple-filter | `cwebp -q 60 -partition_limit 0 -m 6 -f 40 -nostrong large.png` |
| lossy-alpha | `cwebp -q 80 -exact soft-alpha.png` |
| lossy-alpha-raw | `cwebp -q 80 -exact -alpha_method 0 -alpha_filter none soft-alpha.png` |
| lossy-alpha-raw-filtered | `cwebp -q 80 -exact -alpha_method 0 -alpha_filter best soft-alpha.png` |
| lossy-alpha-levels | `cwebp -q 80 -exact -alpha_q 30 -alpha_filter best soft-alpha.png` |
| lossless | `cwebp -lossless soft.png` |
| lossless-129x70 | `cwebp -lossless -m 6 -z 9 large.png` |
| lossless-alpha | `cwebp -lossless -exact soft-alpha.png` |
| lossless-palette | `cwebp -lossless -exact few.png` |
| lossless-two-colors | `cwebp -lossless two.png` |
| lossless-1x1 | `cwebp -lossless one.png` |
| extended | lossless-alpha, then `webpmux -set icc` with the text "no profile that a browser reads", `-set exif` with "Exif" and two zeros, `-set xmp` with `<x:xmpmeta/>` |
| animated | c is `cwebp -q 80 soft.png`, a `cwebp -q 80 frame-a.png`, b `cwebp -lossless -exact frame-b.png`: `webpmux -frame c.webp +100+0+0+0-b -frame a.webp +50+4+2+1+b -frame b.webp +70+10+6+0+b -loop 3 -bgcolor 255,10,20,30` |
| animated-first-smaller | `webpmux -frame b.webp +70+6+4+0-b -frame c.webp +100+0+0+0-b -loop 0 -bgcolor 255,10,20,30` |
