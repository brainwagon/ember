// robot.cu - an articulated humanoid robot and a complete walk cycle.
//
// What this Example shows that the others do not: a character rig made of prototypes and placed by forward
// kinematics, every joint of which is one angle in a Pose; a walk that is driven by where the feet are (planted,
// rolling heel to toe, swinging clear) with the legs solved by two-bone inverse kinematics, so the feet do not
// slide; and a Scene command that measures the gait instead of eyeballing it.
//
//   bin/ember-build examples/robot.cu -o out/robot
//   out/robot --still 6 --size 1280x720 --spp 128 --denoiser oidn --out out/robot.png
//   out/robot --size 960x540 --spp 32 --denoiser oidn --out out/robot%04d.png     (two strides: 48 frames, loops)
//   out/robot --pose wave --still 10 ...        (also: stand, tpose; --pose walk is the default)
//   out/robot --gait                            (foot slip, ground contact and joint ranges over one stride)
//
// The rig.  Robot-local axes: +x is the robot's left, +y up, +z forward (right-handed); metres; radians.
// Every part is built in its own frame with its origin at the joint that carries it, hanging along -y.
// Joint angles, all zero in the rest pose (standing straight, arms hanging, hands relaxed open):
//   pelvis    root position, yaw (turn left +), pitch (lean forward +), roll (drop the right hip +)
//   spine     waist bend (forward +), side bend, twist (yaw); chest bend, twist
//   neck      yaw, pitch (nod down +); head tilt (sideways)
//   hip       flex (thigh forward +), abduct (out to the side +), twist (about the pelvis' vertical, applied first)
//   knee      bend (shin back +);  ankle pitch (toes up +), roll;  toe bend (toes up +)
//   shoulder  flex (arm forward +), abduct (out to the side +), twist (about the upper arm's own axis, applied last)
//   elbow     bend (+);  wrist flex (towards the palm +), deviation;  each finger curl (+), thumb curl and spread
// Left and right take the same angles: a positive abduction moves either limb away from the body.
#include <ember/run.h>
#include <filesystem>
#include <cstring>

