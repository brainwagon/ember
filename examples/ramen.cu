// ramen.cu - Photorealistic bowl of Japanese shoyu ramen on a bamboo mat.
//
// Features:
// - Artisanal stoneware donburi bowl with custom potter's-wheel grooves and iron-speckled rim glaze
// - Clear, translucent golden-amber shoyu broth (M_THIN) with micro-ripples and floating aroma oil droplets
// - Dense bed of wavy chukamen ramen noodles visible beneath and cresting through the clear broth
// - Two halves of soy-marinated soft-boiled ajitama eggs with jammy radial-gradient yolks
// - Rolled braised chashu pork belly slices with procedural spiral marbling and caramelized rind
// - Fluted narutomaki fish cake with pink spiral, crisp curved nori sheets, and clustered negi scallions
// - Split-bamboo makisu placemat with woven cotton cords and dark rosewood chopsticks on a celadon hashioki
// - Warm wooden izakaya counter backdrop and procedural indoor HDRI environment map
//
//   bin/ember-build examples/ramen.cu -o out/ramen
//   out/ramen --still 0 --size 1280x720 --spp 128 --out out/ramen.png
#include <ember/run.h>
#include <filesystem>
#include <cmath>
#include <vector>

enum RamenPattern {
  P_BOWL = P_SCENE,
  P_BROTH,
  P_NOODLE,
  P_EGG_WHITE,
  P_EGG_YOLK,
  P_CHASHU,
  P_NARUTO,
  P_NORI,
  P_SCALLION,
  P_BAMBOO,
  P_CHOPSTICK
};

