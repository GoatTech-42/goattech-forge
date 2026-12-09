// Run the tree's own manual PID editor (HMI_HM_PID_Value_Set, Set_HM_Value_PID and
// Apply_Encoder from lcd/dwin/creality/dwin.cpp) with the encoder and display stubbed.
// Host simulation only: nothing here drives a heater.
#include <cmath>
#include <cstdint>
#include <cstdio>

#define ENABLED(V) V
#define DWIN_CREALITY_320_LCD 1      // the shipped LCD (dwin_lcd.h)
#define NOLESS(v, n) do { if ((v) < (n)) (v) = (n); } while (0)
#define NOMORE(v, n) do { if ((v) > (n)) (v) = (n); } while (0)
#define LIMIT(v, lo, hi) do { NOLESS(v, lo); NOMORE(v, hi); } while (0)
#define WITHIN(v, lo, hi) ((v) >= (lo) && (v) <= (hi))
#define MBASE(L) (L)
#define MINUNITMULT 10
#define EXTRUDE_MAXLENGTH_e 200
#define PID_dT 0.128f
#define scalePID_i(i) (float(i) * PID_dT)
#define scalePID_d(d) (float(d) / PID_dT)
#define PID_PARAM(F, H) thermalManager.temp_hotend[H].pid.F

enum ENCODER_DiffState { ENCODER_DIFF_NO, ENCODER_DIFF_CW, ENCODER_DIFF_CCW, ENCODER_DIFF_ENTER };
enum { font8x16, Color_White, Color_Bg_Black, Select_Color };
enum { Extruder = 1, HM_SET_PID, HM_PID_Value_Editing };
int checkkey;
struct { bool enabled; int encoderMoveValue; } EncoderRate;
struct { float HM_PID_Temp_Value; float HM_PID_Value[7]; } HMI_ValueStruct;
struct { uint8_t HM_PID_ROW; } HMI_flag;
struct { uint8_t now; } select_hm_set_pid;
struct PIDStub { float Kp, Ki, Kd; };
struct HeaterStub { PIDStub pid; };
struct { HeaterStub temp_hotend[1]; HeaterStub temp_bed; } thermalManager;

ENCODER_DiffState next_state;
ENCODER_DiffState Encoder_ReceiveAnalyze() { return next_state; }
double drawn;
template <typename... T> void DWIN_Draw_FloatValue(T... v) { ((drawn = double(v)), ...); }

// The runner inserts the tree's unmodified Apply_Encoder, Set_HM_Value_PID and
// HMI_HM_PID_Value_Set here.
#include "editor.cpp"

static const char *const row_name[7] = { "", "nozzle P", "nozzle I", "nozzle D", "bed P", "bed I", "bed D" };
static const float defaults[7] = { 0, 20.49f, 3.93f, 26.68f, 123.71f, 14.29f, 713.77f };
static int failures = 0;

static void check(const bool ok, const char *row, const char *what, const double got) {
  printf("%s: manual_pid: %s: %s (got %.4f)\n", ok ? "PASS" : "FAIL", row, what, got);
  failures += !ok;
}

static float gain(const int row) {
  switch (row) {
    case 1: return thermalManager.temp_hotend[0].pid.Kp;
    case 2: return thermalManager.temp_hotend[0].pid.Ki;
    case 3: return thermalManager.temp_hotend[0].pid.Kd;
    case 4: return thermalManager.temp_bed.pid.Kp;
    case 5: return thermalManager.temp_bed.pid.Ki;
    default: return thermalManager.temp_bed.pid.Kd;
  }
}

// Open the editor on a row the way HMI_Hm_Set_PID does.
static void open_row(const int row, const float stored) {
  for (int i = 1; i <= 6; ++i) HMI_ValueStruct.HM_PID_Value[i] = defaults[i];
  thermalManager.temp_hotend[0].pid = { 99, 99, 99 };
  thermalManager.temp_bed.pid = { 99, 99, 99 };
  HMI_ValueStruct.HM_PID_Value[row] = stored;
  select_hm_set_pid.now = row;
  HMI_flag.HM_PID_ROW = row;
  checkkey = HM_PID_Value_Editing;
  HMI_ValueStruct.HM_PID_Temp_Value = HMI_ValueStruct.HM_PID_Value[row] * 100;
  EncoderRate.enabled = true;
}

static void turn(const ENCODER_DiffState dir, const int step) {
  next_state = dir;
  EncoderRate.encoderMoveValue = step;
  HMI_HM_PID_Value_Set();
}

static void confirm() { next_state = ENCODER_DIFF_ENTER; HMI_HM_PID_Value_Set(); }

int main() {
  for (int row = 1; row <= 6; ++row) {
    const char *name = row_name[row];

    // Turn the value down past zero with the fast (100x) encoder rate, then confirm.
    open_row(row, defaults[row]);
    const int turns = int(defaults[row]) + 3;
    bool never_negative = true;
    double lowest_shown = 1e9;
    for (int i = 0; i < turns; ++i) {
      turn(ENCODER_DIFF_CCW, 100);
      if (HMI_ValueStruct.HM_PID_Temp_Value < 0) never_negative = false;
      if (drawn < lowest_shown) lowest_shown = drawn;
    }
    check(never_negative && lowest_shown >= 0, name, "turning down past zero stops at 0.00 on screen", lowest_shown / 100);
    confirm();
    check(HMI_ValueStruct.HM_PID_Value[row] == 0, name, "confirmed value after turning past zero is 0.00", HMI_ValueStruct.HM_PID_Value[row]);
    check(gain(row) == 0 && checkkey == HM_SET_PID && !EncoderRate.enabled, name, "applied gain after turning past zero is 0", gain(row));

    // An ordinary edit inside the range is unchanged: +3 then -1 hundredths.
    open_row(row, defaults[row]);
    turn(ENCODER_DIFF_CW, 1); turn(ENCODER_DIFF_CW, 1); turn(ENCODER_DIFF_CW, 1); turn(ENCODER_DIFF_CCW, 1);
    confirm();
    const float want = (defaults[row] * 100 + 2) / 100;
    const float want_gain = (row == 2 || row == 5) ? scalePID_i(want) : (row == 3 || row == 6) ? scalePID_d(want) : want;
    check(std::fabs(HMI_ValueStruct.HM_PID_Value[row] - want) < 1e-4f && std::fabs(gain(row) - want_gain) < 1e-3f,
          name, "edit inside the range applies the edited value", gain(row));

    // A negative value already stored (older firmware) is not applied on confirm.
    open_row(row, -5);
    confirm();
    check(HMI_ValueStruct.HM_PID_Value[row] >= 0 && gain(row) >= 0, name, "stored -5.00 confirmed unchanged applies no negative gain", gain(row));
  }

  // No new ceiling: a bed Kd above the 3-digit display range (from autotune or M304) stays as edited.
  open_row(6, 1500);
  turn(ENCODER_DIFF_CW, 1);
  confirm();
  check(std::fabs(HMI_ValueStruct.HM_PID_Value[6] - 1500.01f) < 1e-3f, "bed D", "1500.00 + 0.01 is kept (no ceiling added)", HMI_ValueStruct.HM_PID_Value[6]);

  printf("manual_pid driver: %d failed\n", failures);
  return failures ? 1 : 0;
}
