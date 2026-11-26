# Vendored libraries

Single-header libraries, copied unmodified.  Ember compiles each
implementation once, in `../image_io.h` (host code); nothing else
defines the `*_IMPLEMENTATION` macros.  To update one, fetch the
new files from the source at the new tag or commit, change the pin here, and
run `tests/io_test.cu`.

## stb_image.h, stb_image_write.h

- Source: https://github.com/nothings/stb
- Pinned to commit `6b5799bae8a1fe3792691ef4b72ae26434c3e799`
  (2026-11-19; stb has no release tags).
  `stb_image.h` reports v2.34, `stb_image_write.h` v1.19.
- Licence: dual, MIT or public domain (Unlicense), at your choice;
  the text is at the end of each file.
- Used for: reading `.png` and `.jpg` textures, writing `.png`
  output, and the zlib inflate/deflate that tinyexr calls.

## tinyexr.h (with exr_reader.hh, streamreader.hh)

- Source: https://github.com/syoyo/tinyexr
- Pinned to tag `v3.4.0` (2026-11-07), commit
  `9b565f64599fe25accf6ba41245c07587c4fa7f4`.
- Licence: BSD 3-Clause (Syoyo Fujita and contributors), in the
  header of the file.  It carries some OpenEXR code under the ILM
  BSD 3-Clause licence, quoted in the same header.  The full licence
  text is `LICENSE` at the pinned tag.
- Used for: writing and reading `.exr` (half float, ZIP).
- Compression backend: `TINYEXR_USE_STB_ZLIB=1` with
  `TINYEXR_USE_MINIZ=0`, so zlib comes from the stb files above and
  there is no miniz.  `exr_reader.hh` and `streamreader.hh` are
  included by `tinyexr.h` at that tag, so they come along.

## Checksums (sha256)

    dfc2aadda6295f67f677587773f25e5bf8c8ad427ed0db7c518525c91e72e020  stb_image.h
    5d89edc8bffd848f3e138b2a1dbec67aadbed591894bde16ade7c83dc233af9b  stb_image_write.h
    b1d33ca1350d64e2b9a199614991cffd45d7982ff3d68f107020a1230bde38ec  tinyexr.h
    9e0bfef0487b9c3082165b2a637c75ef91d9fcc4aa55a5f32eb97f77db19f99b  exr_reader.hh
    81f2d1502930ca9ca9957e7607c2a7924d3ef2fe4b08b1a4001245dc6d3fefb6  streamreader.hh
