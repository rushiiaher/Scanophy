// Scanophy edge firmware: JSON-lines protocol over USB serial (115200 8N1), one JSON object per line.
//
// App -> ESP32
//   {"cmd":"hello"}
//   {"cmd":"measure","stage":"weight|height|spo2|temp|ecg","seconds":N}
//   {"cmd":"cancel"}
// ESP32 -> App
//   {"type":"hello","fw":"0.2","sim":bool,"sensors":{"weight":bool,...}}          (also sent at boot)
//   {"type":"progress","stage":S,"elapsed":s}                                        (once per second)
//   {"type":"ecg","samples":[...]}                                                   (ECG only, 25 samples/line)
//   {"type":"result","stage":S,"values":{...}}
//   {"type":"error","stage":S,"reason":"not_connected|poor_signal|cancelled|bad_command"}
//
//   {"type":"error","stage":S,"reason":"no_finger|leads_off"}                        (real sensors only)
//
// Values are raw physical units; the app applies kiosk calibration:
//   weight -> {"weight_kg"}, height -> {"distance_cm"} (sensor to head), spo2 -> {"spo2","pulse","ir","red"},
//   temp -> {"temp_c","ambient_c"}, ecg -> {"sample_rate","lead_off_pct"} plus the streamed samples
//   (real ECG samples are raw 12-bit ADC counts, 0 while a lead is off).
// Real drivers: MLX90614 + MAX30102 on I2C (SDA 21, SCL 22), AD8232 ECG on GPIO34 (LO+ 32, LO- 33).
// Simulated: weight, height, and any missing sensor in the sim build.
#include <Adafruit_MLX90614.h>
#include <Arduino.h>
#include <ArduinoJson.h>
#include <MAX30105.h>
#include <Wire.h>
#include <spo2_algorithm.h>

#ifndef SCANOPHY_SIM
#define SCANOPHY_SIM 0
#endif

static const char *FW = "0.3";
static const int ECG_HZ = 250;
static const uint8_t ADDR_VL53L1X = 0x29, ADDR_MAX30102 = 0x57, ADDR_MLX90614 = 0x5A;
static const int ECG_PIN = 34, LO_PLUS_PIN = 32, LO_MINUS_PIN = 33;
static const uint32_t FINGER_IR = 50000;  // mean IR below this = no finger on the MAX30102

Adafruit_MLX90614 mlx;
MAX30105 pulseOx;

struct {
  bool weight, height, spo2, temp, ecg;
} present;

static bool i2cHas(uint8_t addr) {
  Wire.beginTransmission(addr);
  return Wire.endTransmission() == 0;
}

static void detect() {
  present.height = i2cHas(ADDR_VL53L1X);
  present.spo2 = i2cHas(ADDR_MAX30102) && pulseOx.begin(Wire, I2C_SPEED_STANDARD, ADDR_MAX30102);
  present.temp = i2cHas(ADDR_MLX90614) && mlx.begin(ADDR_MLX90614, &Wire);
  if (present.spo2) {
    // 100 Hz averaged x4 = 25 samples/s, the rate spo2_algorithm expects (FreqS).
    pulseOx.setup(60, 4, 2, 100, 411, 4096);
    pulseOx.shutDown();  // LEDs off until a measurement
  }
  // HX711 has no ID to probe; set true once its driver is wired in.
  present.weight = false;
  // AD8232 has no ID either; the leads-off pins catch a missing/loose connection during measurement.
  present.ecg = !SCANOPHY_SIM;
}

static void send(JsonDocument &d) {
  serializeJson(d, Serial);
  Serial.println();
}

static void sendError(const char *stage, const char *reason) {
  JsonDocument d;
  d["type"] = "error";
  d["stage"] = stage;
  d["reason"] = reason;
  send(d);
}

static void hello() {
  detect();
  JsonDocument d;
  d["type"] = "hello";
  d["fw"] = FW;
  d["sim"] = (bool)SCANOPHY_SIM;
  JsonObject s = d["sensors"].to<JsonObject>();
  s["weight"] = present.weight;
  s["height"] = present.height;
  s["spo2"] = present.spo2;
  s["temp"] = present.temp;
  s["ecg"] = present.ecg;
  send(d);
}

// True if a {"cmd":"cancel"} (or any new command) arrived; the app only cancels mid-measurement.
static bool cancelled() {
  if (!Serial.available()) return false;
  String line = Serial.readStringUntil('\n');
  return line.indexOf("cancel") >= 0;
}