namespace {

HD float flerp(float a, float b, float t) { return a + (b - a) * t; }

// Catmull-Rom spline through control points
std::vector<V3> curve(const std::vector<V3>& p, int n) {
  std::vector<V3> o;
  for (size_t i = 0; i + 1 < p.size(); i++) {
    V3 p0 = p[i ? i - 1 : 0], p1 = p[i], p2 = p[i + 1], p3 = p[i + 2 < p.size() ? i + 2 : i + 1];
    for (int k = 0; k < n; k++) {
      float t = (float)k / n, t2 = t * t, t3 = t2 * t;
      o.push_back((p1 * 2.0f + (p2 - p0) * t + (p0 * 2.0f - p1 * 5.0f + p2 * 4.0f - p3) * t2 + (p1 * 3.0f - p0 - p2 * 3.0f + p3) * t3) * 0.5f);
    }
  }
  o.push_back(p.back());
  return o;
}

// Warm izakaya / Japanese restaurant interior HDRI environment map for rich natural reflections
void writeRamenEnv(const char* path) {
  const int W = 512, H = 256;
  std::vector<float> px((size_t)W * H * 3);
  const V3 winDir  = norm(v3(-0.70f, 0.55f, 0.45f));  // soft daylight shoji window on left
  const V3 lampDir = norm(v3( 0.20f, 0.85f, -0.45f)); // warm pendant lantern overhead-back
  const V3 fillDir = norm(v3( 0.75f, 0.35f, 0.55f));  // soft warm dining room bounce on right
  for (int y = 0; y < H; y++) {
    for (int x = 0; x < W; x++) {
      float th = (y + 0.5f) / H * PI;
      float ph = ((x + 0.5f) / W - 0.5f) * 2.0f * PI;
      V3 d = v3(sinf(th) * sinf(ph), cosf(th), -sinf(th) * cosf(ph));
      // Warm dark cedar room base ambient
      V3 c = d.y > 0
        ? lerp(v3(0.24f, 0.17f, 0.12f), v3(0.14f, 0.11f, 0.09f), powf(d.y, 0.6f))
        : v3(0.08f, 0.06f, 0.04f);
      // Soft shoji window panel (soft warm-daylight diffused glow)
      float dw = fmaxf(0.0f, dot(d, winDir));
      c = c + v3(2.4f, 2.25f, 2.0f) * powf(dw, 8.0f) + v3(0.45f, 0.42f, 0.38f) * powf(dw, 2.0f);
      // Overhead warm paper pendant lantern
      float dl = fmaxf(0.0f, dot(d, lampDir));
      c = c + v3(3.2f, 2.1f, 1.1f) * powf(dl, 18.0f) + v3(0.50f, 0.32f, 0.16f) * powf(dl, 3.0f);
      // Warm side room bounce
      float df = fmaxf(0.0f, dot(d, fillDir));
      c = c + v3(0.55f, 0.40f, 0.28f) * powf(df, 4.0f);
      for (int k = 0; k < 3; k++) px[((size_t)y * W + x) * 3 + k] = (&c.x)[k];
    }
  }
  if (!ember::writeEXR(path, px.data(), W, H)) exit(1);
}

// Smooth organic ajitama egg half:
// White mesh UV v: 0.0 = bottom apex, 0.58 = rounded cut rim, 1.0 = inner yolk cup edge
// Yolk mesh UV v:  0.0 = center apex of jammy yolk, 1.0 = outer edge meeting egg white
void addEggHalf(Mesh& m, const M34& X, int matWhite, int matYolk) {
  const float rx = 0.0175f, rz = 0.0230f, ry = 0.0145f;
  const float ykR = 0.0102f, ykZ = 0.0114f, ykOffZ = -0.0018f; // yolk sits slightly toward wider end

  // 1. Egg white: continuous smooth shell wrapping over a soft 1.4mm beveled edge onto the flat cut face
  param(m, X, 36, 22, matWhite, [=](float u, float v) {
    float th = u * 6.2831853f;
    float taper = 1.0f - 0.16f * sinf(th);
    float ox = rx * cosf(th) * taper;
    float oz = rz * sinf(th);
    float ix = ykR * cosf(th);
    float iz = ykOffZ + ykZ * sinf(th);
    if (v <= 0.56f) {
      // Lower curved ovoid shell (bottom apex v=0 to near rim v=0.56)
      float ph = (1.0f - v / 0.56f) * 1.5707963f; // PI/2 -> 0
      float cp = cosf(ph), sp = sinf(ph);
      return v3(ox * cp, -ry * sp, oz * cp);
    } else if (v <= 0.68f) {
      // Soft rounded bevel lip (1.4mm radius feel)
      float t = (v - 0.56f) / 0.12f;
      float ang = t * 1.5707963f;
      float rScale = 1.0f - 0.075f * (1.0f - cosf(ang));
      float y = -0.0014f * (1.0f - sinf(ang));
      return v3(ox * rScale, y, oz * rScale);
    } else {
      // Smooth slightly recessed cut face meeting the yolk cavity
      float t = (v - 0.68f) / 0.32f;
      float x = flerp(ox * 0.925f, ix * 0.96f, t);
      float z = flerp(oz * 0.925f, iz * 0.96f, t);
      float y = -0.0005f * t * t;
      return v3(x, y, z);
    }
  });

  // 2. Jammy yolk dome: gently domed center rising softly from the cut white
  param(m, X, 28, 14, matYolk, [=](float u, float v) {
    float th = u * 6.2831853f;
    float ph = (1.0f - v) * 1.5707963f; // v=0 at center top, v=1 at rim
    float cp = cosf(ph), sp = sinf(ph);
    float x = ykR * cosf(th) * cp;
    float z = ykOffZ + ykZ * sinf(th) * cp;
    // Slight jammy dimple/soft dome profile
    float y = 0.0038f * powf(sp, 0.82f) - 0.0004f;
    return v3(x, y, z);
  });
}

// Rolled braised chashu pork belly slice with wavy organic outline, beveled rim, and slight curl
// UV v: 0.0..0.35 = bottom face, 0.35..0.55 = seared rounded outer rind, 0.55..1.0 = top marbled face (center at v=1)
void addChashuSlice(Mesh& m, const M34& X, float radius, float thick, float seed, int mat) {
  param(m, X, 40, 18, mat, [=](float u, float v) {
    float th = u * 6.2831853f;
    // Organic oval + gentle hand-rolled irregularity
    float rEdge = radius * (1.0f + 0.14f * cosf(2.0f * th + seed) + 0.05f * sinf(3.0f * th - seed * 1.7f) + 0.03f * cosf(5.0f * th));
    float rx = rEdge * 1.12f * cosf(th);
    float rz = rEdge * 0.92f * sinf(th);
    // Natural gentle saddle curl of a warm thin pork slice
    auto curlY = [&](float x, float z) {
      return 0.0022f * sinf(x * 48.0f + seed) + 0.0018f * cosf(z * 42.0f - seed);
    };
    if (v <= 0.35f) {
      float t = v / 0.35f;
      float x = rx * t, z = rz * t;
      return v3(x, -thick * 0.5f + curlY(x, z), z);
    } else if (v <= 0.55f) {
      float t = (v - 0.35f) / 0.20f;
      float ang = (t - 0.5f) * 3.14159265f;
      float bulg = 1.0f + 0.04f * cosf(ang);
      float x = rx * bulg, z = rz * bulg;
      return v3(x, thick * 0.5f * sinf(ang) + curlY(x, z), z);
    } else {
      float t = (1.0f - v) / 0.45f; // 1 at rim -> 0 at center
      float x = rx * t, z = rz * t;
      return v3(x, thick * 0.5f + curlY(x, z), z);
    }
  });
}

// Fluted narutomaki (pink-swirl Japanese fishcake slice)
// UV v: 0..0.35 bottom, 0.35..0.55 scalloped edge, 0.55..1.0 top face (1.0 = center)
void addNarutomaki(Mesh& m, const M34& X, int mat) {
  const float baseR = 0.0155f, thick = 0.0042f;
  param(m, X, 60, 14, mat, [=](float u, float v) {
    float th = u * 6.2831853f;
    float flute = 1.0f + 0.075f * cosf(14.0f * th);
    float rx = baseR * 1.08f * flute * cosf(th);
    float rz = baseR * 0.95f * flute * sinf(th);
    if (v <= 0.35f) {
      float t = v / 0.35f;
      return v3(rx * t, -thick * 0.5f, rz * t);
    } else if (v <= 0.55f) {
      float t = (v - 0.35f) / 0.20f;
      return v3(rx, flerp(-thick * 0.5f, thick * 0.5f, t), rz);
    } else {
      float t = (1.0f - v) / 0.45f;
      return v3(rx * t, thick * 0.5f, rz * t);
    }
  }, false, 1, 1, true);
}

// Varied chopped scallion (negi) ring with diagonal cut feel
void addScallionRing(Mesh& m, V3 pos, float r, float h, float rotY, float tiltX, float tiltZ, int mat) {
  M34 X = Mt(pos) * Mry(rotY) * Mrx(tiltX) * Mrz(tiltZ);
  float thick = r * 0.25f;
  // Closed thin-walled annular ring via revolve
  std::vector<float> rs = {r - thick, r, r, r - thick, r - thick};
  std::vector<float> ys = {0.0f, 0.0f, h, h, 0.0f};
  revolve(m, X, 16, rs, ys, mat);
}

// Crisp slightly curved nori seaweed sheet
void addNoriSheet(Mesh& m, const M34& X, float halfW, float height, float curl, int mat) {
  param(m, X, 12, 16, mat, [=](float u, float v) {
    float x = (u - 0.5f) * 2.0f * halfW;
    float y = v * height;
    // Gentle organic bend & crinkle
    float z = curl * (v * v) + 0.0014f * sinf(u * 9.0f + v * 5.0f) * v;
    return v3(x, y, z);
  });
}

// Saddle-shaped Japanese ceramic hashioki (chopstick rest)
void addHashioki(Mesh& m, const M34& X, int mat) {
  const float hx = 0.022f, hz = 0.0095f, hy = 0.0055f;
  param(m, X, 24, 16, mat, [=](float u, float v) {
    float th = u * 6.2831853f;
    float ph = (v - 0.5f) * 3.14159265f;
    float cp = cosf(ph), sp = sinf(ph);
    float e = 0.35f;
    float x = hx * sgnpow(cp, e) * sgnpow(cosf(th), e);
    float z = -hz * sgnpow(cp, e) * sgnpow(sinf(th), e);
    float y = hy * sgnpow(sp, e);
    // Gentle dip in the top center so the chopsticks sit naturally in the groove
    if (y > 0) y -= 0.0020f * expf(-x * x / (0.011f * 0.011f)) * (y / hy);
    return v3(x, y + hy, z);
  });
}

} // namespace

