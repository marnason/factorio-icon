# Factorio icon

This repository builds `src/factorio-wheel.png` into a PNG-backed Windows icon
containing 26 resolutions from 16x16 through 256x256.

## Included sizes

Microsoft explains that Windows looks for an exact icon-size match before
scaling down the next larger image. To minimize that scaling, the generated ICO
includes every distinct pixel size in Microsoft's [Windows 11 icon scaling
table](https://learn.microsoft.com/en-us/windows/apps/design/iconography/app-icon-construction):
16, 20, 24, 30, 32, 36, 40, 48, 60, 64, 72, 80, 96, and 256 pixels.

It also includes 28, 42, 56, 84, 100, 120, 125, 128, 144, 150, 192, and 200 pixel
images for additional size coverage.

## Build

Lua 5.5 is the only requirement. On Ubuntu 26.04, install it with
`sudo apt install lua5.5`. Then build the icon from the repository root with:

```sh
lua5.5 build.lua
```

The generated file is `dist/factorio.ico`. The `dist` directory is ignored
because GitHub Actions rebuilds the icon before publishing it.

`build.lua` uses only the Lua standard library. It decodes the source PNG, resizes
it with a Lanczos3 filter, compresses each size as a PNG, and writes the ICO
container. The resizing follows the arithmetic of libvips, so the pixels are
identical to those Sharp produces. Before saving, the script decodes every PNG it
made and stops if any pixel differs.

## Releases

Every successful push to the repository's default branch creates a stable
GitHub Release. Its tag is based on the workflow run ID and its downloadable
asset is named `factorio.ico`.
