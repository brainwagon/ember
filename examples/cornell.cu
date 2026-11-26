// cornell.cu - Example scene: the Cornell box, lit by a quad light.
//
// The classic test scene: a box with a red wall on the left, a green wall on the right, white floor, back wall and
// ceiling, a tall block and a short block, and one rectangular light in the ceiling.  It shows what a path tracer is
// for: soft shadows from an area light, and colour bleeding (the white blocks and walls pick up red and green).
// What it teaches about Ember: ember::quadLight (a rectangular area light, with no geometry of its own), a Scene
// that has no Environment (rays that leave the box see black), and a Scene option that raises how many bounces a
// path follows.
//
//   bin/ember-build examples/cornell.cu -o out/cornell
//   out/cornell --still 0 --size 800x800 --spp 256 --denoiser oidn --out out/cornell.png
//
// Dimensions and colours.  The geometry is the published Cornell box data (Cornell Program of Computer Graphics,
// https://www.graphics.cornell.edu/online/box/data.html, as used in Goral et al. 1984): the box is 552.8 x 548.8 x
// 559.2 units, the light 130 x 105 units at the ceiling, the tall block 330 and the short block 165 high, the camera at
// (278, 273, -800) looking along +z with a 39.3 degree field of view.  The data are right-handed with the camera
// looking along +z, so +x is to the left of the picture: the red wall is at x = 552 (left), the green at x = 0.  Each
// unit is scaled to 1 cm, so the box is about 5.5 m wide.  The reflectances are the usual RGB approximations of the
// measured spectra (white 0.725 0.71 0.68, red 0.63 0.065 0.05, green 0.14 0.45 0.091), not the spectra themselves.
#include <ember/run.h>

struct CornellExample {
  static constexpr float fps = 24, duration = 1;   // a still: render frame 0

  // 1 published unit = 1 cm
  static V3 P(float x, float y, float z) { return v3(x, y, z) * 0.01f; }

  // A block stands on the floor on a four-sided footprint (the published top corners, in order round it) and rises to
  // the height of those corners: a top and four sides.  The bottom is never seen.
  static void block(Mesh& m, const V3 top[4], int mat) {
    quad(m, P(top[0].x, top[0].y, top[0].z), P(top[1].x, top[1].y, top[1].z), P(top[2].x, top[2].y, top[2].z), P(top[3].x, top[3].y, top[3].z), mat);
    for (int i = 0; i < 4; i++) {
      V3 a = top[i], b = top[(i + 1) % 4];
      quad(m, P(a.x, 0, a.z), P(b.x, 0, b.z), P(b.x, b.y, b.z), P(a.x, a.y, a.z), mat);
    }
  }

  // ---- host side
  // A Scene may set the defaults of Ember's own options.  Args::maxDepth is how many diffuse vertices a path may have
  // (and so, with the light sampled at each, how many bounces of light it follows): the default of 2 gives one
  // bounce, which is too few for a closed box, where most of what the walls show is light that has bounced.
  void options(ember::Cli& cli) { cli.args.maxDepth = 6; }

  void build(Model& m) {
    int white = m.add("white", M_DIFFUSE, v3(0.725f, 0.71f, 0.68f));
    int red = m.add("red", M_DIFFUSE, v3(0.63f, 0.065f, 0.05f));
    int green = m.add("green", M_DIFFUSE, v3(0.14f, 0.45f, 0.091f));
    // The walls, as the published polygons (all faces look into the box; surfaces are two-sided, so winding is free).
    quad(m.stat, P(552.8f, 0, 0), P(0, 0, 0), P(0, 0, 559.2f), P(549.6f, 0, 559.2f), white);                   // floor
    quad(m.stat, P(556, 548.8f, 0), P(556, 548.8f, 559.2f), P(0, 548.8f, 559.2f), P(0, 548.8f, 0), white);     // ceiling
    quad(m.stat, P(549.6f, 0, 559.2f), P(0, 0, 559.2f), P(0, 548.8f, 559.2f), P(556, 548.8f, 559.2f), white);  // back wall
    quad(m.stat, P(0, 0, 559.2f), P(0, 0, 0), P(0, 548.8f, 0), P(0, 548.8f, 559.2f), green);                   // right wall
    quad(m.stat, P(552.8f, 0, 0), P(549.6f, 0, 559.2f), P(556, 548.8f, 559.2f), P(556, 548.8f, 0), red);       // left wall
    // The two blocks, from the published top faces: the short one (165 high) and the tall one (330 high), each turned
    // a little about the vertical.
    const V3 shortTop[4] = {v3(130, 165, 65), v3(82, 165, 225), v3(240, 165, 272), v3(290, 165, 114)};
    const V3 tallTop[4] = {v3(423, 330, 247), v3(265, 330, 296), v3(314, 330, 456), v3(472, 330, 406)};
    block(m.stat, shortTop, white);
    block(m.stat, tallTop, white);
    // The light is declared here and given its shape and radiance each frame (see frame()).  It is not geometry: the
    // ceiling above it needs no hole, and the light is 1 mm below the ceiling plane so that shadow rays reach it.
    m.light({"lamp"});
  }

  void instances(float, std::vector<PlacedInst>&) {}

  // the published camera: position, target, vertical field of view, no depth of field
  Camera camera(float) { return Camera{P(278, 273, -800), P(278, 273, 0), 39.3f, 0, 8.0f}; }

  // The brightness a path tracer reads is radiance, so the light is just the radiance of its surface; the picture's
  // brightness comes from that and exposure().  18.4 15.6 8 is a warm white with a lot of headroom: the light itself
  // shows as saturated white-yellow.
  float exposure(float) { return 1.7f; }

  void frame(float, ember::Frame& f) {
    // a quad light: the centre, the two edge vectors (full length, so it spans the centre +- half of each) and the
    // radiance.  It emits from the side cross(edge1, edge2) points to: with edge1 along +x and edge2 along +z that
    // is straight down.  A fourth argument true would make it two-sided.
    f.lights[0] = ember::quadLight(P(278, 548.7f, 279.5f), P(130, 0, 0), P(0, 0, 105), v3(18.4f, 15.6f, 8.0f));
  }
};

int main(int c, char** v) { return ember::run<CornellExample>(c, v); }