// ------------------------------------------------------------------ Device Shaders
struct RamenDevice {
  static __device__ __forceinline__ void pattern(int id, const Mat& M, int, Surf& s, bool, const M34&, float) {
    V3 p = s.po;
    if (id == P_BOWL) {
      // Artisanal two-tone Japanese stoneware: dark charcoal-indigo outside, warm speckled stoneware inside,
      // subtle potter's-wheel throwing rings, and toasted iron-brown rim glaze
      float h = p.y - 0.004f;
      float ring = sinf(h * 720.0f + fbm(p * 30.0f, 2) * 2.0f);
      float speck = vnoise(p * 320.0f);
      float fine = fbm(p * 85.0f, 3);
      // Detect inner vs outer bowl surface using radial normal direction relative to bowl axis (-0.032, -0.012)
      float rx = p.x + 0.032f, rz = p.z + 0.012f;
      float radialDot = rx * s.no.x + rz * s.no.z;
      float innerMask = smooth(0.002f, -0.006f, radialDot) * smooth(0.091f, 0.080f, h);
      V3 outerBody = lerp(v3(0.032f, 0.038f, 0.052f), v3(0.055f, 0.062f, 0.078f), fine);
      V3 innerBody = lerp(v3(0.18f, 0.16f, 0.14f), v3(0.28f, 0.25f, 0.21f), fine);
      V3 body = lerp(outerBody, innerBody, innerMask);
      // Warm iron-brown toasted ceramic glaze near the rim lip
      float rimMask = smooth(0.082f, 0.091f, h + (fine - 0.5f) * 0.004f);
      V3 rimCol = lerp(v3(0.16f, 0.095f, 0.055f), v3(0.25f, 0.16f, 0.095f), speck);
      // Subtle iron mineral flecks across stoneware
      float fleck = smooth(0.76f, 0.88f, speck);
      s.alb = lerp(body, rimCol, rimMask) * (0.94f + 0.06f * ring) + v3(0.03f, 0.025f, 0.02f) * fleck;
      s.rough = flerp(0.11f, 0.22f, rimMask * 0.6f + fine * 0.4f);
      // Subtle horizontal throwing ring bump on normal
      s.n = norm(s.n + v3(0, 0.035f * cosf(h * 720.0f), 0));
    } else if (id == P_BROTH) {
      // Clear shoyu broth with subtle hot-liquid micro-ripples and glistening golden aroma oil droplets (chiyu)
      float rip1 = fbm(v3(p.x * 55.0f, 0.3f, p.z * 55.0f), 3);
      float rip2 = fbm(v3(p.x * 55.0f + 7.1f, 1.4f, p.z * 55.0f + 3.2f), 3);
      // Scattered circular golden oil droplets via 2D lattice cells
      float scale = 82.0f;
      float gx = p.x * scale, gz = p.z * scale;
      int ix = (int)floorf(gx), iz = (int)floorf(gz);
      float fx = gx - ix, fz = gz - iz;
      unsigned h1 = hcell(ix, iz, 11);
      float ox = 0.22f + 0.56f * h01(h1);
      float oz = 0.22f + 0.56f * h01(h1 ^ 0x51a3u);
      float rad = 0.15f + 0.30f * h01(h1 ^ 0x9b2du);
      float present = h01(h1 ^ 0x1337u) > 0.38f ? 1.0f : 0.0f;
      float dx = fx - ox, dz = fz - oz;
      float dist = sqrtf(dx * dx + dz * dz);
      float oil = present * smooth(rad, rad * 0.65f, dist);
      // Subtle convex lens meniscus bump at each oil droplet rim
      float rimSlope = present * smooth(rad * 1.05f, rad * 0.78f, dist) * smooth(rad * 0.35f, rad * 0.85f, dist);
      float invD = dist > 1e-4f ? 1.0f / dist : 0.0f;
      V3 nPert = v3((rip1 - 0.5f) * 0.022f + dx * invD * rimSlope * 0.13f,
                    0.0f,
                    (rip2 - 0.5f) * 0.022f + dz * invD * rimSlope * 0.13f);
      s.n = norm(s.n + nPert);
      // Luminous clear amber shoyu tint; oil droplets gleam richer golden-amber
      V3 brothTint = v3(0.90f, 0.66f, 0.26f);
      V3 oilTint   = v3(0.98f, 0.80f, 0.32f);
      s.trans = lerp(brothTint, oilTint, oil * 0.75f);
    } else if (id == P_NOODLE) {
      // Wet golden wheat ramen noodles (chukamen)
      float n = fbm(p * 140.0f, 2);
      s.alb = lerp(v3(0.84f, 0.66f, 0.30f), v3(0.95f, 0.80f, 0.42f), n);
      s.rough = 0.14f + 0.08f * n; // wet broth coating
    } else if (id == P_EGG_WHITE) {
      // Ajitama soy-marinated egg white: amber-brown marinated exterior, creamy ivory cut face with soy-stained rim
      float n = fbm(p * 160.0f, 2);
      V3 outsideCol = lerp(v3(0.42f, 0.24f, 0.11f), v3(0.55f, 0.34f, 0.17f), n);
      V3 insideCol  = lerp(v3(0.88f, 0.85f, 0.78f), v3(0.94f, 0.91f, 0.85f), n);
      // v <= 0.56 is outer skin, 0.56..0.74 is soy-marinated penetration gradient on the cut face
      float cutMask = smooth(0.58f, 0.76f, s.v);
      s.alb = lerp(outsideCol, insideCol, cutMask);
      s.rough = flerp(0.11f, 0.16f, cutMask);
    } else if (id == P_EGG_YOLK) {
      // Authentic jammy ramen ajitama yolk: deep translucent-looking burnt-orange center -> creamy golden-orange edge
      float n = fbm(p * 200.0f, 3);
      float r = clampf(s.v + (n - 0.5f) * 0.08f, 0.0f, 1.0f);
      V3 jamCenter = v3(0.78f, 0.17f, 0.008f); // rich glossy jammy amber-orange heart
      V3 midYolk   = v3(0.94f, 0.36f, 0.018f); // vibrant deep orange
      V3 outerYolk = v3(0.96f, 0.58f, 0.065f); // slightly firmer golden-orange outer band
      V3 col = r < 0.58f ? lerp(jamCenter, midYolk, r / 0.58f)
                         : lerp(midYolk, outerYolk, (r - 0.58f) / 0.42f);
      s.alb = col;
      s.rough = flerp(0.06f, 0.20f, r * r); // glossy wet jam center, slightly more matte outer ring
      s.n = norm(s.n + v3((n - 0.5f) * 0.04f, 0.0f, (vnoise(p * 260.0f) - 0.5f) * 0.04f));
    } else if (id == P_CHASHU) {
      // Braised rolled pork belly: dark soy-caramelized sear rind + organic marbled pork & translucent-look fat
      float n1 = fbm(p * 95.0f, 3);
      float n2 = fbm(p * 260.0f, 3);
      float fiber = fbm(v3(p.x * 420.0f, p.y * 120.0f, p.z * 160.0f), 2);
      float r = s.v < 0.35f ? (s.v / 0.35f) : (s.v > 0.55f ? (1.0f - s.v) / 0.45f : 1.0f);
      float ang = s.u * 6.2831853f;
      // Organic irregular rolled belly marbling (less uniform, more meat-heavy with thin juicy fat ribbons)
      float spiral = sinf(r * 11.5f + ang * 1.0f + (n1 - 0.5f) * 5.8f + (n2 - 0.5f) * 2.2f);
      float fatBand = smooth(0.42f, 0.82f, spiral) * (0.45f + 0.55f * n1);
      // Tender braised pork belly meat with subtle sear mottling & fibrous grain
      V3 leanMeat = lerp(v3(0.28f, 0.14f, 0.10f), v3(0.50f, 0.28f, 0.21f), n1 * 0.55f + fiber * 0.45f);
      V3 fatCol   = lerp(v3(0.68f, 0.54f, 0.40f), v3(0.82f, 0.71f, 0.56f), n2);
      V3 sliceCol = lerp(leanMeat, fatCol, fatBand * 0.72f);
      // Caramelized dark soy-braised & lightly torched outer sear rind
      float rindMask = smooth(0.80f, 0.95f, r + (n1 - 0.5f) * 0.10f);
      V3 rindCol = lerp(v3(0.08f, 0.032f, 0.015f), v3(0.20f, 0.082f, 0.035f), n2);
      s.alb = lerp(sliceCol, rindCol, rindMask);
      s.rough = flerp(0.26f, 0.11f, fatBand) * (1.0f - 0.15f * rindMask);
      s.n = norm(s.n + v3((fiber - 0.5f) * 0.18f, 0.0f, (n2 - 0.5f) * 0.16f));
    } else if (id == P_NARUTO) {
      // Fluted white fishcake with classic pink spiral on cut face
      float r = s.v < 0.35f ? (s.v / 0.35f) : (s.v > 0.55f ? (1.0f - s.v) / 0.45f : 1.0f);
      float ang = s.u * 6.2831853f;
      // Archimedean spiral arm for r in [0.06, 0.68]
      float sw = sinf(r * 22.0f - ang);
      float spiralMask = smooth(0.55f, 0.80f, sw) * smooth(0.72f, 0.62f, r) * smooth(0.05f, 0.12f, r);
      // Pink tint also on outer scalloped rim
      float rimPink = smooth(0.92f, 0.99f, r);
      V3 fishWhite = v3(0.93f, 0.91f, 0.87f);
      V3 swirlPink = v3(0.92f, 0.34f, 0.44f);
      s.alb = lerp(fishWhite, swirlPink, fmaxf(spiralMask, rimPink * 0.85f));
      s.rough = 0.24f;
    } else if (id == P_NORI) {
      // Crisp roasted dark seaweed sheet with fibrous speckles and wet glossy lower edge
      float fib = fbm(p * 320.0f, 3);
      float speck = vnoise(p * 550.0f);
      V3 dryNori = lerp(v3(0.014f, 0.024f, 0.011f), v3(0.032f, 0.048f, 0.022f), fib * 0.7f + speck * 0.3f);
      float wet = smooth(0.32f, 0.08f, s.v); // lower edge dipped into hot broth
      s.alb = dryNori * flerp(1.0f, 0.65f, wet);
      s.rough = flerp(0.55f, 0.12f, wet);
      s.n = norm(s.n + v3((fib - 0.5f) * 0.18f, (speck - 0.5f) * 0.12f, 0.0f));
    } else if (id == P_SCALLION) {
      // Fresh chopped green onion varying from crisp pale green-white to rich emerald
      float n = fbm(p * 180.0f, 2);
      float grad = smooth(0.15f, 0.85f, fbm(p * 35.0f, 2));
      V3 paleGreen = v3(0.42f, 0.68f, 0.24f);
      V3 deepGreen = v3(0.06f, 0.38f, 0.08f);
      s.alb = lerp(deepGreen, paleGreen, grad * 0.65f + n * 0.35f);
      s.rough = 0.16f + 0.06f * n;
    } else if (id == P_BAMBOO) {
      // Natural split bamboo placemat slats: longitudinal fibers, subtle slat-to-slat warmth, occasional nodes
      int slatId = (int)floorf(p.z / 0.0066f);
      float tone = 0.86f + 0.26f * h01(unsigned(slatId + 1000) * 2654435761u);
      float grain = fbm(v3(p.x * 16.0f, p.y * 120.0f, p.z * 220.0f), 3);
      // Subtle bamboo node band
      float nodeX = fract((p.x + h01(unsigned(slatId + 33)) * 0.25f) * 6.0f);
      float node = smooth(0.46f, 0.50f, nodeX) * smooth(0.54f, 0.50f, nodeX);
      V3 lightB = v3(0.76f, 0.61f, 0.36f);
      V3 darkB  = v3(0.50f, 0.36f, 0.18f);
      s.alb = lerp(darkB, lightB, grain) * tone * (1.0f - 0.28f * node);
      s.rough = 0.28f + 0.14f * (1.0f - grain);
    } else if (id == P_CHOPSTICK) {
      // Dark rosewood chopsticks with subtle wood grain and twin gold lacquer accent rings near the handle (z > 0)
      float grain = fbm(v3(p.x * 180.0f, p.y * 180.0f, p.z * 24.0f), 3);
      V3 wood = lerp(v3(0.11f, 0.045f, 0.024f), v3(0.24f, 0.11f, 0.055f), grain);
      // Gold accent rings near the thick handle end (z = +0.068 and +0.076)
      float ring1 = smooth(0.0018f, 0.0008f, fabsf(p.z - 0.068f));
      float ring2 = smooth(0.0014f, 0.0006f, fabsf(p.z - 0.076f));
      float gold = fmaxf(ring1, ring2);
      if (gold > 0.5f) {
        s.type = M_METAL;
        s.alb = v3(0.92f, 0.72f, 0.28f);
        s.rough = 0.16f;
      } else {
        s.alb = wood;
        s.rough = 0.12f + 0.06f * grain;
      }
    }
  }
};

