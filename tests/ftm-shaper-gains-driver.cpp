// Host driver for tests/test-ftm-shaper-gains.sh. Builds the tree's own
// AxisShaping::set_axis_shaping_A() and set_axis_shaping_N()
// (module/ft_motion/shaping.cpp), cut out and resolved for the port's shipped
// flags by the shell script, and checks the gains and delay indices they set.
// Host simulation only, not hardware.
#include <cmath>
#include <complex>
#include <cstdint>
#include <cstdio>
#include <cstring>

#define FTM_FS 1000
#define HAS_FTM_SHAPING 1
#define HAS_FTM_EI_SHAPING 1
#define sq(x) ((x) * (x))
#define POW(x, y) powf(x, y)
#define SQRT(x) sqrtf(x)
#define LROUND(x) lroundf(x)
#define _MAX(a, b) ((a) > (b) ? (a) : (b))
#define _MIN(a, b) ((a) < (b) ? (a) : (b))

#include "shaping-enum.inc"

// ftm_shaping_ni_size with every shaper on, as in the shipped config
constexpr uint8_t ftm_shaping_ni_size = 5;

struct AxisShaping {
  float Ai[ftm_shaping_ni_size];
  int32_t Ni[ftm_shaping_ni_size] = { 0 };
  uint32_t max_i;
  void set_axis_shaping_N(const ftMotionShaper_t shaper, const float f, const float zeta);
  void set_axis_shaping_A(const ftMotionShaper_t shaper, const float zeta, const float vtol);
};

#include "shaping.inc"

static int fails = 0;
static void check(bool ok, const char *name, const char *detail) {
  std::printf("%s: ftm_shaper_gains: %s", ok ? "PASS" : "FAIL", name);
  if (!ok && detail && *detail) std::printf(" (%s)", detail);
  std::printf("\n");
  if (!ok) ++fails;
}

static const char *NAMES[] = { "NONE", "ZV", "ZVD", "ZVDD", "ZVDDD", "EI", "2HEI", "3HEI", "MZV" };

// Independent reference gains, in double. ZV, ZVD, MZV, EI, 2HEI and 3HEI follow
// Klipper's shaper_defs.py (get_zv_shaper .. get_3hump_ei_shaper); ZVDD and ZVDDD are
// the binomial extension of ZVD. K = exp(-zeta*pi/df), df = sqrt(1 - zeta^2).
// Returns the number of impulses, or 0 when the formula itself is undefined.
static int reference(int s, double zeta, double vtol, double A[5], double T[5]) {
  const double df = std::sqrt(1 - zeta * zeta), K = std::exp(-zeta * M_PI / df);
  int n = 0; double half = 0.5;
  switch (s) {
    case 1: A[0] = 1; A[1] = K; n = 2; break;
    case 2: A[0] = 1; A[1] = 2 * K; A[2] = K * K; n = 3; break;
    case 3: A[0] = 1; A[1] = 3 * K; A[2] = 3 * K * K; A[3] = K * K * K; n = 4; break;
    case 4: A[0] = 1; A[1] = 4 * K; A[2] = 6 * K * K; A[3] = 4 * K * K * K; A[4] = K * K * K * K; n = 5; break;
    case 5: A[0] = 0.25 * (1 + vtol); A[1] = 0.5 * (1 - vtol) * K; A[2] = A[0] * K * K; n = 3; break;
    case 6: {
      const double v2 = vtol * vtol, X = std::pow(v2 * (std::sqrt(1 - v2) + 1), 1.0 / 3);
      if (X == 0) return 0;
      A[0] = (3 * X * X + 2 * X + 3 * v2) / (16 * X); A[1] = (0.5 - A[0]) * K; A[2] = A[1] * K; A[3] = A[0] * K * K * K; n = 4;
    } break;
    case 7:
      A[0] = 0.0625 * (1 + 3 * vtol + 2 * std::sqrt(2 * (vtol + 1) * vtol)); A[1] = 0.25 * (1 - vtol) * K;
      A[2] = (0.5 * (1 + vtol) - 2 * A[0]) * K * K; A[3] = A[1] * K * K; A[4] = A[0] * K * K * K * K; n = 5; break;
    case 8: {
      // Klipper get_mzv_shaper: K = exp(-.75 * damping * pi / df), impulses .375 periods apart
      const double k = std::exp(-0.75 * zeta * M_PI / df);
      A[0] = 1 - 1 / std::sqrt(2.0); A[1] = (std::sqrt(2.0) - 1) * k; A[2] = A[0] * k * k; n = 3; half = 0.375;
    } break;
  }
  double sum = 0; for (int i = 0; i < n; ++i) sum += A[i];
  for (int i = 0; i < n; ++i) { A[i] /= sum; T[i] = i * half; }   // T in damped periods
  return n;
}

// Residual vibration (Singer) of impulses A at times t for a mode at f Hz with damping zeta
static double residual(const double *A, const double *t, int n, double f, double zeta) {
  const double w = 2 * M_PI * f, wd = w * std::sqrt(1 - zeta * zeta);
  std::complex<double> s = 0; double tn = t[n - 1];
  for (int i = 0; i < n; ++i) s += A[i] * std::exp(zeta * w * t[i]) * std::polar(1.0, wd * t[i]);
  return std::exp(-zeta * w * tn) * std::abs(s);
}

