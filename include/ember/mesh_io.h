// mesh_io.h - meshes in and out of files, on the Modelling toolkit's Mesh (geom.h).  Host only.
//   loadOBJ(m, path, mat, X)     Wavefront OBJ: v, vt, vn and f with any polygon size (fan-triangulated from the
//                                first corner), negative indices, "v/vt/vn", "v//vn", "v/vt" and "v" corners.
//                                Everything in the file gets the one material `mat`; usemtl, groups and smoothing
//                                groups are ignored.  X (default none) is applied to the points and, as a normal
//                                matrix, to the normals.
//   loadPLY(m, path, mat, X)     PLY, ascii or binary_little_endian: vertex x y z, optional nx ny nz and u v (or s t,
//                                texture_u texture_v), faces as a list property (vertex_indices); other properties
//                                and elements are skipped.
//   saveOBJ(m, path)             v, vt, vn, f (equal points, uvs and normals are written once)
//   savePLY(m, path, binary)     the same as a PLY with normals and uvs
// Each loader appends to `m` (like the toolkit's shapes) and returns false with a message on stderr if the file
// cannot be read.  A corner with no normal gets a computed smooth one: the angle-weighted mean of the faces that
// share its point, leaving out faces more than CREASE_DEG away from its own face, the toolkit's hard-edge rule
// (see param in geom.h), so a cube stays sharp and a sphere smooth.  A corner with no uv gets (0,0), (1,0), (0,1).
// Uvs are used as they are: v = 0 is the bottom of the image, as in OBJ and as P_IMAGE expects.
#pragma once
#include "geom.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <string>
#include <vector>
#include <map>
#include <array>

