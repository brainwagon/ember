// io_test.cu - Ember's file I/O: mesh import/export, image textures and output formats.
//   bin/ember-build tests/io_test.cu -o out/io_test && out/io_test
// Mesh checks are host code.  The rest renders a tiny Scene on the GPU (twice in one process, through ember::run)
// and reads the files back.  Exits non-zero if any check fails.
#include <ember/run.h>
#include <ember/mesh_io.h>
#include <sys/stat.h>

static int fails = 0, checks = 0;
#define CHECK(cond, ...) do { checks++; if (cond) printf("  ok    "); else { fails++; printf("  FAIL  "); } printf(__VA_ARGS__); printf("\n"); } while (0)

// ------------------------------------------------------------------ the Scene the render checks use
// a quad with an image texture on it, lit by the sky and one sphere light; the texture file comes from g_tex
static std::string g_tex;
struct TexScene {
  static constexpr float fps = 24, duration = 1;
  static __device__ V3 environment(Ray, float, bool) { return v3(0.8f, 0.85f, 1.0f); }
  void build(Model& m) {
    int mat = m.add("tex", M_DIFFUSE, v3(1), 0.5f, P_IMAGE, v3(0), v3(0), (float)m.texture(g_tex));
    m.mats[mat].p4 = 1.0f;
    TriH a{{v3(-1, -1, 0), v3(1, -1, 0), v3(1, 1, 0)}, {v3(0, 0, 1), v3(0, 0, 1), v3(0, 0, 1)}, {0, 0, 1, 0, 1, 1}, mat};
    TriH b{{v3(-1, -1, 0), v3(1, 1, 0), v3(-1, 1, 0)}, {v3(0, 0, 1), v3(0, 0, 1), v3(0, 0, 1)}, {0, 0, 1, 1, 0, 1}, mat};
    m.stat.t.push_back(a); m.stat.t.push_back(b);
    m.light({"lamp"});
  }
  void instances(float, std::vector<PlacedInst>&) {}
  Camera camera(float) { return Camera{v3(0, 0, 2.6f), v3(0, 0, 0), 40, 0, 2.6f}; }
  void frame(float, ember::Frame& f) { f.lights[0] = ember::sphereLight(v3(1.5f, 1.5f, 3), 0.2f, v3(60.0f)); }
};
// MAX_TEX textures: g_ntex solid-colour files are loaded (red, the last green) and the quad shows the last one,
// so the highest texture slot is read on the GPU
static int g_ntex = 0;
struct ManyTexScene : TexScene {
  void build(Model& m) {
    int last = 0;
    for (int k = 0; k < g_ntex; k++) last = m.texture("out/solid" + std::to_string(k) + ".ppm");
    int mat = m.add("tex", M_DIFFUSE, v3(1), 0.5f, P_IMAGE, v3(0), v3(0), (float)last);
    m.mats[mat].p4 = 1.0f;
    TriH a{{v3(-1, -1, 0), v3(1, -1, 0), v3(1, 1, 0)}, {v3(0, 0, 1), v3(0, 0, 1), v3(0, 0, 1)}, {0, 0, 1, 0, 1, 1}, mat};
    TriH b{{v3(-1, -1, 0), v3(1, 1, 0), v3(-1, 1, 0)}, {v3(0, 0, 1), v3(0, 0, 1), v3(0, 0, 1)}, {0, 0, 1, 1, 0, 1}, mat};
    m.stat.t.push_back(a); m.stat.t.push_back(b);
    m.light({"lamp"});
  }
};
static int renderMany(const std::vector<std::string>& a) {
  std::vector<char*> v; static char prog[] = "io_test"; v.push_back(prog);
  for (auto& s : a) v.push_back(const_cast<char*>(s.c_str()));
  return ember::run<ManyTexScene>((int)v.size(), v.data());
}
static int render(const std::vector<std::string>& a) {
  std::vector<char*> v; static char prog[] = "io_test"; v.push_back(prog);
  for (auto& s : a) v.push_back(const_cast<char*>(s.c_str()));
  return ember::run<TexScene>((int)v.size(), v.data());
}
static bool slurpFile(const std::string& p, std::string& s) { FILE* f = fopen(p.c_str(), "rb"); if (!f) return false; char b[65536]; size_t n; s.clear(); while ((n = fread(b, 1, sizeof b, f)) > 0) s.append(b, n); fclose(f); return true; }