struct RamenScene : RamenDevice {
  static constexpr float fps = 24, duration = 1;

  void options(ember::Cli& cli) {
    cli.args.maxDepth = 6; // multi-bounce transmission through clear broth and glossy reflections
  }

  void build(Model& m) {
    // ------------------------------------------------------------------ HDRI Environment
    std::filesystem::create_directories("out");
    writeRamenEnv("out/ramen_env.exr");
    m.envMap("out/ramen_env.exr", 0.90f, 0.0f);

    // ------------------------------------------------------------------ Materials
    // Warm walnut wooden counter planks (no black void!)
    int matTable = m.add("table", M_PLASTIC, v3(0.24f, 0.14f, 0.08f), 0.34f, P_PLANKS, v3(0.11f, 0.06f, 0.03f), v3(0), 0.12f);
    m.mats[matTable].p1 = 0.85f;
    // Warm cedar dining room wall backdrop behind counter
    int matWall = m.add("wall", M_DIFFUSE, v3(0.20f, 0.13f, 0.08f), 0.7f, P_WOOD, v3(0.12f, 0.07f, 0.04f));

    // Split bamboo placemat & cotton cord
    int matBamboo = m.add("bamboo", M_PLASTIC, v3(0.68f, 0.52f, 0.30f), 0.32f, P_BAMBOO);
    int matString = m.add("string", M_DIFFUSE, v3(0.76f, 0.71f, 0.60f), 0.85f);

    // Artisanal Japanese stoneware donburi bowl
    int matBowl = m.add("bowl", M_PLASTIC, v3(0.05f, 0.055f, 0.07f), 0.12f, P_BOWL);

    // Clear, translucent golden-amber shoyu broth with micro-ripples & aroma oil droplets
    int matBroth = m.add("broth", M_THIN, v3(0), 0.0f, P_BROTH, v3(0.84f, 0.56f, 0.20f));

    // Wavy golden wheat ramen noodles
    int matNoodle = m.add("noodle", M_PLASTIC, v3(0.90f, 0.73f, 0.38f), 0.18f, P_NOODLE);

    // Ajitama soft-boiled marinated eggs
    int matEggWhite = m.add("egg_white", M_PLASTIC, v3(0.92f, 0.89f, 0.83f), 0.15f, P_EGG_WHITE);
    int matEggYolk  = m.add("egg_yolk",  M_PLASTIC, v3(0.94f, 0.38f, 0.02f), 0.10f, P_EGG_YOLK);

    // Braised rolled chashu pork belly
    int matChashu = m.add("chashu", M_PLASTIC, v3(0.55f, 0.34f, 0.26f), 0.22f, P_CHASHU);

    // Narutomaki pink-swirl fishcake
    int matNaruto = m.add("naruto", M_PLASTIC, v3(0.92f, 0.90f, 0.86f), 0.24f, P_NARUTO);

    // Crisp roasted nori seaweed
    int matNori = m.add("nori", M_PLASTIC, v3(0.02f, 0.03f, 0.016f), 0.50f, P_NORI);

    // Fresh chopped scallions (negi)
    int matScallion = m.add("scallion", M_PLASTIC, v3(0.14f, 0.52f, 0.14f), 0.18f, P_SCALLION);

    // Dark rosewood chopsticks with gold lacquer bands & celadon ceramic hashioki
    int matChopsticks = m.add("chopsticks", M_PLASTIC, v3(0.18f, 0.08f, 0.04f), 0.14f, P_CHOPSTICK);
    int matHashioki   = m.add("hashioki",   M_PLASTIC, v3(0.62f, 0.74f, 0.68f), 0.08f);

    // ------------------------------------------------------------------ Table & Backdrop
    box(m.stat, Mid(), v3(0, -0.02f, 0), v3(1.20f, 0.02f, 1.00f), matTable);
    // Warm wooden counter backdrop wall behind the table so top of frame has soft bokeh depth
    box(m.stat, Mid(), v3(0, 0.22f, -0.42f), v3(1.20f, 0.30f, 0.02f), matWall);

    // ------------------------------------------------------------------ Bamboo Placemat (Makisu)
    const int nSlats = 42;
    const float slatZ0 = -0.135f, slatSpacing = 0.0066f, slatR = 0.0027f;
    for (int i = 0; i < nSlats; i++) {
      float z = slatZ0 + i * slatSpacing;
      // Slightly flattened split-bamboo slats with tiny natural length jitter
      float jx = 0.0008f * sinf(i * 3.7f);
      M34 X = Mt(v3(jx, slatR * 0.72f, z)) * Ms3(v3(1.0f, 0.72f, 1.0f)) * Mrz(1.5707963f);
      cyl(m.stat, X, slatR, -0.180f, 0.180f, matBamboo, 12, true);
    }
    // Woven cotton binding threads lacing over the slats at three columns
    for (float xTie : {-0.140f, 0.0f, 0.140f}) {
      std::vector<V3> tPts;
      for (int i = 0; i < nSlats; i++) {
        float z = slatZ0 + i * slatSpacing;
        tPts.push_back(v3(xTie, slatR * 1.48f, z));
        if (i + 1 < nSlats) tPts.push_back(v3(xTie, slatR * 1.10f, z + slatSpacing * 0.5f));
      }
      std::vector<float> tRad(tPts.size(), 0.00075f);
      tube(m.stat, tPts, tRad, 6, matString, true);
    }

    // ------------------------------------------------------------------ Artisanal Donburi Bowl
    const V3 bowlCenter = v3(-0.032f, slatR * 1.44f, -0.012f);
    {
      std::vector<float> r, y;
      // Foot ring
      r.push_back(0.000f); y.push_back(0.003f);
      r.push_back(0.038f); y.push_back(0.003f);
      r.push_back(0.042f); y.push_back(0.000f);
      r.push_back(0.044f); y.push_back(0.011f);
      // Flared outer stoneware wall
      for (int i = 0; i <= 24; i++) {
        float s = (float)i / 24;
        r.push_back(0.044f + 0.062f * powf(s, 0.68f));
        y.push_back(0.011f + 0.080f * s);
      }
      // Smooth rounded ceramic lip
      r.push_back(0.1065f); y.push_back(0.0928f);
      r.push_back(0.1045f); y.push_back(0.0942f);
      r.push_back(0.1018f); y.push_back(0.0938f);
      r.push_back(0.0998f); y.push_back(0.0915f);
      // Inner bowl wall down to inner floor
      for (int i = 24; i >= 0; i--) {
        float s = (float)i / 24;
        r.push_back(0.032f + 0.0678f * powf(s, 0.72f));
        y.push_back(0.018f + 0.0735f * s);
      }
      r.push_back(0.000f); y.push_back(0.016f);
      revolve(m.stat, Mt(bowlCenter), 72, r, y, matBowl);
    }

    // ------------------------------------------------------------------ Clear Translucent Broth
    const float brothLocalY = 0.068f;
    // Exact inner bowl radius at brothLocalY is ~0.0835m; extend slightly into bowl wall (0.0852m) with subtle meniscus
    {
      std::vector<float> rb = {0.0852f, 0.0832f, 0.0800f, 0.0600f, 0.0300f, 0.0000f};
      std::vector<float> yb = {0.0014f, 0.0004f, 0.0000f, 0.0000f, 0.0000f, 0.0000f};
      revolve(m.stat, Mt(bowlCenter + v3(0, brothLocalY, 0)), 64, rb, yb, matBroth);
    }

    // ------------------------------------------------------------------ Wavy Ramen Noodles (Chukamen)
    // Topping positions in bowl-local XZ so noodles naturally cradle UNDER them without ever clipping through!
    const V3 egg1Loc   = v3(-0.034f, brothLocalY + 0.004f,  0.006f);
    const V3 egg2Loc   = v3(-0.006f, brothLocalY + 0.004f,  0.036f);
    const V3 chashu1Loc = v3( 0.032f, brothLocalY + 0.003f, -0.015f);
    const V3 chashu2Loc = v3( 0.044f, brothLocalY + 0.006f, -0.036f);
    const V3 narutoLoc  = v3( 0.028f, brothLocalY + 0.003f,  0.026f);

    auto clearanceY = [&](float x, float z, float targetY) {
      auto pushUnder = [&](V3 c, float rad, float minDepth) {
        float dx = x - c.x, dz = z - c.z;
        float d = sqrtf(dx * dx + dz * dz);
        if (d < rad) {
          float t = smooth(rad, rad * 0.45f, d);
          targetY = fminf(targetY, flerp(targetY, brothLocalY - minDepth, t));
        }
      };
      pushUnder(egg1Loc,   0.026f, 0.017f);
      pushUnder(egg2Loc,   0.026f, 0.017f);
      pushUnder(chashu1Loc, 0.032f, 0.010f);
      pushUnder(chashu2Loc, 0.032f, 0.010f);
      pushUnder(narutoLoc,  0.019f, 0.008f);
      return targetY;
    };

    // 38 wavy folded strands forming a lush nest visible through the clear amber broth
    for (int strand = 0; strand < 38; strand++) {
      float layer = (strand < 16) ? -0.018f : ((strand < 30) ? -0.008f : -0.0015f);
      float aBase = strand * 0.41f + 0.2f;
      float rBase = 0.014f + 0.052f * ((strand % 7) / 6.0f);
      std::vector<V3> pts;
      for (int k = 0; k < 16; k++) {
        float t = (float)k / 15.0f;
        float ang = aBase + t * 2.55f + 0.14f * sinf(k * 1.9f + strand);
        // Classic chukamen noodle wave/crimp
        float crimp = 0.0024f * sinf(k * 2.7f + strand * 1.3f);
        float rad = fminf(0.072f, rBase + 0.012f * sinf(t * 4.5f + strand * 0.9f) + crimp);
        float nx = rad * cosf(ang);
        float nz = rad * sinf(ang);
        float rawY = brothLocalY + layer + 0.0042f * sinf(k * 1.6f + strand * 0.7f);
        // Slightly mound the open front/left noodle fold above the broth
        if (strand >= 30 && nx < 0.02f && nz > -0.035f) rawY += 0.0032f * sinf(t * PI);
        float ny = clearanceY(nx, nz, rawY);
        pts.push_back(bowlCenter + v3(nx, ny, nz));
      }
      auto sm = curve(pts, 3);
      std::vector<float> nRad(sm.size(), 0.00105f);
      tube(m.stat, sm, nRad, 6, matNoodle, true);
    }

    // ------------------------------------------------------------------ Two Halves of Ajitama Eggs
    {
      M34 X1 = Mt(bowlCenter + egg1Loc + v3(0, 0.0018f, 0)) * Mry(0.35f) * Mrx(0.18f) * Mrz(-0.10f);
      addEggHalf(m.stat, X1, matEggWhite, matEggYolk);
    }
    {
      M34 X2 = Mt(bowlCenter + egg2Loc + v3(0, 0.0018f, 0)) * Mry(-0.55f) * Mrx(0.20f) * Mrz(0.08f);
      addEggHalf(m.stat, X2, matEggWhite, matEggYolk);
    }

    // ------------------------------------------------------------------ Rolled Braised Chashu Pork Slices
    {
      M34 Xc1 = Mt(bowlCenter + chashu1Loc) * Mry(0.75f) * Mrx(0.16f) * Mrz(-0.08f);
      addChashuSlice(m.stat, Xc1, 0.027f, 0.0046f, 0.4f, matChashu);
    }
    {
      M34 Xc2 = Mt(bowlCenter + chashu2Loc) * Mry(1.35f) * Mrx(0.24f) * Mrz(-0.15f);
      addChashuSlice(m.stat, Xc2, 0.028f, 0.0046f, 2.1f, matChashu);
    }

    // ------------------------------------------------------------------ Narutomaki (Fishcake)
    {
      M34 Xna = Mt(bowlCenter + narutoLoc) * Mry(-0.4f) * Mrx(0.22f) * Mrz(0.12f);
      addNarutomaki(m.stat, Xna, matNaruto);
    }

    // ------------------------------------------------------------------ Crisp Nori Seaweed Sheets (2 tucked in rim)
    {
      M34 Xn1 = Mt(bowlCenter + v3(-0.044f, brothLocalY - 0.005f, -0.056f)) * Mry(-0.42f) * Mrx(-0.36f);
      addNoriSheet(m.stat, Xn1, 0.023f, 0.046f, 0.006f, matNori);
    }
    {
      M34 Xn2 = Mt(bowlCenter + v3(-0.015f, brothLocalY - 0.005f, -0.068f)) * Mry(-0.12f) * Mrx(-0.32f);
      addNoriSheet(m.stat, Xn2, 0.022f, 0.044f, 0.005f, matNori);
    }

    // ------------------------------------------------------------------ Chopped Scallions (Negi)
    // Natural cluster near the center plus a few stray floating rings
    float scData[26][3] = {
      { 0.002f,  0.005f, 0.0042f}, { 0.010f,  0.000f, 0.0036f}, {-0.005f, -0.008f, 0.0040f},
      { 0.008f, -0.012f, 0.0034f}, {-0.012f, -0.015f, 0.0038f}, { 0.016f,  0.008f, 0.0044f},
      { 0.004f,  0.014f, 0.0032f}, {-0.002f, -0.022f, 0.0041f}, { 0.012f, -0.005f, 0.0030f},
      {-0.008f,  0.000f, 0.0035f}, { 0.006f, -0.002f, 0.0038f}, {-0.001f, -0.004f, 0.0033f},
      { 0.018f, -0.002f, 0.0036f}, {-0.016f, -0.024f, 0.0040f}, { 0.000f, -0.032f, 0.0035f},
      { 0.022f,  0.014f, 0.0032f}, {-0.052f,  0.032f, 0.0038f}, { 0.042f,  0.042f, 0.0042f},
      {-0.022f,  0.056f, 0.0036f}, { 0.014f,  0.048f, 0.0034f}, {-0.058f, -0.014f, 0.0040f},
      { 0.008f, -0.042f, 0.0035f}, {-0.024f, -0.036f, 0.0037f}, { 0.052f,  0.016f, 0.0033f},
      {-0.006f,  0.010f, 0.0031f}, { 0.004f, -0.016f, 0.0039f}
    };
    for (int i = 0; i < 26; i++) {
      float h = 0.0016f + 0.0010f * ((i % 4) / 3.0f);
      float yOff = brothLocalY - 0.0004f + 0.0008f * (i % 3);
      float tx = 0.22f * sinf(i * 2.3f);
      float tz = 0.22f * cosf(i * 1.9f);
      addScallionRing(m.stat, bowlCenter + v3(scData[i][0], yOff, scData[i][1]),
                      scData[i][2], h, i * 0.9f, tx, tz, matScallion);
    }

    // ------------------------------------------------------------------ Hashioki & Rosewood Chopsticks
    const float matTopY = slatR * 1.44f;
    // Hashioki supports the slim tips toward the back-right; thick gold-banded handles rest toward the front
    const V3 restPos = v3(0.118f, matTopY, -0.048f);
    addHashioki(m.stat, Mt(restPos) * Mry(-0.06f), matHashioki);

    // Pair of tapered rosewood chopsticks resting cleanly in the saddle of the hashioki
    for (int k = 0; k < 2; k++) {
      float xOff = 0.111f + k * 0.012f;
      // Slim tips pointing forward/away (-z) elevated on the hashioki; thick handles resting on mat at +z
      std::vector<V3> cPts = {
        v3(xOff - 0.003f, matTopY + 0.0122f, -0.108f),
        v3(xOff,          matTopY + 0.0098f, -0.048f),
        v3(xOff + 0.005f, matTopY + 0.0036f,  0.112f)
      };
      auto csm = curve(cPts, 6);
      std::vector<float> cRad;
      for (size_t i = 0; i < csm.size(); i++) {
        float s = (float)i / (csm.size() - 1);
        cRad.push_back(flerp(0.0014f, 0.0036f, s));
      }
      tube(m.stat, csm, cRad, 14, matChopsticks, true);
    }

    // ------------------------------------------------------------------ Lights
    m.light({"key"}); // soft side-back food photography key light
    m.light({"rim"}); // warm tabletop accent light
  }