namespace {
// ------------------------------------------------------------------------------------------------ dimensions
constexpr float HIP_X = 0.10f;       // hip joints either side of the pelvis origin
constexpr float THIGH = 0.44f, SHIN = 0.44f, ANKLE_H = 0.08f;   // ankle joint above the sole
constexpr float HEEL = 0.05f, BALL = 0.13f, TOE_L = 0.07f;      // sole: heel behind, ball ahead of the ankle; toe beyond the ball
constexpr float WAIST_Y = 0.10f, CHEST_Y = 0.14f;               // pelvis -> waist joint -> chest joint
constexpr float SH_X = 0.225f, SH_Y = 0.28f, NECK_Y = 0.36f, NECK_L = 0.07f;
constexpr float UPPER = 0.30f, FORE = 0.27f;
constexpr float PALM = 0.095f, PH1 = 0.034f, PH2 = 0.025f, PH3 = 0.021f;   // palm length, the three phalanges
constexpr float STAND_Y = THIGH + SHIN + ANKLE_H;               // pelvis height with straight legs: 0.96

// the walk
constexpr float CYCLE = 1.0f;        // seconds per stride (two steps)
constexpr float SPEED = 1.0f;        // m/s, so a stride is 1 m
constexpr float START_Z = -1.0f;     // where the pelvis is at t = 0
constexpr float HEEL_STRIKE = 0.25f, TOE_OFF = 0.60f;           // foot pitch at heel strike (toes up) and toe-off (heel up)
constexpr float P_FLAT = 0.10f, P_HEELUP = 0.40f, P_LIFT = 0.62f;   // phases of a leg's stride: flat, heel rise, swing
constexpr float LIFT = 0.055f;       // extra ankle height mid-swing
constexpr float FOOT_X = 0.095f;     // feet land this far either side of the line of walking

constexpr float FING_Z[4] = {0.027f, 0.009f, -0.009f, -0.027f};   // index (front) to little finger
constexpr float FING_S[4] = {0.95f, 1.0f, 0.95f, 0.80f};          // their lengths, relative

inline float smoothstep(float a, float b, float x) { float t = clampf((x - a) / (b - a), 0.f, 1.f); return t * t * (3 - 2 * t); }
inline float fractf(float x) { return x - floorf(x); }

constexpr int SKY_W = 1024, SKY_H = 512;
inline V3 sunDir() { return norm(v3(0.60f, 0.72f, 0.42f)); }
void writeSky(const char* path) {   // a clear afternoon: a blue gradient, a few clouds, a sun of real radiance
  std::vector<float> px((size_t)SKY_W * SKY_H * 3);
  const V3 sd = sunDir(); const float cosSun = cosf(1.5f * PI / 180.0f);
  for (int y = 0; y < SKY_H; y++) for (int x = 0; x < SKY_W; x++) {
    float th = (y + 0.5f) / SKY_H * PI, ph = ((x + 0.5f) / SKY_W - 0.5f) * 2 * PI;
    V3 d = v3(sinf(th) * sinf(ph), cosf(th), -sinf(th) * cosf(ph)), c;
    if (d.y > 0) {
      c = lerp(v3(0.80f, 0.88f, 1.0f), v3(0.16f, 0.34f, 0.80f), powf(d.y, 0.5f));
      float cl = smooth(0.55f, 0.9f, sinf(ph * 3.0f + 2.0f) * sinf(d.y * 8.0f + ph) * 0.5f + 0.5f) * smooth(0.05f, 0.4f, d.y);
      c = lerp(c, v3(1.05f), cl * 0.7f);
    } else c = lerp(v3(0.32f, 0.30f, 0.27f), v3(0.14f, 0.13f, 0.12f), -d.y);
    if (dot(d, sd) > cosSun) c = v3(1500.0f, 1380.0f, 1150.0f);
    for (int k = 0; k < 3; k++) px[((size_t)y * SKY_W + x) * 3 + k] = k == 0 ? c.x : k == 1 ? c.y : c.z;
  }
  if (!ember::writeEXR(path, px.data(), SKY_W, SKY_H)) exit(1);
}

// a closed, lathe-turned limb hanging from its joint: radius rTop at the top, rBot at the bottom, a bulge between
void limb(Mesh& m, const M34& X, float L, float rTop, float rBot, float bulge, int mat) {
  std::vector<float> r{0.0f}, y{-L + 0.012f};
  const int N = 14;
  for (int i = 0; i <= N; i++) {
    float s = (float)i / N, cap = sinf(fminf(1.0f, fminf(s, 1 - s) * 9.0f) * PI * 0.5f);   // rounds both ends
    r.push_back((rBot + (rTop - rBot) * s + bulge * sinf(PI * s)) * (0.55f + 0.45f * cap));
    y.push_back(-L + 0.012f + s * (L - 0.024f));
  }
  r.push_back(0.0f); y.push_back(-0.012f);
  revolve(m, X, 40, r, y, mat);
}
// a hinge actuator: a cylinder across the joint, along local x
void hinge(Mesh& m, V3 c, float r, float halfW, int mat) { cyl(m, Mt(c) * Mrz(PI * 0.5f), r, -halfW, halfW, mat, 28); }

// ------------------------------------------------------------------------------------------------ the Pose
struct Arm { float flex, abduct, twist, elbow, wristFlex, wristDev, curl[4], thumbCurl, thumbSpread; };
struct Leg { float flex, abduct, twist, knee, anklePitch, ankleRoll, toe; };
struct Pose {
  V3 root; float yaw, pitch, roll;
  float waistBend, waistSide, waistTwist, chestBend, chestTwist;
  float neckYaw, neckPitch, headTilt;
  Arm arm[2]; Leg leg[2];   // [0] left (+x), [1] right
};
inline float sideOf(int i) { return i == 0 ? 1.0f : -1.0f; }

Pose restPose() {
  Pose P; memset(&P, 0, sizeof P);
  P.root = v3(0, STAND_Y, 0);
  for (int i = 0; i < 2; i++) {
    Arm& a = P.arm[i]; a.abduct = 0.10f; a.elbow = 0.15f; a.thumbCurl = 0.1f; a.thumbSpread = 0.5f;
    for (int k = 0; k < 4; k++) a.curl[k] = 0.35f + 0.05f * k;
  }
  return P;
}

// The joint frames of a Pose: what forward kinematics produces (each part's object-to-world transform)
struct Rig { M34 pelvis, hip[2], foot[2], toe[2]; };

M34 pelvisFrame(const Pose& P) { return Mt(P.root) * Mry(P.yaw) * Mrz(P.roll) * Mrx(P.pitch); }
M34 hipFrame(const Pose& P, int i) { float s = sideOf(i); return pelvisFrame(P) * Mt(v3(s * HIP_X, 0, 0)) * Mry(s * P.leg[i].twist); }

// Forward kinematics: every part, always in this order (Ember blends each instance with itself across the shutter)
void forward(const Pose& P, std::vector<PlacedInst>& out, Rig* rig = nullptr) {
  const M34 pel = pelvisFrame(P);
  out.push_back({"pelvis", pel});
  const M34 waist = pel * Mt(v3(0, WAIST_Y, 0)) * Mry(P.waistTwist) * Mrz(P.waistSide) * Mrx(P.waistBend);
  out.push_back({"waist", waist});
  const M34 chest = waist * Mt(v3(0, CHEST_Y, 0)) * Mry(P.chestTwist) * Mrx(P.chestBend);
  out.push_back({"chest", chest});
  const M34 neck = chest * Mt(v3(0, NECK_Y, 0)) * Mry(P.neckYaw) * Mrx(P.neckPitch * 0.5f);
  out.push_back({"neck", neck});
  out.push_back({"head", neck * Mt(v3(0, NECK_L, 0)) * Mrx(P.neckPitch * 0.5f) * Mrz(P.headTilt)});

  for (int i = 0; i < 2; i++) {
    const float s = sideOf(i); const Arm& A = P.arm[i];
    // a rotation about z towards the palm: the palms face the body, so towards -x on the left, +x on the right
    auto palmward = [s](float a) { return Mrz(-s * a); };
    const M34 upper = chest * Mt(v3(s * SH_X, SH_Y, 0)) * Mrz(s * A.abduct) * Mrx(-A.flex) * Mry(s * A.twist);
    out.push_back({"upperarm", upper});
    const M34 fore = upper * Mt(v3(0, -UPPER, 0)) * Mrx(-A.elbow);
    out.push_back({"forearm", fore});
    const M34 hand = fore * Mt(v3(0, -FORE, 0)) * palmward(A.wristFlex) * Mrx(-A.wristDev);
    out.push_back({"hand", hand});
    for (int k = 0; k < 4; k++) {   // three phalanges per finger, each curled about its knuckle
      M34 f = hand * Mt(v3(0, -PALM, FING_Z[k])) * palmward(A.curl[k]) * Ms(FING_S[k]);
      out.push_back({"phal1", f});
      f = f * Mt(v3(0, -PH1, 0)) * palmward(A.curl[k] * 1.15f);
      out.push_back({"phal2", f});
      f = f * Mt(v3(0, -PH2, 0)) * palmward(A.curl[k] * 0.85f);
      out.push_back({"phal3", f});
    }
    {   // the thumb, from the palm side of the front edge, down along the fingers (spread swings it forward), curling across the palm
      M34 f = hand * Mt(v3(-s * 0.014f, -0.040f, 0.036f)) * Mrx(-(0.15f + 0.5f * A.thumbSpread)) * palmward(0.15f + A.thumbCurl) * Ms(0.9f);
      out.push_back({"phal1", f});
      f = f * Mt(v3(0, -PH1, 0)) * palmward(A.thumbCurl);
      out.push_back({"phal2", f});
      f = f * Mt(v3(0, -PH2, 0)) * palmward(A.thumbCurl * 0.8f);
      out.push_back({"phal3", f});
    }
  }
  for (int i = 0; i < 2; i++) {
    const float s = sideOf(i); const Leg& L = P.leg[i];
    const M34 hip = hipFrame(P, i);
    const M34 thigh = hip * Mrz(s * L.abduct) * Mrx(-L.flex);
    out.push_back({"thigh", thigh});
    const M34 shin = thigh * Mt(v3(0, -THIGH, 0)) * Mrx(L.knee);
    out.push_back({"shin", shin});
    const M34 foot = shin * Mt(v3(0, -SHIN, 0)) * Mrx(-L.anklePitch) * Mrz(s * L.ankleRoll);
    out.push_back({"foot", foot});
    const M34 toe = foot * Mt(v3(0, -ANKLE_H, BALL)) * Mrx(-L.toe);   // hinged on the sole, where the foot rolls
    out.push_back({"toe", toe});
    if (rig) { rig->hip[i] = hip; rig->foot[i] = foot; rig->toe[i] = toe; }
  }
  if (rig) rig->pelvis = pel;
}

// Two-bone IK: set leg i's hip and knee so its ankle reaches A, and its ankle so the foot is pitched footPitch
// (toes up +) in the world.  Returns the reach used, as a fraction of the straight leg.
float solveLeg(Pose& P, int i, V3 A, float footPitch) {
  const float s = sideOf(i); Leg& L = P.leg[i];
  const M34 hip = hipFrame(P, i);
  const V3 d = xfV(minv(hip), A - xfP(hip, v3(0)));          // the ankle target in the hip's frame
  const float roll = atan2f(d.x, -d.y), r = sqrtf(d.x * d.x + d.y * d.y);
  const float D = fminf(sqrtf(r * r + d.z * d.z), 0.999f * (THIGH + SHIN));
  const float alpha = atan2f(d.z, r);                                                      // towards the target
  const float beta = acosf(clampf((THIGH * THIGH + D * D - SHIN * SHIN) / (2 * THIGH * D), -1.f, 1.f));   // thigh ahead of it
  const float gamma = acosf(clampf((THIGH * THIGH + SHIN * SHIN - D * D) / (2 * THIGH * SHIN), -1.f, 1.f)); // the knee's inside angle
  L.abduct = s * roll; L.flex = alpha + beta; L.knee = PI - gamma;
  // the ankle: whatever turns the shin's frame into the foot's world frame, read back as pitch then roll
  const M34 shinR = hip * Mrz(roll) * Mrx(-L.flex) * Mrx(L.knee);
  M34 R = minv(shinR) * Mrx(-footPitch);
  L.anklePitch = -atan2f(-R.m[6], R.m[10]);
  L.ankleRoll = s * atan2f(-R.m[1], R.m[0]);
  return D / (THIGH + SHIN);
}

// Where a foot is at phase p of its own stride (p = 0 heel strike), planted at plantZ (the ankle's z while flat):
// the ankle's position, the foot's pitch (toes up +) and the toe joint.  Stance rolls over the heel, lies flat,
// then rolls over the ball (the toes stay flat on the ground); swing carries the foot to the next plant.
struct FootState { V3 ankle; float pitch, toe; };
FootState stanceAt(float p, float x, float plantZ) {
  FootState F{v3(x, ANKLE_H, plantZ), 0, 0};
  if (p < P_FLAT) {                       // heel rocker: the heel stays on the ground while the sole comes down
    F.pitch = HEEL_STRIKE * (1 - smoothstep(0, P_FLAT, p));
    F.ankle = v3(x, 0, plantZ - HEEL) + xfV(Mrx(-F.pitch), v3(0, ANKLE_H, HEEL));
  } else if (p > P_HEELUP) {              // heel rise: the ball stays put, the toes stay flat
    F.pitch = -TOE_OFF * smoothstep(P_HEELUP, P_LIFT, p);
    F.ankle = v3(x, 0, plantZ + BALL) + xfV(Mrx(-F.pitch), v3(0, ANKLE_H, -BALL));
    F.toe = -F.pitch;
  }
  return F;
}
FootState footAt(float p, float x, float plantZ) {
  if (p < P_LIFT) return stanceAt(p, x, plantZ);
  const float s = (p - P_LIFT) / (1 - P_LIFT);
  const FootState a = stanceAt(P_LIFT, x, plantZ), b = stanceAt(0, x, plantZ + SPEED * CYCLE);
  const float e = s * s * s * (s * (6 * s - 15) + 10);   // smootherstep: the foot leaves and lands gently
  FootState F;
  F.ankle = v3(x, a.ankle.y + (b.ankle.y - a.ankle.y) * s + LIFT * sinf(PI * powf(s, 0.8f)), a.ankle.z + (b.ankle.z - a.ankle.z) * e);
  F.pitch = a.pitch + (b.pitch - a.pitch) * smoothstep(0.0f, 0.75f, s);
  F.toe = a.toe * (1 - smoothstep(0.0f, 0.35f, s));
  return F;
}

// The walk at time t: the pelvis travels at SPEED with the bob, sway, yaw and roll of a real gait; the feet follow
// footAt(), the legs come from solveLeg(); the arms swing against the legs; the spine and head steady the view.
Pose walkPose(float t, float* reach = nullptr) {
  Pose P = restPose();
  const float ph = t / CYCLE, w = 2 * PI * ph;
  P.root = v3(0.022f * sinf(w - 2 * PI * 0.05f),                     // sway over the standing foot
              0.930f + 0.022f * cosf(2 * w - 4 * PI * 0.30f),         // highest at mid-stance (knee nearly straight), lowest in double support
              START_Z + SPEED * t);
  P.yaw = -0.07f * cosf(w);                                           // the swinging leg's hip comes forward
  P.roll = 0.035f * sinf(w - 2 * PI * 0.05f);                         // the swinging side drops
  P.pitch = 0.03f;
  P.waistTwist = -0.6f * P.yaw; P.chestTwist = -0.6f * P.yaw;         // shoulders turn against the hips
  P.waistSide = -0.7f * P.roll; P.neckYaw = -0.2f * P.yaw; P.neckPitch = 0.04f;
  for (int i = 0; i < 2; i++) {
    const float s = sideOf(i), off = i == 0 ? 0.0f : 0.5f;
    P.leg[i].twist = -s * P.yaw;                                      // keep the feet pointing along the walk
    const float k = floorf(ph + off), p = ph + off - k;               // this leg's stride and phase in it
    const float plantZ = START_Z + SPEED * ((k - off) * CYCLE + 0.3f * CYCLE);   // the hip passes over it at p = 0.3
    const FootState F = footAt(p, s * FOOT_X, plantZ);
    const float rr = solveLeg(P, i, F.ankle, F.pitch);
    if (reach) *reach = fmaxf(*reach, rr);
    P.leg[i].toe = F.toe;
    Arm& a = P.arm[i];                                                // each arm swings with the opposite leg
    a.flex = -0.32f * cosf(w - 2 * PI * off) + 0.05f;
    a.abduct = 0.15f; a.elbow = 0.30f + 0.35f * fmaxf(0.0f, a.flex);
    a.wristFlex = 0.1f;
  }
  return P;
}

Pose standPose(float t) {   // an idle stand: breathing, a slow look around
  Pose P = restPose();
  P.chestBend = 0.015f * sinf(2 * PI * t * 0.5f);
  P.neckYaw = 0.35f * sinf(2 * PI * t * 0.25f); P.neckPitch = 0.08f;
  for (int i = 0; i < 2; i++) { P.leg[i].abduct = 0.04f; P.leg[i].ankleRoll = -0.04f; }
  P.root.y = STAND_Y * cosf(0.04f) + ANKLE_H * (1 - cosf(0.04f)) - 0.001f;
  return P;
}
Pose tPose(float) {
  Pose P = restPose();
  for (int i = 0; i < 2; i++) { Arm& a = P.arm[i]; a.abduct = PI * 0.5f; a.elbow = 0; a.thumbCurl = 0; for (float& c : a.curl) c = 0.02f; }
  return P;
}
Pose wavePose(float t) {   // the right arm out and up, the forearm waving, the head turned to the camera
  Pose P = standPose(0);
  Arm& a = P.arm[1];
  a.abduct = 1.35f; a.twist = PI * 0.5f; a.elbow = 1.45f + 0.35f * sinf(2 * PI * 1.5f * t); a.wristFlex = -0.1f;
  a.thumbCurl = 0.05f; a.thumbSpread = 0.9f; for (float& c : a.curl) c = 0.05f;
  P.neckYaw = 0.45f; P.headTilt = 0.08f * sinf(2 * PI * 0.75f * t); P.waistSide = -0.04f;
  P.arm[0].elbow = 0.25f;
  return P;
}
}  // namespace