// ------------------------------------------------------------------ meshes
static void maxDiff(const Mesh& a, const Mesh& b, double& dp, double& dn, double& du) {
  dp = dn = du = 0;
  for (size_t i = 0; i < a.t.size(); i++) for (int k = 0; k < 3; k++) {
    V3 p = a.t[i].p[k] - b.t[i].p[k], n = a.t[i].n[k] - b.t[i].n[k];
    dp = std::max(dp, (double)std::max(fabsf(p.x), std::max(fabsf(p.y), fabsf(p.z))));
    dn = std::max(dn, (double)std::max(fabsf(n.x), std::max(fabsf(n.y), fabsf(n.z))));
    du = std::max(du, (double)std::max(fabsf(a.t[i].uv[2 * k] - b.t[i].uv[2 * k]), fabsf(a.t[i].uv[2 * k + 1] - b.t[i].uv[2 * k + 1])));
  }
}
static Mesh sample() {   // a lathe (vase), a superquadric and a tube: smooth, hard-edged, with uvs
  Mesh m;
  revolve(m, Mt(v3(0.1f, 0, 0.2f)), 24, {0, 0.05f, 0.08f, 0.04f, 0.06f, 0.05f}, {0, 0, 0.1f, 0.2f, 0.25f, 0.2f}, 0);
  rbox(m, Mt(v3(-0.3f, 0.1f, 0)), v3(0), v3(0.1f, 0.05f, 0.08f), 0.5f, 0, 16, 8);
  std::vector<V3> pts; std::vector<float> rad;
  for (int i = 0; i < 40; i++) { float a = i * 0.2f; pts.push_back(v3(0.5f + 0.1f * cosf(a), 0.1f * sinf(a), 0.02f * a)); rad.push_back(0.01f); }
  tube(m, pts, rad, 8, 0);
  return m;
}
static void meshRoundTrips() {
  printf("mesh round trips\n");
  Mesh a = sample();
  mkdir("out", 0777);
  struct { const char* name; bool (*save)(const Mesh&, const std::string&); bool (*load)(Mesh&, const std::string&, int, const M34&); } fmt[3] = {
    {"obj", [](const Mesh& m, const std::string& p) { return ember::saveOBJ(m, p); }, ember::loadOBJ},
    {"ply (binary)", [](const Mesh& m, const std::string& p) { return ember::savePLY(m, p, true); }, ember::loadPLY},
    {"ply (ascii)", [](const Mesh& m, const std::string& p) { return ember::savePLY(m, p, false); }, ember::loadPLY}};
  for (auto& f : fmt) {
    std::string path = std::string("out/rt_") + (f.name[0] == 'o' ? "a.obj" : f.name[5] == 'b' ? "b.ply" : "c.ply");
    Mesh b;
    bool ok = f.save(a, path) && f.load(b, path, 3, Mid());
    CHECK(ok && b.t.size() == a.t.size(), "%s: %zu triangles in, %zu out", f.name, a.t.size(), b.t.size());
    if (!ok || b.t.size() != a.t.size()) continue;
    double dp, dn, du; maxDiff(a, b, dp, dn, du);
    CHECK(dp <= 1e-6, "%s: positions differ by at most %.3g", f.name, dp);
    CHECK(dn <= 1e-6 && du <= 1e-6 && b.t[0].mat == 3, "%s: normals differ by %.3g, uvs by %.3g, material %d", f.name, dn, du, b.t[0].mat);
  }
}
static void write(const char* path, const char* text) { FILE* f = fopen(path, "w"); fputs(text, f); fclose(f); }
static void objParsing() {
  printf("OBJ parsing\n");
  // a cube from six quads, negative indices, no normals, with comments, CRLF and a continued line
  write("out/cube.obj", "# cube\r\nv 0 0 0\nv 1 0 0\nv 1 1 0\nv 0 1 0\nv 0 0 1\nv 1 0 1\nv 1 1 1\nv 0 1 1\n"
    "f 4 3 2 1\nf 5 6 7 8\nf 1 2 6 5\nf 2 3 7 6\nf 3 4 8 \\\n 7\nf 4 1 5 8\n");
  Mesh m; bool ok = ember::loadOBJ(m, "out/cube.obj", 0);
  CHECK(ok && m.t.size() == 12, "cube: 6 quads make %zu triangles", m.t.size());
  float worst = 1;   // a hard cube: every corner normal is its face normal
  for (auto& t : m.t) { V3 g = norm(cross(t.p[1] - t.p[0], t.p[2] - t.p[0])); for (int k = 0; k < 3; k++) worst = std::min(worst, dot(g, t.n[k])); }
  CHECK(worst > 0.9999f, "cube: computed normals stay hard (min n.face = %.5f)", worst);
  // a pentagon: 3 triangles, and -1 means the latest vertex
  write("out/pent.obj", "v 0 0 0\nv 1 0 0\nv 1.3 1 0\nv 0.5 1.6 0\nv -0.3 1 0\nf -5 -4 -3 -2 -1\n");
  Mesh p; ok = ember::loadOBJ(p, "out/pent.obj", 0);
  CHECK(ok && p.t.size() == 3 && p.t[2].p[1].x == 0.5f && p.t[2].p[2].x == -0.3f, "pentagon: fan of %zu triangles from negative indices", p.t.size());
  // a sphere (an octahedron refined once is fine): smooth, so normals point away from the centre
  Mesh sph; rbox(sph, Mid(), v3(0), v3(1), 1.0f, 0, 16, 8);   // an outward ellipsoid, here a sphere
  Mesh stripped; for (auto t : sph.t) { for (int k = 0; k < 3; k++) t.n[k] = v3(0); stripped.t.push_back(t); }
  ember::fillNormals(stripped);
  float cosMin = 1; for (auto& t : stripped.t) for (int k = 0; k < 3; k++) cosMin = std::min(cosMin, dot(t.n[k], norm(t.p[k])));
  CHECK(cosMin > 0.97f, "sphere: computed normals are smooth, min n.radial = %.4f", cosMin);
  // v//vn corners, vt and an OBJ transform: scale 2 along x, translate; normals by the inverse transpose
  write("out/tri.obj", "v 0 0 0\nv 1 0 0\nv 0 1 0\nvt 0 0\nvt 1 0\nvt 0 1\nvn 0 0 1\nf 1/1/1 2/2/1 3/3/1\nf 1//1 2//1 3//1\n");
  Mesh t; ok = ember::loadOBJ(t, "out/tri.obj", 7, Mt(v3(0, 0, 5)) * Ms3(v3(2, 1, 1)));
  CHECK(ok && t.t.size() == 2 && t.t[0].p[1].x == 2 && t.t[0].p[1].z == 5 && t.t[0].uv[2] == 1 && t.t[0].n[0].z > 0.999f && t.t[0].mat == 7, "v/vt/vn corners, material and transform");
  Mesh bad; CHECK(!ember::loadOBJ(bad, "out/nonexistent.obj", 0) && !(write("out/bad.obj", "v 0 0 0\nf 1 2 3\n"), ember::loadOBJ(bad, "out/bad.obj", 0)) && bad.t.empty(), "missing file and bad index fail cleanly");
}
static void plyParsing() {
  printf("PLY parsing\n");
  // ascii with an extra vertex property, an extra element, s/t uvs and a quad
  write("out/q.ply", "ply\nformat ascii 1.0\ncomment hi\nelement vertex 4\nproperty float x\nproperty float y\nproperty float z\nproperty uchar red\nproperty float s\nproperty float t\n"
    "element face 1\nproperty list uchar int vertex_indices\nproperty float quality\nelement edge 1\nproperty int a\nproperty int b\nend_header\n"
    "0 0 0 255 0 0\n1 0 0 255 1 0\n1 1 0 255 1 1\n0 1 0 255 0 1\n4 0 1 2 3 0.5\n0 1\n");
  Mesh m; bool ok = ember::loadPLY(m, "out/q.ply", 2);
  CHECK(ok && m.t.size() == 2 && m.t[1].uv[2] == 1 && m.t[1].uv[3] == 1 && m.t[0].n[0].z != 0, "ascii quad with extra properties and elements: %zu triangles, s t uvs, computed normals", m.t.size());
  Mesh be; write("out/be.ply", "ply\nformat binary_big_endian 1.0\nelement vertex 0\nend_header\n");
  CHECK(!ember::loadPLY(be, "out/be.ply", 0), "big-endian PLY is refused");
}

