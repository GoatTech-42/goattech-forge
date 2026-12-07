// Host driver for G-code number parsing (Marlin 2.1.3 parity, comparison item 2).
// Builds the tree's own GCodeParser value_float/value_long/value_ulong (and
// dec_to_* when present) and checks each value against 2.1.3's contract.
// The printer's MCU has a 32-bit long; strtol/strtoul are modelled with
// 32-bit saturation below so the port's calls behave as on the target.
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cerrno>
#include <cmath>
#include <climits>

typedef uint32_t millis_t;
#define NO_INLINE __attribute__((noinline))
#define FORCE_INLINE inline
#define SEC_TO_MS(N) millis_t((N) * 1000)
template <class T, class L, class H> static T constrain(T v, L lo, H hi) { return v < lo ? T(lo) : v > hi ? T(hi) : v; }
#define TERN0(O, A) 0
enum AxisEnum { X_AXIS };

// 32-bit long, as on the printer (newlib): out-of-range values saturate.
static int32_t target_strtol(const char *p, char **e, int base) {
  errno = 0; const long long v = strtoll(p, e, base);
  return v > INT32_MAX ? INT32_MAX : v < INT32_MIN ? INT32_MIN : int32_t(v);
}
static uint32_t target_strtoul(const char *p, char **e, int base) {
  const char *q = p; while (*q == ' ' || (*q >= '\t' && *q <= '\r')) ++q;
  const bool neg = *q == '-'; if (neg || *q == '+') ++q;
  errno = 0; const unsigned long long m = strtoull(q, e, base);
  if (m > UINT32_MAX) return UINT32_MAX;
  return neg ? uint32_t(0U - uint32_t(m)) : uint32_t(m);
}
#define strtol target_strtol
#define strtoul target_strtoul

struct GCodeParser {
  static char *value_ptr;
  static bool has_value() { return !!value_ptr; }
  #include "parser-values.inc"
};
char *GCodeParser::value_ptr;
#include "parser-dec.inc"

static int fails;
static char buf[128];
static void set(const char *s) { strcpy(buf, s); GCodeParser::value_ptr = buf; }

static void f(const char *s, const float want) {
  set(s); const float got = GCodeParser::value_float();
  // Exact bits for a non-zero value; 0 and -0 are both 0.
  const bool ok = want == 0 ? got == 0 : memcmp(&got, &want, sizeof got) == 0;
  printf("%s: parser: value_float(\"%s\") = %.9g (want %.9g)\n", ok ? "PASS" : "FAIL", s, got, want);
  if (!ok) ++fails;
  if (strcmp(buf, s)) { printf("FAIL: parser: value_float(\"%s\") changed the buffer\n", s); ++fails; }
}
static void l(const char *s, const int32_t want) {
  set(s); const int32_t got = GCodeParser::value_long(); const bool ok = got == want;
  printf("%s: parser: value_long(\"%s\") = %ld (want %ld)\n", ok ? "PASS" : "FAIL", s, long(got), long(want)); if (!ok) ++fails;
}
static void u(const char *s, const uint32_t want) {
  set(s); const uint32_t got = GCodeParser::value_ulong(); const bool ok = got == want;
  printf("%s: parser: value_ulong(\"%s\") = %lu (want %lu)\n", ok ? "PASS" : "FAIL", s, (unsigned long)got, (unsigned long)want); if (!ok) ++fails;
}
static void b(const char *s, const uint8_t want) {
  set(s); const uint8_t got = GCodeParser::value_byte(); const bool ok = got == want;
  printf("%s: parser: value_byte(\"%s\") = %u (want %u)\n", ok ? "PASS" : "FAIL", s, got, want); if (!ok) ++fails;
}

int main() {
  GCodeParser::value_ptr = nullptr;
  if (GCodeParser::value_float() != 0 || GCodeParser::value_long() != 0 || GCodeParser::value_ulong() != 0) { puts("FAIL: parser: no value reads as 0"); ++fails; }
  else puts("PASS: parser: no value reads as 0");

  // Plain G-code numbers: the same in both readers.
  f("12.5", 12.5f); f("-3", -3.0f); f("+4.25", 4.25f); f("  7", 7.0f); f(".5", 0.5f); f("-.25", -0.25f);
  f("1500 X10", 1500.0f); f("0.1", 0.1f); f("235", 235.0f); f("-0.0125", -0.0125f); f("9999999", 9999999.0f);
  // Reading stops at the first other character: no exponent, no hex.
  f("1e3", 1.0f); f("2E5", 2.0f); f("0x1A", 0.0f); f("5X", 5.0f); f("3.5.2", 3.5f);
  // nan and inf are not numbers in G-code: 2.1.3 reads them as 0. Reader level only:
  // GCodeParser::valid_number() already refuses a parameter value that does not start
  // with a digit, '.' or a sign, so these do not reach the readers from a G-code line.
  f("nan", 0.0f); f("NAN", 0.0f); f("inf", 0.0f); f("-inf", 0.0f); f("Infinity", 0.0f); f("-nan", 0.0f);
  // Only spaces are skipped before the number.
  f("\t7", 0.0f);
  // A coordinate with 5 decimals (8 significant digits), as some slicers write: 2.1.3 rounds
  // it one float step away from strtof (216.082718 vs 216.082703). Reachable from G-code.
  f("216.08271", 0x1.b02a5ap+7f); f("201.27519", 0x1.928ce8p+7f);
  // More than 9 significant digits (2.1.3 golden values).
  f("1234567890", 1234567936.0f); f("123456789012", 123456798720.0f); f("0.1234567891", 0.123456791f);

  l("42", 42); l("-17", -17); l("+5", 5); l(" 9", 9); l("12.7", 12); l("0x10", 0); l("1e3", 1);
  l("2147483647", INT32_MAX); l("2147483648", INT32_MAX); l("99999999999", INT32_MAX);
  l("-2147483648", INT32_MIN); l("-2147483649", INT32_MIN); l("\t5", 0); l("nan", 0);
  // 2.1.3 behavior kept as is (comparison item 11, suspected upstream bug, unverified):
  // the magnitude saturates first and then the sign negates it, so this reads as 1.
  // strtoul (and the port) read it as 4294967295.
  u("-4294967296", 1);
  u("4294967295", UINT32_MAX); u("4294967296", UINT32_MAX); u("-1", 4294967295UL); u("7", 7); u("\t5", 0);
  b("300", 255); b("-4", 0); b("128", 128);

  #if HAS_DEC
    // queue.cpp reads the serial line number, the checksum and a stopped G
    // command's number with dec_to_long() in 2.1.3.
    struct { const char *s; int32_t want; } q[] = { {"123 G1 X5*71", 123}, {"71", 71}, {"-5", -5}, {"\t42", 0}, {"0x1F", 0}, {"99999999999", INT32_MAX}, {"28", 28} };
    for (auto &c : q) {
      const int32_t got = GCodeParser::dec_to_long(c.s); const bool ok = got == c.want;
      printf("%s: parser: dec_to_long(\"%s\") = %ld (want %ld)\n", ok ? "PASS" : "FAIL", c.s, long(got), long(c.want)); if (!ok) ++fails;
    }
  #endif
  printf("parser numbers: %d failed\n", fails);
  return fails ? 1 : 0;
}