struct RobotScene {
  static constexpr float fps = 24, duration = 2 * CYCLE;   // two strides; the camera tracks, so the film loops
  std::string mode = "walk";

  Pose pose(float t) const {
    if (mode == "stand") return standPose(t);
    if (mode == "tpose") return tPose(t);
    if (mode == "wave") return wavePose(t);
    return walkPose(t);
  }

  void build(Model& m) {
    std::filesystem::create_directories("out");
    writeSky("out/robot_sky.exr");
    m.envMap("out/robot_sky.exr", 1.0f, 0.0f);

    const int shell = m.add("shell", M_PLASTIC, v3(0.62f, 0.62f, 0.60f), 0.22f);
    const int accent = m.add("accent", M_PLASTIC, v3(0.80f, 0.22f, 0.03f), 0.30f);
    const int frame = m.add("frame", M_METAL, v3(0.30f, 0.31f, 0.33f), 0.35f);
    const int chrome = m.add("chrome", M_METAL, v3(0.90f, 0.90f, 0.92f), 0.08f);
    const int rubber = m.add("rubber", M_DIFFUSE, v3(0.035f), 0.9f);
    const int visor = m.add("visor", M_PLASTIC, v3(0.01f), 0.04f);
    const int eyes = m.add("eyes", M_DIFFUSE, v3(0.05f), 0.5f, P_NONE, v3(0), v3(0.25f, 2.4f, 3.0f));
    m.glow("eyes", eyes);   // --lights eyes: the visor strip and chest lamp alone
    const int floorM = m.add("floor", M_DIFFUSE, v3(0.50f, 0.49f, 0.46f), 0.6f, P_CHECK, v3(0.32f, 0.31f, 0.30f), v3(0), 0.5f);
    const int ground = m.add("ground", M_DIFFUSE, v3(0.28f, 0.27f, 0.25f), 0.8f);

    // ---- the ground: a finite checkered floor (0.5 m squares, so a 2 m walk loops) and plain ground beyond
    quad(m.stat, v3(-12, 0, 16), v3(12, 0, 16), v3(12, 0, -16), v3(-12, 0, -16), floorM);
    quad(m.stat, v3(-200, -0.002f, 200), v3(200, -0.002f, 200), v3(200, -0.002f, -200), v3(-200, -0.002f, -200), ground);

    // ---- the parts, each in its own frame (origin at its joint, hanging along -y, +z forward)
    {   Proto p;   // pelvis: a rounded block, the hip joints, a dark belt
      roundBox(p.m, Mid(), v3(0, 0.025f, -0.005f), v3(0.15f, 0.07f, 0.10f), 0.035f, shell);
      roundBox(p.m, Mid(), v3(0, 0.085f, -0.005f), v3(0.135f, 0.018f, 0.09f), 0.012f, frame);
      roundBox(p.m, Mid(), v3(0, 0.02f, 0.085f), v3(0.06f, 0.035f, 0.025f), 0.012f, accent);
      for (int s = -1; s <= 1; s += 2) p.s.push_back(SphH{v3(s * HIP_X, 0, 0), 0.068f, frame, -1});
      m.protos["pelvis"] = p; }
    {   Proto p;   // waist: a bellows of rings round a metal core
      cyl(p.m, Mid(), 0.07f, -0.02f, CHEST_Y + 0.02f, frame, 32);
      for (int k = 0; k < 4; k++) cyl(p.m, Mid(), 0.085f - 0.004f * (k & 1), 0.012f + k * 0.034f, 0.030f + k * 0.034f, rubber, 32);
      m.protos["waist"] = p; }
    {   Proto p;   // chest: the torso shell, a backpack, shoulder joints and pads, a stripe and a lamp
      rbox(p.m, Mid(), v3(0, 0.17f, 0.005f), v3(0.175f, 0.175f, 0.115f), 0.32f, shell);
      roundBox(p.m, Mid(), v3(0, 0.18f, -0.13f), v3(0.12f, 0.13f, 0.045f), 0.02f, frame);
      box(p.m, Mid(), v3(0, 0.255f, 0.113f), v3(0.13f, 0.013f, 0.009f), accent);
      cyl(p.m, Mt(v3(0.085f, 0.19f, 0.11f)) * Mrx(PI * 0.5f), 0.022f, -0.004f, 0.012f, eyes, 24);
      cyl(p.m, Mt(v3(0.085f, 0.19f, 0.11f)) * Mrx(PI * 0.5f), 0.030f, -0.004f, 0.008f, frame, 24);
      for (int s = -1; s <= 1; s += 2) {
        p.s.push_back(SphH{v3(s * SH_X, SH_Y, 0), 0.068f, frame, -1});
        rbox(p.m, Mid(), v3(s * (SH_X - 0.01f), SH_Y + 0.045f, 0), v3(0.085f, 0.04f, 0.085f), 0.5f, accent);
      }
      cyl(p.m, Mid(), 0.06f, NECK_Y - 0.03f, NECK_Y + 0.005f, frame, 32);
      m.protos["chest"] = p; }
    {   Proto p;   // neck
      cyl(p.m, Mid(), 0.036f, -0.01f, NECK_L + 0.01f, chrome, 24);
      cyl(p.m, Mid(), 0.045f, 0.02f, 0.035f, frame, 24);
      m.protos["neck"] = p; }
    {   Proto p;   // head: a rounded helmet, a black visor with a glowing strip, ear pods, an antenna
      rbox(p.m, Mid(), v3(0, 0.115f, -0.005f), v3(0.105f, 0.115f, 0.115f), 0.42f, shell);
      rbox(p.m, Mid(), v3(0, 0.125f, 0.055f), v3(0.093f, 0.052f, 0.068f), 0.25f, visor);
      box(p.m, Mid(), v3(0, 0.132f, 0.121f), v3(0.062f, 0.008f, 0.0035f), eyes);
      for (int s = -1; s <= 1; s += 2) hinge(p.m, v3(s * 0.105f, 0.11f, -0.005f), 0.038f, 0.016f, accent);
      cyl(p.m, Mt(v3(0.055f, 0, -0.05f)), 0.0045f, 0.20f, 0.30f, chrome, 12);
      p.s.push_back(SphH{v3(0.055f, 0.30f, -0.05f), 0.012f, accent, -1});
      m.protos["head"] = p; }
    {   Proto p;   // upper arm and elbow hinge
      limb(p.m, Mid(), UPPER, 0.058f, 0.048f, 0.006f, shell);
      cyl(p.m, Mid(), 0.060f, -0.085f, -0.07f, accent, 32);
      hinge(p.m, v3(0, -UPPER, 0), 0.044f, 0.05f, frame);
      m.protos["upperarm"] = p; }
    {   Proto p;   // forearm and wrist
      limb(p.m, Mid(), FORE, 0.050f, 0.036f, 0.006f, shell);
      cyl(p.m, Mid(), 0.034f, -FORE - 0.008f, -FORE + 0.03f, frame, 24);
      m.protos["forearm"] = p; }
    {   Proto p;   // hand: a palm in the y-z plane (palm towards the body), knuckles along its bottom edge
      roundBox(p.m, Mid(), v3(0, -0.05f, 0), v3(0.019f, 0.046f, 0.042f), 0.012f, frame);
      roundBox(p.m, Mid(), v3(0, -0.045f, 0), v3(0.022f, 0.032f, 0.034f), 0.010f, shell);
      p.s.push_back(SphH{v3(0, -0.004f, 0), 0.032f, frame, -1});
      m.protos["hand"] = p; }
    const float PH[3] = {PH1, PH2, PH3};
    for (int k = 0; k < 3; k++) {   // phalanges: a knuckle ball, a rounded segment; the last has a rubber tip
      Proto p; const float L = PH[k], rr = 0.0088f - 0.0008f * k;
      p.s.push_back(SphH{v3(0), rr, frame, -1});
      rbox(p.m, Mid(), v3(0, -L * 0.5f, 0), v3(rr * 0.95f, L * 0.5f, rr * 0.95f), 0.6f, k == 2 ? rubber : shell);
      m.protos[k == 0 ? "phal1" : k == 1 ? "phal2" : "phal3"] = p;
    }
    {   Proto p;   // thigh and knee hinge
      limb(p.m, Mid(), THIGH, 0.078f, 0.060f, 0.010f, shell);
      cyl(p.m, Mid(), 0.082f, -0.12f, -0.10f, accent, 32);
      hinge(p.m, v3(0, -THIGH, 0), 0.056f, 0.062f, frame);
      m.protos["thigh"] = p; }
    {   Proto p;   // shin: a knee cap, a chrome piston behind, the ankle hinge
      limb(p.m, Mid(), SHIN, 0.062f, 0.042f, 0.008f, shell);
      rbox(p.m, Mid(), v3(0, -0.03f, 0.052f), v3(0.042f, 0.048f, 0.022f), 0.5f, accent);
      cyl(p.m, Mt(v3(0, 0, -0.06f)), 0.011f, -0.36f, -0.08f, chrome, 16);
      cyl(p.m, Mt(v3(0, 0, -0.06f)), 0.018f, -0.16f, -0.08f, frame, 16);
      hinge(p.m, v3(0, -SHIN, 0), 0.040f, 0.05f, frame);
      m.protos["shin"] = p; }
    {   Proto p;   // foot: heel to ball, a rubber sole whose bottom is ANKLE_H below the ankle
      roundBox(p.m, Mid(), v3(0, -0.042f, (BALL - HEEL) * 0.5f), v3(0.054f, 0.032f, (BALL + HEEL) * 0.5f), 0.018f, shell);
      roundBox(p.m, Mid(), v3(0, -0.012f, 0.005f), v3(0.045f, 0.025f, 0.05f), 0.015f, frame);
      box(p.m, Mid(), v3(0, -ANKLE_H + 0.005f, (BALL - HEEL) * 0.5f), v3(0.056f, 0.005f, (BALL + HEEL) * 0.5f), rubber);
      m.protos["foot"] = p; }
    {   Proto p;   // toe: hinged at the ball on the sole line (its origin), so it rolls without digging in
      roundBox(p.m, Mid(), v3(0, 0.014f, TOE_L * 0.5f - 0.002f), v3(0.052f, 0.012f, TOE_L * 0.5f), 0.008f, shell);
      box(p.m, Mid(), v3(0, 0.005f, TOE_L * 0.5f - 0.002f), v3(0.054f, 0.005f, TOE_L * 0.5f), rubber);
      m.protos["toe"] = p; }
  }

