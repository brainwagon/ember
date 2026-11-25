// bvh.h - binned SAH BVH builder (host). Works on any list of boxes; returns nodes + primitive order.
#pragma once
#include "types.h"
#include <vector>
#include <algorithm>
#include <cfloat>

struct BuildBox { V3 lo, hi; };
inline float area(V3 lo, V3 hi) { V3 d = hi - lo; if (d.x < 0) return 0; return 2 * (d.x * d.y + d.y * d.z + d.z * d.x); }

// nodes are appended to `out` with child indices absolute (base = out.size() at entry)
inline void buildBVH(const std::vector<BuildBox>& boxes, std::vector<int>& order, std::vector<Node>& out, int maxLeaf = 4) {
  int n = (int)boxes.size();
  order.resize(n);
  for (int i = 0; i < n; i++) order[i] = i;
  std::vector<V3> cen(n);
  for (int i = 0; i < n; i++) cen[i] = (boxes[i].lo + boxes[i].hi) * 0.5f;
  int base = (int)out.size();
  out.push_back(Node{});
  struct Job { int node, first, count; };
  std::vector<Job> stack{{base, 0, n}};
  const int NB = 16;
  while (!stack.empty()) {
    Job j = stack.back(); stack.pop_back();
    V3 lo = v3(FLT_MAX), hi = v3(-FLT_MAX), clo = v3(FLT_MAX), chi = v3(-FLT_MAX);
    for (int i = j.first; i < j.first + j.count; i++) {
      const BuildBox& b = boxes[order[i]];
      lo = vmin(lo, b.lo); hi = vmax(hi, b.hi);
      clo = vmin(clo, cen[order[i]]); chi = vmax(chi, cen[order[i]]);
    }
    Node& nd = out[j.node];
    nd.bmin = lo; nd.bmax = hi;
    if (j.count <= maxLeaf) { nd.left = j.first; nd.count = j.count; continue; }
    float best = FLT_MAX; int bestAxis = -1, bestSplit = 0;
    for (int ax = 0; ax < 3; ax++) {
      float a0 = (&clo.x)[ax], a1 = (&chi.x)[ax];
      if (a1 - a0 < 1e-9f) continue;
      V3 blo[NB], bhi[NB]; int cnt[NB] = {0};
      for (int b = 0; b < NB; b++) { blo[b] = v3(FLT_MAX); bhi[b] = v3(-FLT_MAX); }
      float sc = NB / (a1 - a0);
      for (int i = j.first; i < j.first + j.count; i++) {
        int b = std::min(NB - 1, int(((&cen[order[i]].x)[ax] - a0) * sc));
        cnt[b]++; blo[b] = vmin(blo[b], boxes[order[i]].lo); bhi[b] = vmax(bhi[b], boxes[order[i]].hi);
      }
      float la[NB], ra[NB]; int lc[NB], rc[NB];
      V3 l0 = v3(FLT_MAX), l1 = v3(-FLT_MAX); int c = 0;
      for (int b = 0; b < NB - 1; b++) { l0 = vmin(l0, blo[b]); l1 = vmax(l1, bhi[b]); c += cnt[b]; la[b] = area(l0, l1); lc[b] = c; }
      l0 = v3(FLT_MAX); l1 = v3(-FLT_MAX); c = 0;
      for (int b = NB - 1; b > 0; b--) { l0 = vmin(l0, blo[b]); l1 = vmax(l1, bhi[b]); c += cnt[b]; ra[b - 1] = area(l0, l1); rc[b - 1] = c; }
      for (int b = 0; b < NB - 1; b++) {
        if (!lc[b] || !rc[b]) continue;
        float cost = la[b] * lc[b] + ra[b] * rc[b];
        if (cost < best) { best = cost; bestAxis = ax; bestSplit = b; }
      }
    }
    int mid;
    if (bestAxis < 0 || best >= area(lo, hi) * j.count) {
      if (j.count <= 16 && bestAxis < 0) { nd.left = j.first; nd.count = j.count; continue; }
      // fall back to median split along the longest axis
      V3 d = chi - clo; int ax = d.x > d.y ? (d.x > d.z ? 0 : 2) : (d.y > d.z ? 1 : 2);
      mid = j.first + j.count / 2;
      std::nth_element(order.begin() + j.first, order.begin() + mid, order.begin() + j.first + j.count,
                       [&](int a, int b) { return (&cen[a].x)[ax] < (&cen[b].x)[ax]; });
    } else {
      float a0 = (&clo.x)[bestAxis], sc = NB / ((&chi.x)[bestAxis] - a0);
      auto it = std::partition(order.begin() + j.first, order.begin() + j.first + j.count, [&](int p) {
        return std::min(NB - 1, int(((&cen[p].x)[bestAxis] - a0) * sc)) <= bestSplit; });
      mid = int(it - order.begin());
    }
    int L = (int)out.size();
    out.push_back(Node{}); out.push_back(Node{});
    Node& nd2 = out[j.node];
    nd2.left = L; nd2.count = 0;
    stack.push_back({L, j.first, mid - j.first});
    stack.push_back({L + 1, mid, j.first + j.count - mid});
  }
}