static float around(float base, float spread) { return base + (random(-1000, 1001) / 1000.0f) * spread; }

static float simEcg(uint32_t n, float bpm) {
  float period = 60.0f / bpm, t = fmodf(n / (float)ECG_HZ, period) / period;
  auto g = [t](float c, float w, float a) { return a * expf(-powf((t - c) / w, 2)); };
  return g(0.2, 0.025, 0.12) - g(0.37, 0.008, 0.15) + g(0.4, 0.01, 1.0) - g(0.43, 0.008, 0.25) + g(0.65, 0.04, 0.3) +
         around(0, 0.02);
}

// Waits `seconds`, reporting progress; false if cancelled.
static bool hold(const char *stage, int seconds) {
  for (int s = 0; s < seconds; s++) {
    for (int i = 0; i < 10; i++) {
      delay(100);
      if (cancelled()) return false;
    }
    JsonDocument d;
    d["type"] = "progress";
    d["stage"] = stage;
    d["elapsed"] = s + 1;
    send(d);
  }
  return true;
}

static bool leadOff() { return digitalRead(LO_PLUS_PIN) == HIGH || digitalRead(LO_MINUS_PIN) == HIGH; }

static void measureEcg(int seconds) {
  const uint32_t total = seconds * ECG_HZ, period = 1000000 / ECG_HZ;
  uint32_t offCount = 0;
  const float bpm = around(75, 10);
  JsonDocument d;
  JsonArray chunk;
  uint32_t next = micros();
  for (uint32_t n = 0; n < total; n++) {
    while ((int32_t)(micros() - next) < 0) {}
    next += period;
    if (n % 25 == 0) {
      d.clear();
      d["type"] = "ecg";
      chunk = d["samples"].to<JsonArray>();
    }
    if (present.ecg) {
      bool off = leadOff();
      offCount += off;
      chunk.add(off ? 0 : analogRead(ECG_PIN));
    } else {
      chunk.add(roundf(simEcg(n, bpm) * 1000) / 1000);
    }
    if (n % 25 == 24) {
      send(d);
      if (cancelled()) return sendError("ecg", "cancelled");
    }
    if (n % ECG_HZ == ECG_HZ - 1) {
      JsonDocument p;
      p["type"] = "progress";
      p["stage"] = "ecg";
      p["elapsed"] = (n + 1) / ECG_HZ;
      send(p);
    }
  }
  int offPct = offCount * 100 / total;
  if (offPct > 50) return sendError("ecg", "leads_off");
  JsonDocument r;
  r["type"] = "result";
  r["stage"] = "ecg";
  r["values"]["sample_rate"] = ECG_HZ;
  r["values"]["lead_off_pct"] = offPct;
  send(r);
}

static void progress(const char *stage, int elapsed) {
  JsonDocument d;
  d["type"] = "progress";
  d["stage"] = stage;
  d["elapsed"] = elapsed;
  send(d);
}

// Averages object/ambient temperature, one reading per second.
static void measureTemp(int seconds) {
  float obj = 0, amb = 0;
  int n = 0;
  for (int s = 0; s < seconds; s++) {
    float o = mlx.readObjectTempC(), a = mlx.readAmbientTempC();
    if (isfinite(o) && isfinite(a)) obj += o, amb += a, n++;
    for (int i = 0; i < 10; i++) {
      delay(100);
      if (cancelled()) return sendError("temp", "cancelled");
    }
    progress("temp", s + 1);
  }
  if (!n) return sendError("temp", "not_connected");
  JsonDocument d;
  d["type"] = "result";
  d["stage"] = "temp";
  d["values"]["temp_c"] = roundf(obj / n * 10) / 10;
  d["values"]["ambient_c"] = roundf(amb / n * 10) / 10;
  send(d);
}

