# Pictures that say their colours (GitHub #2011)

Each is 16 by 16 pixels of one colour, 234, 51, 35 in Display P3, which is sRGB's own red.

| Fixture | Says so by | Made with |
|---|---|---|
| profile.png, profile.jpg, profile.webp | an ICC profile of version 4: the primaries of CSS Color 4 10.3 as `rXYZ`, `gXYZ`, `bXYZ`, and sRGB's curve (`para`, function 3). It is `display_p3_profile` of src/platform/kit/image_colors. | Pillow 12.0.0 (libpng, libjpeg-turbo, libwebp): `icc_profile=`, quality 95 without subsampling, and 90 |
| numbers.png | the chunk `cICP` alone: 12, 13, 0, 1 (H.273) | Pillow, and the chunk set in behind IHDR |
| numbers.avif | `colr` `nclx` alone: 12, 13, 6 | `avifenc --cicp 12/13/6 -q 95 -y 444` |

macOS's `sips` and LittleCMS (Pillow's ImageCms) both make 255, 0, 0 in sRGB of `profile.png` and `profile.webp`.