// ------------------------------------------------------------------ renders
static bool readPFM(const std::string& p, int& w, int& h, std::vector<float>& v) {   // rows are bottom first in the file; v is top first
  FILE* f = fopen(p.c_str(), "rb"); if (!f) return false;
  float sc; if (fscanf(f, "PF %d %d %f", &w, &h, &sc) != 3) { fclose(f); return false; }
  fgetc(f); std::vector<float> raw((size_t)w * h * 3);
  bool ok = fread(raw.data(), 4, raw.size(), f) == raw.size(); fclose(f);
  v.resize(raw.size());
  for (int y = 0; y < h; y++) memcpy(&v[(size_t)y * w * 3], &raw[(size_t)(h - 1 - y) * w * 3], (size_t)w * 12);
  return ok;
}
static void renderChecks() {
  printf("textures and output formats (GPU)\n");
  const int TW = 37, TH = 23;   // odd sizes on purpose; a colourful, non-symmetric image
  std::vector<unsigned char> px(TW * TH * 3);
  for (int y = 0; y < TH; y++) for (int x = 0; x < TW; x++) { unsigned char* c = &px[(y * TW + x) * 3]; c[0] = x * 255 / (TW - 1); c[1] = y * 255 / (TH - 1); c[2] = ((x / 4 + y / 4) & 1) ? 230 : 25; }
  { FILE* f = fopen("out/tex.ppm", "wb"); fprintf(f, "P6\n%d %d\n255\n", TW, TH); fwrite(px.data(), 1, px.size(), f); fclose(f); }
  CHECK(ember::writePNG("out/tex.png", px.data(), TW, TH), "wrote out/tex.png");
  int w, h; std::vector<unsigned char> a, b;
  CHECK(ember::loadTexture("out/tex.ppm", w, h, a) && ember::loadTexture("out/tex.png", w, h, b) && a == b && a == px, "the PNG and the PPM load to the same %dx%d texels", w, h);
  const std::vector<std::string> common = {"--still", "0", "--size", "96x64", "--spp", "8", "--denoiser", "none"};
  auto args = [&](std::vector<std::string> x) { x.insert(x.begin(), common.begin(), common.end()); return x; };
  g_tex = "out/tex.ppm"; int r1 = render(args({"--out", "out/t_ppm1.ppm"}));
  g_tex = "out/tex.ppm"; int r2 = render(args({"--out", "out/t_ppm2.ppm"}));
  g_tex = "out/tex.png"; int r3 = render(args({"--out", "out/t_png.ppm"}));
  std::string s1, s2, s3; bool ok = !r1 && !r2 && !r3 && slurpFile("out/t_ppm1.ppm", s1) && slurpFile("out/t_ppm2.ppm", s2) && slurpFile("out/t_png.ppm", s3);
  CHECK(ok && s1 == s2, "control: the same PPM texture renders to identical files twice (%zu bytes)", s1.size());
  CHECK(ok && s1 == s3, "PNG texture and PPM texture of the same pixels render bit-identical (%zu bytes)", s1.size());
  // the same texture on the first frame as jpg: just has to load and render
  { std::vector<unsigned char> j; int ok2 = stbi_write_jpg("out/tex.jpg", TW, TH, 3, px.data(), 95); g_tex = "out/tex.jpg"; CHECK(ok2 && !render(args({"--out", "out/t_jpg.png"})), "a .jpg texture loads and renders"); }
  // formats: one render, every output
  g_tex = "out/tex.png";
  int rc = render(args({"--out", "out/f.exr", "--hdr", "out/f.pfm", "--nrm", "out/n.exr"}));
  CHECK(rc == 0, "render with --out f.exr --hdr f.pfm --nrm n.exr");
  rc = render(args({"--out", "out/f.png", "--hdr", "out/h.png", "--nrm", "out/n.png"}));
  int pw, ph, pn; unsigned char* d = stbi_load("out/f.png", &pw, &ph, &pn, 3); unsigned char* dh = stbi_load("out/h.png", &pw, &ph, &pn, 3); unsigned char* dn = stbi_load("out/n.png", &pw, &ph, &pn, 3);
  CHECK(rc == 0 && d && dh && dn && pw == 96 && ph == 64, "--out, --hdr and --nrm as .png: 8-bit %dx%d files", pw, ph);
  long sum = 0; if (d) for (int i = 0; i < 96 * 64 * 3; i++) sum += d[i];
  CHECK(sum > 96 * 64 * 3 * 20L, "the display PNG is not black (mean %.1f)", sum / (96.0 * 64 * 3));
  stbi_image_free(d); stbi_image_free(dh); stbi_image_free(dn);
  float* rgba = nullptr; const char* err = nullptr; int ew, eh;
  int er = LoadEXR(&rgba, &ew, &eh, "out/f.exr", &err);
  std::vector<float> pf; int fw, fh;
  CHECK(er == TINYEXR_SUCCESS && readPFM("out/f.pfm", fw, fh, pf) && ew == fw && eh == fh, "f.exr (%dx%d) and f.pfm read back", ew, eh);
  if (er == TINYEXR_SUCCESS && ew == fw && eh == fh) {
    double worst = 0; size_t nbig = 0, nbad = 0;
    for (size_t i = 0; i < (size_t)ew * eh; i++) for (int c = 0; c < 3; c++) {
      float e = rgba[i * 4 + c], p = pf[i * 3 + c];
      if (fabsf(p) > 65504.0f) { nbig++; continue; }   // outside half range
      double lim = fabsf(p) * (1.0 / 2048) + 6e-8, d = fabs((double)e - p);   // half: 11 significant bits; subnormals step 6e-8
      if (!(d <= lim)) nbad++;
      worst = std::max(worst, lim > 0 ? d / lim : 0.0);
    }
    CHECK(nbad == 0, "EXR within half-float precision of the PFM: %zu of %d values outside, worst error is %.4f of half an ulp (%zu beyond half range)", nbad, ew * eh * 3, worst, nbig);
    double mean = 0; for (float v : pf) mean += v; mean /= pf.size();
    CHECK(mean > 0.05, "the frame is not black (mean linear value %.3f)", mean);
    free(rgba);
  }
  // the texture limit: MAX_TEX textures load and the last slot reads back; one more is refused
  for (int k = 0; k <= MAX_TEX; k++) {
    FILE* f = fopen(("out/solid" + std::to_string(k) + ".ppm").c_str(), "wb"); fprintf(f, "P6\n2 2\n255\n");
    unsigned char c[3] = {(unsigned char)(k == MAX_TEX - 1 ? 0 : 230), (unsigned char)(k == MAX_TEX - 1 ? 230 : 0), 0};
    for (int i = 0; i < 4; i++) fwrite(c, 1, 3, f);
    fclose(f);
  }
  g_ntex = MAX_TEX;
  rc = renderMany(args({"--out", "out/many.png"}));
  unsigned char* dm = stbi_load("out/many.png", &pw, &ph, &pn, 3);
  const unsigned char* mc = dm ? dm + (32 * 96 + 48) * 3 : nullptr;
  CHECK(rc == 0 && mc && mc[1] > 2 * mc[0] + 20, "%d textures load and the last one shows on the quad (centre rgb %d %d %d)", MAX_TEX,
        mc ? mc[0] : -1, mc ? mc[1] : -1, mc ? mc[2] : -1);
  stbi_image_free(dm);
  g_ntex = MAX_TEX + 1;
  CHECK(renderMany(args({"--out", "out/many2.png"})) != 0, "%d textures are refused", MAX_TEX + 1);
  float* nrgba = nullptr; int nw, nh; er = LoadEXR(&nrgba, &nw, &nh, "out/n.exr", &err);
  CHECK(er == TINYEXR_SUCCESS && nw == 96 && fabsf(nrgba[(32 * 96 + 48) * 4 + 2] - 1.0f) < 1e-3f, "n.exr: the normal at the centre of the quad is +z");
  free(nrgba);
}

int main() {
  meshRoundTrips(); objParsing(); plyParsing(); renderChecks();
  printf("\n%d checks, %d failed\n", checks, fails);
  return fails ? 1 : 0;
}