// Collects >= 4 s of 25 Hz IR/red, keeps the newest BUFFER_SIZE samples, runs Maxim's SpO2/HR algorithm.
static void measureSpo2(int seconds) {
  static uint32_t ir[BUFFER_SIZE], red[BUFFER_SIZE];
  int n = 0, reported = 0;
  const uint32_t start = millis(), ms = max(seconds, BUFFER_SIZE / FreqS + 1) * 1000UL;
  pulseOx.wakeUp();
  pulseOx.clearFIFO();
  while (millis() - start < ms) {
    pulseOx.check();
    while (pulseOx.available()) {
      if (n == BUFFER_SIZE) {
        memmove(ir, ir + 1, (BUFFER_SIZE - 1) * sizeof(*ir));
        memmove(red, red + 1, (BUFFER_SIZE - 1) * sizeof(*red));
        n--;
      }
      ir[n] = pulseOx.getFIFOIR();
      red[n] = pulseOx.getFIFORed();
      n++;
      pulseOx.nextSample();
    }
    if (cancelled()) {
      pulseOx.shutDown();
      return sendError("spo2", "cancelled");
    }
    int el = (millis() - start) / 1000;
    if (el > reported) progress("spo2", reported = el);
  }
  pulseOx.shutDown();
  if (n < BUFFER_SIZE) return sendError("spo2", "poor_signal");

  uint64_t irSum = 0, redSum = 0;
  for (int i = 0; i < n; i++) irSum += ir[i], redSum += red[i];
  if (irSum / n < FINGER_IR) return sendError("spo2", "no_finger");

  int32_t spo2, hr;
  int8_t spo2Ok, hrOk;
  maxim_heart_rate_and_oxygen_saturation(ir, n, red, &spo2, &spo2Ok, &hr, &hrOk);
  if (!spo2Ok || !hrOk || hr < 30 || hr > 220) return sendError("spo2", "poor_signal");
  JsonDocument d;
  d["type"] = "result";
  d["stage"] = "spo2";
  d["values"]["spo2"] = spo2;
  d["values"]["pulse"] = hr;
  d["values"]["ir"] = (uint32_t)(irSum / n);
  d["values"]["red"] = (uint32_t)(redSum / n);
  send(d);
}

static void measure(const char *stage, int seconds) {
  String s = stage;
  bool have = s == "weight" ? present.weight : s == "height" ? present.height : s == "spo2" ? present.spo2
            : s == "temp"   ? present.temp   : s == "ecg"    ? present.ecg    : false;
  bool known = s == "weight" || s == "height" || s == "spo2" || s == "temp" || s == "ecg";
  if (!known) return sendError(stage, "bad_command");
  if (!have && !SCANOPHY_SIM) return sendError(stage, "not_connected");
  seconds = constrain(seconds, 1, 60);

  if (s == "ecg") return measureEcg(seconds);
  if (have && s == "spo2") return measureSpo2(seconds);
  if (have && s == "temp") return measureTemp(seconds);
  if (!hold(stage, seconds)) return sendError(stage, "cancelled");

  // ponytail: weight/height simulated until HX711/VL53L1X are wired; spo2/temp land here only in the sim build.
  JsonDocument d;
  d["type"] = "result";
  d["stage"] = stage;
  JsonObject v = d["values"].to<JsonObject>();
  if (s == "weight") {
    v["weight_kg"] = roundf(around(68, 14) * 10) / 10;
  } else if (s == "height") {
    v["distance_cm"] = roundf(around(45, 12) * 10) / 10;
  } else if (s == "spo2") {
    if (random(100) < 15) return sendError(stage, "poor_signal");
    v["spo2"] = constrain(lroundf(around(97, 3)), 85, 100);
    v["pulse"] = lroundf(around(78, 18));
  } else if (s == "temp") {
    v["temp_c"] = roundf(around(36.8, 0.8) * 10) / 10;
  }
  send(d);
}

void setup() {
  Serial.begin(115200);
  Serial.setTimeout(50);
  Wire.begin(21, 22, 100000);  // SDA, SCL
  analogReadResolution(12);
  pinMode(ECG_PIN, INPUT);
  pinMode(LO_PLUS_PIN, INPUT);
  pinMode(LO_MINUS_PIN, INPUT);
  randomSeed(esp_random());
  delay(300);
  hello();
}

void loop() {
  if (!Serial.available()) return;
  String line = Serial.readStringUntil('\n');
  line.trim();
  if (!line.length()) return;
  JsonDocument cmd;
  if (deserializeJson(cmd, line)) return sendError("", "bad_command");
  const char *c = cmd["cmd"] | "";
  if (!strcmp(c, "hello")) hello();
  else if (!strcmp(c, "measure")) measure(cmd["stage"] | "", cmd["seconds"] | 3);
  else if (!strcmp(c, "cancel")) {}  // nothing running
  else sendError("", "bad_command");
}
