// image_io.h - Ember's image files, and the one place the single-header libraries in third_party/ are
// compiled (see third_party/VENDOR.md).  Host code only; a Scene is one translation unit, and run.h
// includes this, so each implementation is built exactly once there.  Do not define the *_IMPLEMENTATION
// macros of stb_image, stb_image_write or tinyexr anywhere else: include this header instead.
//   loadTexture   .png .jpg (stb_image) and binary .ppm -> 8-bit rgb, row 0 at the top
//   loadHDRI      .exr (tinyexr) or Radiance .hdr (stbi_loadf) -> linear float rgb, top row first
//   writePNG      8-bit rgb, top row first
//   writeEXR      linear float rgb, top row first, stored as half floats (ZIP)
// tinyexr takes its zlib from stb (TINYEXR_USE_STB_ZLIB), so there is no separate miniz.
#pragma once
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <strings.h>

#if defined(__GNUC__) || defined(__clang__)
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wunused-function"
#pragma GCC diagnostic ignored "-Wunused-parameter"
#pragma GCC diagnostic ignored "-Wmissing-field-initializers"
#pragma GCC diagnostic ignored "-Wimplicit-fallthrough"
#endif
#define STB_IMAGE_IMPLEMENTATION
#include "third_party/stb_image.h"
#define STB_IMAGE_WRITE_IMPLEMENTATION
#include "third_party/stb_image_write.h"
#define TINYEXR_USE_MINIZ 0
#define TINYEXR_USE_STB_ZLIB 1
#define TINYEXR_IMPLEMENTATION
#include "third_party/tinyexr.h"
#if defined(__GNUC__) || defined(__clang__)
#pragma GCC diagnostic pop
#endif

namespace ember {

inline bool hasExt(const std::string& s, const char* e) { size_t n = strlen(e); return s.size() >= n && !strcasecmp(s.c_str() + s.size() - n, e); }

// rgb: w*h*3 bytes, row 0 at the top.  A binary .ppm is read here (not by stb) so a texture's bytes are exactly
// what they always were; everything else goes through stb_image (alpha is dropped, grey becomes rgb).
inline bool loadTexture(const std::string& path, int& w, int& h, std::vector<unsigned char>& rgb) {
  if (hasExt(path, ".ppm")) {
    FILE* f = fopen(path.c_str(), "rb"); int mx;
    if (!f || fscanf(f, "P6 %d %d %d", &w, &h, &mx) != 3) { if (f) fclose(f); return false; }
    fgetc(f);
    rgb.resize((size_t)w * h * 3);
    bool ok = fread(rgb.data(), 1, rgb.size(), f) == rgb.size();
    fclose(f); return ok;
  }
  int n; unsigned char* p = stbi_load(path.c_str(), &w, &h, &n, 3);
  if (!p) return false;
  rgb.assign(p, p + (size_t)w * h * 3); stbi_image_free(p); return true;
}
// linear float rgb, w*h*3, top row first; negative and non-finite values become 0
inline bool loadHDRI(const std::string& path, int& w, int& h, std::vector<float>& rgb) {
  const float* src = nullptr; float* exr = nullptr; float* hdr = nullptr; int stride = 3;
  if (hasExt(path, ".exr")) {
    const char* err = nullptr;
    if (LoadEXR(&exr, &w, &h, path.c_str(), &err) != TINYEXR_SUCCESS) { fprintf(stderr, "cannot read %s: %s\n", path.c_str(), err ? err : "?"); if (err) FreeEXRErrorMessage(err); return false; }
    src = exr; stride = 4;   // LoadEXR gives rgba
  } else {
    int n; hdr = stbi_loadf(path.c_str(), &w, &h, &n, 3);
    if (!hdr) { fprintf(stderr, "cannot read %s: %s\n", path.c_str(), stbi_failure_reason()); return false; }
    src = hdr;
  }
  rgb.resize((size_t)w * h * 3);
  for (size_t i = 0; i < (size_t)w * h; i++) for (int c = 0; c < 3; c++) { float v = src[i * stride + c]; rgb[i * 3 + c] = v > 0 && v < 3e38f ? v : 0.0f; }
  if (exr) free(exr);
  if (hdr) stbi_image_free(hdr);
  return true;
}
inline bool writePNG(const std::string& path, const unsigned char* rgb, int w, int h) {
  if (!stbi_write_png(path.c_str(), w, h, 3, rgb, w * 3)) { fprintf(stderr, "cannot write %s\n", path.c_str()); return false; }
  return true;
}
inline bool writeEXR(const std::string& path, const float* rgb, int w, int h) {
  const char* err = nullptr;
  if (SaveEXR(rgb, w, h, 3, 1, path.c_str(), &err) != TINYEXR_SUCCESS) { fprintf(stderr, "cannot write %s: %s\n", path.c_str(), err ? err : "?"); if (err) FreeEXRErrorMessage(err); return false; }
  return true;
}

}  // namespace ember