  void instances(float, std::vector<PlacedInst>&) {}

  Camera camera(float) {
    // Appetizing 3/4 food photography composition showing bowl, eggs, chashu, noodles, mat, and chopsticks cleanly in frame
    V3 pos = v3(0.042f, 0.245f, 0.275f);
    V3 tgt = v3(0.000f, 0.062f, -0.002f);
    return Camera{pos, tgt, 34.0f, 0.0028f, len(tgt - pos)};
  }

  float exposure(float) { return 1.15f; }

  void frame(float, ember::Frame& f) {
    // Key light: soft side-back window softbox (classic food photography light that makes broth & yolks glisten)
    f.lights[0] = ember::quadLight(v3(-0.34f, 0.36f, -0.12f),
                                   v3(0.08f, 0.0f, 0.34f),
                                   v3(0.12f, -0.24f, 0.0f),
                                   v3(11.0f, 9.8f, 8.2f));
    // Warm overhead-right fill/accent light
    f.lights[1] = ember::quadLight(v3(0.28f, 0.42f, 0.20f),
                                   v3(-0.26f, 0.0f, 0.0f),
                                   v3(0.0f, -0.10f, 0.24f),
                                   v3(3.8f, 3.2f, 2.5f));

    f.look.bloom = 0.03f;
    f.look.grain = 0.004f;
    f.look.grade = v3(1.02f, 1.00f, 0.97f);
  }
};

static_assert(has_pattern<RamenScene>::value, "RamenScene::pattern signature mismatch");
static_assert(ember::has_host_frame<RamenScene>::value, "RamenScene::frame signature mismatch");

int main(int c, char** v) { return ember::run<RamenScene>(c, v); }