namespace ember {

// Smooth normals for the triangles from `first` on that have none (n[0] all zero), as described above.
inline void fillNormals(Mesh& m, size_t first = 0, float creaseDeg = CREASE_DEG) {
  const float cosC = cosf(creaseDeg * 3.14159265f / 180.0f);
  const size_t N = m.t.size();
  // points that meet: equal to within 1e-5 of the mesh's size (the pole of a revolve is a ring of points a rounding error apart)
  V3 lo = v3(1e30f), hi = v3(-1e30f);
  for (size_t i = first; i < N; i++) for (int k = 0; k < 3; k++) { lo = vmin(lo, m.t[i].p[k]); hi = vmax(hi, m.t[i].p[k]); }
  const float q = 1.0f / fmaxf(1e-5f * maxc(hi - lo), 1e-30f);
  auto key = [&](V3 p) { return std::array<long long, 3>{llroundf(p.x * q), llroundf(p.y * q), llroundf(p.z * q)}; };
  std::map<std::array<long long, 3>, std::vector<std::pair<int, int>>> at;   // point -> (triangle, corner) that meet there
  std::vector<V3> fn(N); std::vector<bool> need(N, false), sliver(N, false);
  for (size_t i = first; i < N; i++) {
    TriH& t = m.t[i];
    V3 g = cross(t.p[1] - t.p[0], t.p[2] - t.p[0]);
    const V3 e0 = t.p[1] - t.p[0], e1 = t.p[2] - t.p[1], e2 = t.p[0] - t.p[2];
    const float e = fmaxf(dot(e0, e0), fmaxf(dot(e1, e1), dot(e2, e2)));
    sliver[i] = !(len(g) > 1e-4f * e);   // no area, or so thin its own normal is rounding noise (the collapsed row at a pole): it gets no vote
    fn[i] = sliver[i] ? v3(0, 1, 0) : norm(g);
    need[i] = t.n[0].x == 0 && t.n[0].y == 0 && t.n[0].z == 0;
    for (int k = 0; k < 3; k++) at[key(t.p[k])].push_back({(int)i, k});
  }
  for (size_t i = first; i < N; i++) {
    if (!need[i]) continue;
    TriH& t = m.t[i];
    for (int k = 0; k < 3; k++) {
      V3 sum = v3(0);
      for (auto& tk : at[key(t.p[k])]) {
        if (sliver[tk.first] || (!sliver[i] && dot(fn[tk.first], fn[i]) < cosC)) continue;
        const TriH& u = m.t[tk.first]; V3 a = norm(u.p[(tk.second + 1) % 3] - u.p[tk.second]), b = norm(u.p[(tk.second + 2) % 3] - u.p[tk.second]);
        sum += fn[tk.first] * acosf(clampf(dot(a, b), -1.f, 1.f));   // the corner's angle: a long thin fan does not outvote the rest
      }
      t.n[k] = len(sum) > 0 ? norm(sum) : fn[i];
    }
  }
}

namespace io_detail {
inline bool slurp(const std::string& path, std::string& s) {
  FILE* f = fopen(path.c_str(), "rb"); if (!f) { fprintf(stderr, "cannot read %s\n", path.c_str()); return false; }
  char buf[1 << 16]; size_t n; s.clear();
  while ((n = fread(buf, 1, sizeof buf, f)) > 0) s.append(buf, n);
  fclose(f); return true;
}
// move the new triangles through X: points by X, normals by its inverse transpose; a mirror swaps the winding back
inline void place(Mesh& m, size_t first, const M34& X) {
  const float* a = X.m;
  if (!memcmp(a, Mid().m, sizeof a[0] * 12)) return;
  const float det = a[0] * (a[5] * a[10] - a[6] * a[9]) - a[1] * (a[4] * a[10] - a[6] * a[8]) + a[2] * (a[4] * a[9] - a[5] * a[8]);
  M34 I = minv(X);
  auto nrm = [&](V3 n) { return norm(v3(I.m[0] * n.x + I.m[4] * n.y + I.m[8] * n.z, I.m[1] * n.x + I.m[5] * n.y + I.m[9] * n.z, I.m[2] * n.x + I.m[6] * n.y + I.m[10] * n.z)); };
  for (size_t i = first; i < m.t.size(); i++) {
    TriH& t = m.t[i];
    for (int k = 0; k < 3; k++) { t.p[k] = xfP(X, t.p[k]); t.n[k] = nrm(t.n[k]); }
    if (det < 0) { std::swap(t.p[1], t.p[2]); std::swap(t.n[1], t.n[2]); std::swap(t.uv[2], t.uv[4]); std::swap(t.uv[3], t.uv[5]); }
  }
}
// one polygon corner: indices into the position, uv and normal arrays, -1 for none
struct Corner { int v, t, n; };
inline void addFan(Mesh& m, const std::vector<Corner>& c, const std::vector<V3>& P, const std::vector<float>& T, const std::vector<V3>& N, int mat) {
  for (size_t k = 1; k + 1 < c.size(); k++) {
    const Corner q[3] = {c[0], c[k], c[k + 1]};
    TriH t{}; t.mat = mat;
    const float dflt[3][2] = {{0, 0}, {1, 0}, {0, 1}};
    for (int j = 0; j < 3; j++) {
      t.p[j] = P[q[j].v]; t.n[j] = q[j].n >= 0 ? N[q[j].n] : v3(0);
      t.uv[2 * j] = q[j].t >= 0 ? T[2 * q[j].t] : dflt[j][0]; t.uv[2 * j + 1] = q[j].t >= 0 ? T[2 * q[j].t + 1] : dflt[j][1];
    }
    // a file normal of zero length would look like "missing": that is what it is
    m.t.push_back(t);
  }
}
}  // namespace io_detail

inline bool loadOBJ(Mesh& m, const std::string& path, int mat, const M34& X = Mid()) {
  std::string s; if (!io_detail::slurp(path, s)) return false;
  using io_detail::Corner;
  std::vector<V3> P, N; std::vector<float> T;
  std::vector<Corner> poly;
  const size_t first = m.t.size();
  size_t pos = 0; int lineNo = 0;
  auto fail = [&](const char* why) { fprintf(stderr, "%s:%d: %s\n", path.c_str(), lineNo, why); m.t.resize(first); return false; };
  std::string line;
  while (pos < s.size()) {
    size_t e = s.find('\n', pos); if (e == std::string::npos) e = s.size();
    line.assign(s, pos, e - pos); pos = e + 1; lineNo++;
    while (!line.empty() && (line.back() == '\r' || line.back() == ' ')) line.pop_back();
    while (!line.empty() && line.back() == '\\' && pos < s.size()) {   // a line continued with a backslash
      size_t e2 = s.find('\n', pos); if (e2 == std::string::npos) e2 = s.size();
      line.pop_back(); line.append(s, pos, e2 - pos); pos = e2 + 1; lineNo++;
      while (!line.empty() && line.back() == '\r') line.pop_back();
    }
    const char* c = line.c_str(); while (*c == ' ' || *c == '\t') c++;
    if (c[0] == 'v' && (c[1] == ' ' || c[1] == '\t')) { float x, y, z; if (sscanf(c + 1, "%f %f %f", &x, &y, &z) != 3) return fail("bad v"); P.push_back(v3(x, y, z)); }
    else if (c[0] == 'v' && c[1] == 't' && (c[2] == ' ' || c[2] == '\t')) { float u, v = 0; if (sscanf(c + 2, "%f %f", &u, &v) < 1) return fail("bad vt"); T.push_back(u); T.push_back(v); }
    else if (c[0] == 'v' && c[1] == 'n' && (c[2] == ' ' || c[2] == '\t')) { float x, y, z; if (sscanf(c + 2, "%f %f %f", &x, &y, &z) != 3) return fail("bad vn"); N.push_back(norm(v3(x, y, z))); }
    else if (c[0] == 'f' && (c[1] == ' ' || c[1] == '\t')) {
      poly.clear(); c++;
      while (*c) {
        while (*c == ' ' || *c == '\t') c++;
        if (!*c) break;
        long idx[3] = {0, 0, 0}; bool has[3] = {false, false, false}; int slot = 0;
        for (;;) {   // v, v/t, v//n or v/t/n
          if (*c == '/') { slot++; c++; if (slot > 2) return fail("bad f corner"); continue; }
          if (*c == '-' || *c == '+' || (*c >= '0' && *c <= '9')) { char* end; idx[slot] = strtol(c, &end, 10); has[slot] = true; c = end; continue; }
          break;
        }
        if (!has[0]) return fail("bad f corner");
        const long cnt[3] = {(long)P.size(), (long)T.size() / 2, (long)N.size()};
        Corner q{-1, -1, -1}; int* dst[3] = {&q.v, &q.t, &q.n};
        for (int k = 0; k < 3; k++) {
          if (!has[k]) continue;
          long i = idx[k] < 0 ? cnt[k] + idx[k] : idx[k] - 1;   // negative: counted back from the latest
          if (i < 0 || i >= cnt[k]) return fail("f index out of range");
          *dst[k] = (int)i;
        }
        poly.push_back(q);
        if (*c && *c != ' ' && *c != '\t') return fail("bad f corner");
      }
      if (poly.size() < 3) return fail("f with fewer than 3 corners");
      io_detail::addFan(m, poly, P, T, N, mat);
    }
  }
  fillNormals(m, first);
  io_detail::place(m, first, X);
  return true;
}

inline bool saveOBJ(const Mesh& m, const std::string& path) {
  FILE* f = fopen(path.c_str(), "w"); if (!f) { fprintf(stderr, "cannot write %s\n", path.c_str()); return false; }
  std::map<std::array<float, 3>, int> vp, vn; std::map<std::array<float, 2>, int> vt;
  std::vector<std::array<int, 9>> faces;
  fprintf(f, "# written by Ember: %zu triangles\n", m.t.size());
  // every float with %.9g: enough digits to read the same float back
  for (auto& t : m.t) {
    std::array<int, 9> F;
    for (int k = 0; k < 3; k++) {
      std::array<float, 3> p = {t.p[k].x, t.p[k].y, t.p[k].z}, n = {t.n[k].x, t.n[k].y, t.n[k].z};
      std::array<float, 2> u = {t.uv[2 * k], t.uv[2 * k + 1]};
      auto ip = vp.emplace(p, (int)vp.size() + 1); if (ip.second) fprintf(f, "v %.9g %.9g %.9g\n", p[0], p[1], p[2]);
      auto it = vt.emplace(u, (int)vt.size() + 1); if (it.second) fprintf(f, "vt %.9g %.9g\n", u[0], u[1]);
      auto in = vn.emplace(n, (int)vn.size() + 1); if (in.second) fprintf(f, "vn %.9g %.9g %.9g\n", n[0], n[1], n[2]);
      F[3 * k] = ip.first->second; F[3 * k + 1] = it.first->second; F[3 * k + 2] = in.first->second;
    }
    faces.push_back(F);
  }
  for (auto& F : faces) fprintf(f, "f %d/%d/%d %d/%d/%d %d/%d/%d\n", F[0], F[1], F[2], F[3], F[4], F[5], F[6], F[7], F[8]);
  return fclose(f) == 0;
}

// ------------------------------------------------------------------ PLY
namespace io_detail {
struct PlyProp { std::string name; int type = 0; int ctype = -1; bool list = false; };   // type: PlyT; ctype: a list's count type
struct PlyElem { std::string name; size_t count = 0; std::vector<PlyProp> props; };
enum PlyT { T_I8, T_U8, T_I16, T_U16, T_I32, T_U32, T_F32, T_F64 };
inline int plyType(const std::string& s) {
  static const char* n[8][2] = {{"char", "int8"}, {"uchar", "uint8"}, {"short", "int16"}, {"ushort", "uint16"}, {"int", "int32"}, {"uint", "uint32"}, {"float", "float32"}, {"double", "float64"}};
  for (int i = 0; i < 8; i++) if (s == n[i][0] || s == n[i][1]) return i;
  return -1;
}
inline int plySize(int t) { static const int z[8] = {1, 1, 2, 2, 4, 4, 4, 8}; return z[t]; }
// reads the values of the body, ascii or binary, one at a time as doubles (exact for every type but 64-bit ints, which PLY lacks)
struct PlyIn {
  const char* p; const char* end; bool binary; bool bad = false;
  double next(int t) {
    if (binary) {
      if (end - p < plySize(t)) { bad = true; return 0; }
      double v = 0; const int z = plySize(t);
      switch (t) {   // x86 and ARM are little-endian, like the files
        case T_I8: { int8_t x; memcpy(&x, p, z); v = x; break; } case T_U8: { uint8_t x; memcpy(&x, p, z); v = x; break; }
        case T_I16: { int16_t x; memcpy(&x, p, z); v = x; break; } case T_U16: { uint16_t x; memcpy(&x, p, z); v = x; break; }
        case T_I32: { int32_t x; memcpy(&x, p, z); v = x; break; } case T_U32: { uint32_t x; memcpy(&x, p, z); v = x; break; }
        case T_F32: { float x; memcpy(&x, p, z); v = x; break; } default: { double x; memcpy(&x, p, z); v = x; }
      }
      p += z; return v;
    }
    while (p < end && isspace((unsigned char)*p)) p++;
    if (p >= end) { bad = true; return 0; }
    char* e; double v = strtod(p, &e); if (e == p) { bad = true; return 0; }
    p = e; return v;
  }
};
}  // namespace io_detail

inline bool loadPLY(Mesh& m, const std::string& path, int mat, const M34& X = Mid()) {
  using namespace io_detail;
  std::string s; if (!slurp(path, s)) return false;
  auto fail = [&](const char* why) { fprintf(stderr, "%s: %s\n", path.c_str(), why); return false; };
  // header: lines up to end_header
  size_t pos = 0; bool binary = false, magic = false, ended = false;
  std::vector<PlyElem> el;
  while (pos < s.size()) {
    size_t e = s.find('\n', pos); if (e == std::string::npos) e = s.size();
    std::string line = s.substr(pos, e - pos); pos = e + 1;
    while (!line.empty() && (line.back() == '\r' || line.back() == ' ')) line.pop_back();
    char a[64] = "", b[64] = "", c[64] = "", d[64] = "";
    int n = sscanf(line.c_str(), "%63s %63s %63s %63s", a, b, c, d);
    if (!magic) { if (strcmp(a, "ply")) return fail("not a PLY file"); magic = true; continue; }
    if (!strcmp(a, "end_header")) { ended = true; break; }
    if (!strcmp(a, "format")) {
      if (!strcmp(b, "ascii")) binary = false; else if (!strcmp(b, "binary_little_endian")) binary = true;
      else return fail("only ascii and binary_little_endian PLY files are read");
    } else if (!strcmp(a, "element") && n >= 3) { PlyElem E; E.name = b; E.count = strtoull(c, nullptr, 10); el.push_back(E); }
    else if (!strcmp(a, "property") && !el.empty()) {
      PlyProp P;
      if (!strcmp(b, "list")) { P.list = true; P.ctype = plyType(c); P.type = plyType(d); char nm[64] = ""; sscanf(line.c_str(), "%*s %*s %*s %*s %63s", nm); P.name = nm; if (P.ctype < 0 || P.type < 0) return fail("bad list property"); }
      else { P.type = plyType(b); P.name = c; if (P.type < 0) return fail("bad property type"); }
      el.back().props.push_back(P);
    }
  }
  if (!ended) return fail("no end_header");
  PlyIn in{s.data() + pos, s.data() + s.size(), binary};
  const size_t first = m.t.size();
  std::vector<V3> P, N; std::vector<float> T; bool haveN = false, haveUV = false;
  std::vector<Corner> poly;
  for (auto& E : el) {
    const bool isV = E.name == "vertex", isF = E.name == "face";
    // where each property of a vertex goes: x y z nx ny nz u v
    std::vector<int> slot(E.props.size(), -1);
    bool hasXYZ[3] = {false, false, false}, hasUV[2] = {false, false};
    if (isV) for (size_t k = 0; k < E.props.size(); k++) {
      static const char* nm[8][2] = {{"x", ""}, {"y", ""}, {"z", ""}, {"nx", ""}, {"ny", ""}, {"nz", ""}, {"u", "s"}, {"v", "t"}};
      const std::string& n = E.props[k].name;
      if (E.props[k].list) continue;
      for (int j = 0; j < 8; j++) if (n == nm[j][0] || (nm[j][1][0] && n == nm[j][1]) || (j >= 6 && n == (j == 6 ? "texture_u" : "texture_v")) || (j >= 6 && n == (j == 6 ? "texture_s" : "texture_t"))) slot[k] = j;
    }
    if (isV) { for (int k : slot) if (k >= 0 && k < 3) hasXYZ[k] = true; for (int k : slot) if (k >= 6) hasUV[k - 6] = true; for (int k : slot) if (k >= 3 && k < 6) haveN = true; haveUV = hasUV[0] && hasUV[1]; }
    if (isV && !(hasXYZ[0] && hasXYZ[1] && hasXYZ[2])) return fail("vertex has no x y z");
    for (size_t i = 0; i < E.count; i++) {
      float v[8] = {0, 0, 0, 0, 0, 0, 0, 0};
      poly.clear();
      for (size_t k = 0; k < E.props.size(); k++) {
        const PlyProp& pr = E.props[k];
        if (pr.list) {
          int cnt = (int)in.next(pr.ctype);
          if (in.bad || cnt < 0) return fail("truncated or bad list");
          const bool idxList = isF && (pr.name == "vertex_indices" || pr.name == "vertex_index");
          for (int j = 0; j < cnt; j++) {
            double x = in.next(pr.type);
            if (idxList) poly.push_back(Corner{(int)x, -1, -1});
          }
        } else {
          double x = in.next(pr.type);
          if (slot[k] >= 0) v[slot[k]] = (float)x;
        }
        if (in.bad) return fail("truncated or bad data");
      }
      if (isV) { P.push_back(v3(v[0], v[1], v[2])); N.push_back(haveN ? norm(v3(v[3], v[4], v[5])) : v3(0)); T.push_back(v[6]); T.push_back(v[7]); }
      else if (isF && poly.size() >= 3) {
        for (auto& q : poly) { if (q.v < 0 || q.v >= (int)P.size()) return fail("face index out of range"); q.n = haveN ? q.v : -1; q.t = haveUV ? q.v : -1; }   // normals and uvs are per vertex: a corner's index is its vertex
        addFan(m, poly, P, T, N, mat);
      }
    }
  }
  fillNormals(m, first);
  place(m, first, X);
  return true;
}

inline bool savePLY(const Mesh& m, const std::string& path, bool binary = true) {
  FILE* f = fopen(path.c_str(), "wb"); if (!f) { fprintf(stderr, "cannot write %s\n", path.c_str()); return false; }
  std::map<std::array<float, 8>, int> vid; std::vector<std::array<float, 8>> vs; std::vector<int> idx;
  for (auto& t : m.t) for (int k = 0; k < 3; k++) {
    std::array<float, 8> v = {t.p[k].x, t.p[k].y, t.p[k].z, t.n[k].x, t.n[k].y, t.n[k].z, t.uv[2 * k], t.uv[2 * k + 1]};
    auto it = vid.emplace(v, (int)vs.size()); if (it.second) vs.push_back(v);
    idx.push_back(it.first->second);
  }
  fprintf(f, "ply\nformat %s 1.0\ncomment written by Ember\nelement vertex %zu\n", binary ? "binary_little_endian" : "ascii", vs.size());
  fprintf(f, "property float x\nproperty float y\nproperty float z\nproperty float nx\nproperty float ny\nproperty float nz\nproperty float u\nproperty float v\n");
  fprintf(f, "element face %zu\nproperty list uchar int vertex_indices\nend_header\n", m.t.size());
  if (binary) {
    for (auto& v : vs) fwrite(v.data(), 4, 8, f);
    for (size_t i = 0; i < m.t.size(); i++) { uint8_t c = 3; int32_t q[3] = {idx[3 * i], idx[3 * i + 1], idx[3 * i + 2]}; fwrite(&c, 1, 1, f); fwrite(q, 4, 3, f); }
  } else {
    for (auto& v : vs) fprintf(f, "%.9g %.9g %.9g %.9g %.9g %.9g %.9g %.9g\n", v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7]);
    for (size_t i = 0; i < m.t.size(); i++) fprintf(f, "3 %d %d %d\n", idx[3 * i], idx[3 * i + 1], idx[3 * i + 2]);
  }
  return fclose(f) == 0;
}

}  // namespace ember
