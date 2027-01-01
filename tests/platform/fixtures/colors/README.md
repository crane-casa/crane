# Pictures that say their colours (GitHub #2011)

Each is 16 by 16 pixels of one colour, 234, 51, 35 in Display P3, which is sRGB's own red.

| Fixture | Says so by | Made with |
|---|---|---|
| profile.png, profile.jpg, profile.webp | an ICC profile of version 4: the primaries of CSS Color 4 10.3 as `rXYZ`, `gXYZ`, `bXYZ`, and sRGB's curve (`para`, function 3). It is `display_p3_profile` of src/platform/kit/image_colors. | Pillow 12.0.0 (libpng, libjpeg-turbo, libwebp): `icc_profile=`, quality 95 without subsampling, and 90 |
| numbers.png | the chunk `cICP` alone: 12, 13, 0, 1 (H.273) | Pillow, and the chunk set in behind IHDR |
| numbers.avif | `colr` `nclx` alone: 12, 13, 6 | `avifenc --cicp 12/13/6 -q 95 -y 444` |

macOS's `sips` and LittleCMS (Pillow's ImageCms) both make 255, 0, 0 in sRGB of `profile.png` and `profile.webp`.

# Pictures whose profile has a table (GitHub #2437)

Each is 16 by 16 pixels of one colour, by a profile of version 2 or 4 that was put together byte by byte in Python after ICC.1:2022 10.10 to 10.12, and has `A2B0` and no curves of its own. The colour that
each says was counted in Python too, from the profile's bytes.

| Fixture | Numbers in the file | Table | In sRGB |
|---|---|---|---|
| inks.jpg | 200, 60, 20, 40 of cyan, magenta, yellow and black, with Adobe's marker | `mft2`, Lab, 2 points a side, input curves of three numbers | 83, 118, 155 |
| table-8.png | 200, 100, 50 | `mft1`, Lab, 3 points a side | 129, 66, 179 |
| table-16.png | 200, 100, 50 | `mft2`, Lab, 3 points a side, output curves of three numbers | 118, 58, 170; in Display P3 110, 61, 164 |
| table-curves.png | 200, 100, 50 | `mAB `, XYZ, 2 points a side, which make the red the blue; sRGB's curves; the matrix of sRGB | 50, 100, 200 |

Made with Pillow 12.0.0. Chrome 160 and Firefox 162 have 129, 66, 179 and 116, 58, 170 (they read the lightness of `mft2` as version 4 has it) and 50, 100, 200 for the three in RGB, whose tables Safari 27.3 passes
over. For the inks Chrome has 91, 116, 147, Safari 33, 126, 160, and Firefox the plain formula's 46, 164, 198.
