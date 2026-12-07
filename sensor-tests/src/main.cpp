// Sensor bench test: every 2 s scans I2C (SDA=D21, SCL=D22) and prints readings from whatever answers.
//   0x5A MLX90614  -> ambient + object temperature
//   0x57 MAX30102  -> raw IR / red (finger on sensor: IR > ~50000)
#include <Adafruit_MLX90614.h>
#include <Arduino.h>
#include <MAX30105.h>
#include <Wire.h>

static const int SDA_PIN = 21, SCL_PIN = 22;
Adafruit_MLX90614 mlx;
MAX30105 max3010x;
bool mlxReady, maxReady;

static bool has(uint8_t addr) {
  Wire.beginTransmission(addr);
  return Wire.endTransmission() == 0;
}

void setup() {
  Serial.begin(115200);
  Wire.begin(SDA_PIN, SCL_PIN, 100000);
  delay(500);
  Serial.println("\n== Scanophy sensor test (SDA=D21, SCL=D22) ==");
}

void loop() {
  Serial.print("I2C scan:");
  int n = 0;
  for (uint8_t a = 1; a < 127; a++)
    if (has(a)) Serial.printf(" 0x%02X", a), n++;
  Serial.println(n ? "" : " nothing (check GND/VIN wires and header solder)");

  if (has(0x5A)) {
    if (!mlxReady) mlxReady = mlx.begin(0x5A, &Wire);
    Serial.printf("  MLX90614  ambient=%.2f C  object=%.2f C\n", mlx.readAmbientTempC(), mlx.readObjectTempC());
  } else {
    if (mlxReady) Serial.println("  MLX90614 lost");
    mlxReady = false;
  }

  if (has(0x57)) {
    if (!maxReady && (maxReady = max3010x.begin(Wire, I2C_SPEED_STANDARD))) max3010x.setup();  // LEDs on
    if (maxReady) Serial.printf("  MAX30102  IR=%lu  red=%lu  %s\n", max3010x.getIR(), max3010x.getRed(),
                                max3010x.getIR() > 50000 ? "finger" : "no finger");
  } else {
    if (maxReady) Serial.println("  MAX30102 lost");
    maxReady = false;
  }
  delay(2000);
}