int main() {
  const float zetas[] = { 0.0f, 0.1f, 0.25f };       // 0.1: shipped X/Y zeta; 0.25: FTM_MAX_DAMPENING
  const float vtols[] = { 0.0f, 0.05f, 1.0f };       // 0.05: shipped vtol; M493 Q accepts 0.0-1.0
  const float freqs[] = { 42.0f, 20.0f };            // 42 Hz: shipped Y; 20 Hz: FTM_MIN_SHAPE_FREQ
  char name[200], detail[300];

  for (int s = 1; s <= 8; ++s) {
    const bool ei = (s >= 5 && s <= 7);
    for (float zeta : zetas) for (int vi = 0; vi < (ei ? 3 : 1); ++vi) {
      const float vtol = ei ? vtols[vi] : 0.05f;
      AxisShaping sh; for (auto &a : sh.Ai) a = -12345.0f;
      sh.set_axis_shaping_A(ftMotionShaper_t(s), zeta, vtol);
      const int n = int(sh.max_i) + 1;

      if (ei) std::snprintf(name, sizeof name, "%s zeta %.2f vtol %.2f", NAMES[s], zeta, vtol);
      else    std::snprintf(name, sizeof name, "%s zeta %.2f", NAMES[s], zeta);

      // 1. Gains: finite, not negative, sum to 1, and match the reference where it is defined
      double A[5], T[5];
      const int rn = reference(s, zeta, vtol, A, T);
      bool finite = true, nonneg = true; double sum = 0, maxerr = 0;
      for (int i = 0; i < n && i < 5; ++i) {
        finite &= std::isfinite(sh.Ai[i]); nonneg &= !(sh.Ai[i] < -1e-7f); sum += sh.Ai[i];
        if (rn && i < rn) maxerr = std::fmax(maxerr, std::fabs(sh.Ai[i] - A[i]));
      }
      const bool count_ok = rn ? (n == rn) : (n == 4);
      bool ok = finite && nonneg && count_ok && std::fabs(sum - 1) < 1e-5 && (!rn || maxerr < 2e-6);
      char a_txt[160] = ""; for (int i = 0; i < n && i < 5; ++i) { char b[32]; std::snprintf(b, sizeof b, "%s%.6g", i ? "," : "", sh.Ai[i]); std::strcat(a_txt, b); }
      std::snprintf(detail, sizeof detail, "Ai={%s} sum=%.6g%s", a_txt, sum,
                    rn ? "" : "; reference undefined at vtol 0, finite gains summing to 1 required");
      if (rn) { char b[64]; std::snprintf(b, sizeof b, " max |Ai-ref|=%.3g", maxerr); std::strncat(detail, b, sizeof detail - std::strlen(detail) - 1); }
      char line[260];
      std::snprintf(line, sizeof line, "%s: gains are finite and sum to 1%s", name,
                    rn ? (s == 8 ? " and match Klipper's MZV" : s <= 4 && s >= 3 ? " and match the binomial ZVD extension" : " and match Klipper's formula")
                       : " (reference formula undefined at vtol 0)");
      check(ok, line, detail);

      // 2. Delay indices for each frequency: the shaping loop reads d_zi[] with these
      for (float f : freqs) {
        AxisShaping t = sh;
        t.set_axis_shaping_N(ftMotionShaper_t(s), f, zeta);
        // N1 as the shaper's own float arithmetic gives it
        const float dff = sqrtf(1.f - zeta * zeta);
        const long n1 = lroundf(((s == 8 ? 0.375f : 0.5f) / f / dff) * FTM_FS);
        bool dok = true;
        // Ni[0] is minus the rounded gain-weighted centroid of the impulse delays,
        // so it needs finite gains and lies between -(max_i * N1) and 0
        double c = 0; for (uint32_t i = 1; i <= sh.max_i; ++i) c += double(sh.Ai[i]) * double(i * n1);
        dok &= std::isfinite(c) && std::fabs(t.Ni[0] + c) <= 0.5 + 1e-3;
        dok &= t.Ni[0] <= 0 && t.Ni[0] >= -long(sh.max_i) * n1;
        for (uint32_t i = 1; i <= sh.max_i; ++i) dok &= (t.Ni[i] - t.Ni[0]) == long(i) * n1;
        std::snprintf(line, sizeof line, "%s at %.0f Hz: delay indices are %ld samples apart, offset by the gain-weighted centroid", name, f, n1);
        std::snprintf(detail, sizeof detail, "Ni[0]=%ld Ni[max]=%ld centroid=%.4g", long(t.Ni[0]), long(t.Ni[sh.max_i]), c);
        check(dok, line, detail);
      }

      // 3. Zero residual vibration at the design frequency and damping (exact impulse times)
      if (s <= 4 || s == 8) {
        const double f = 42.0, df = std::sqrt(1.0 - double(zeta) * zeta), half = (s == 8 ? 0.375 : 0.5);
        double At[5], tt[5];
        for (int i = 0; i < n; ++i) { At[i] = sh.Ai[i]; tt[i] = i * half / f / df; }
        const double r = residual(At, tt, n, f, zeta);
        std::snprintf(line, sizeof line, "%s: no residual vibration at the 42 Hz design frequency", name);
        std::snprintf(detail, sizeof detail, "residual %.4f", r);
        check(std::isfinite(r) && r < 1e-4, line, detail);
      }
    }
  }

  // NONE: one tap of 1, no echoes
  AxisShaping none; none.set_axis_shaping_A(ftMotionShaper_NONE, 0.1f, 0.05f);
  none.set_axis_shaping_N(ftMotionShaper_NONE, 42.0f, 0.1f);
  check(none.max_i == 0 && none.Ai[0] == 1.0f && none.Ni[0] == 0, "NONE: one tap of 1 and no delay", "");

  return fails ? 1 : 0;
}