  void instances(float t, std::vector<PlacedInst>& out) { forward(pose(t), out); }

  Camera camera(float t) {   // a three-quarter view from the robot's left front, tracking its pelvis along the walk
    const float z = mode == "walk" ? START_Z + SPEED * t : 0.0f;
    return Camera{v3(2.5f, 1.25f, z + 2.3f), v3(0.0f, 0.90f, z + 0.12f), 37, 0, 3.4f};
  }
  float exposure(float) { return 0.9f; }

  void options(ember::Cli& cli) {
    cli.opt("--pose", "NAME", "walk (default), stand, tpose or wave", [this](const char* v) {
      mode = v;
      if (mode != "walk" && mode != "stand" && mode != "tpose" && mode != "wave") { fprintf(stderr, "--pose: walk, stand, tpose or wave\n"); exit(2); }
    });
    cli.command("--gait", "", "measure one stride of the walk: foot slip, ground contact, reach and joint ranges", [](const char*) { gaitReport(); });
  }

  // The walk, measured: in stance a foot's contact point must not slide, in swing the sole must clear the ground,
  // and no point of a sole may go below it.  Prints one line per leg and exits.
  static void gaitReport() {
    const int N = 480;
    for (int i = 0; i < 2; i++) {
      float slip = 0, below = 0, minSwing = 1e9f, reach = 0, kneeMax = 0, flexLo = 1e9f, flexHi = -1e9f, ankLo = 1e9f, ankHi = -1e9f;
      V3 anchor{}; int prevSeg = -1;
      for (int n = 0; n < N; n++) {
        const float t = CYCLE * n / N;
        Pose P = walkPose(t, &reach); std::vector<PlacedInst> parts; Rig rig;
        forward(P, parts, &rig);
        const float p = fractf(t / CYCLE + (i == 0 ? 0.0f : 0.5f));
        // the lowest of the sole's points: heel, ball and toe tip, both edges
        float lo = 1e9f;
        for (float x : {-0.054f, 0.054f}) {
          lo = fminf(lo, xfP(rig.foot[i], v3(x, -ANKLE_H, -HEEL)).y);
          lo = fminf(lo, xfP(rig.foot[i], v3(x, -ANKLE_H, BALL)).y);
          lo = fminf(lo, xfP(rig.toe[i], v3(x, 0, TOE_L)).y);
        }
        below = fminf(below, lo);
        if (p > P_LIFT + 0.08f && p < 0.95f) minSwing = fminf(minSwing, lo);
        // the contact point in stance: the heel, then the middle of the sole, then the ball
        V3 C = p < P_FLAT ? xfP(rig.foot[i], v3(0, -ANKLE_H, -HEEL)) : p < P_HEELUP ? xfP(rig.foot[i], v3(0, -ANKLE_H, 0)) : xfP(rig.foot[i], v3(0, -ANKLE_H, BALL));
        const int seg = p < P_FLAT ? 0 : p < P_HEELUP ? 1 : p < P_LIFT ? 2 : 3;   // heel rocker, flat, heel rise, swing
        if (seg != prevSeg) anchor = C;                                            // each stance phase: how far it drifts
        if (seg < 3) slip = fmaxf(slip, len(v3(C.x - anchor.x, 0, C.z - anchor.z)));
        prevSeg = seg;
        const Leg& L = P.leg[i];
        kneeMax = fmaxf(kneeMax, L.knee); flexLo = fminf(flexLo, L.flex); flexHi = fmaxf(flexHi, L.flex);
        ankLo = fminf(ankLo, L.anklePitch); ankHi = fmaxf(ankHi, L.anklePitch);
      }
      const float D = 180 / PI;
      printf("%s leg: stance slip %.2f mm, lowest sole point %.2f mm, swing clearance %.1f mm, reach %.1f%% of the leg\n",
             i == 0 ? "left " : "right", slip * 1000, below * 1000, minSwing * 1000, reach * 100);
      printf("           hip flex %.0f..%.0f deg, knee 0..%.0f deg, ankle %.0f..%.0f deg\n", flexLo * D, flexHi * D, kneeMax * D, ankLo * D, ankHi * D);
    }
    exit(0);
  }
};

static_assert(ember::has_host_exposure<RobotScene>::value && ember::has_host_options<RobotScene>::value,
              "a host hook of RobotScene has the wrong signature (see ember/run.h)");

int main(int c, char** v) { return ember::run<RobotScene>(c, v); }
