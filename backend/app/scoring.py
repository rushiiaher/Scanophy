"""Rule-based stand-in for the cloud AI/ML risk model (FR-8.2, FR-8.3).

ponytail: threshold rules; swap score() body for a trained model, keep the signature.
Mirrored in app/lib/data.dart scoreRisk() so the kiosk can show a report offline (FR-10.3).
"""


def score(v: dict[str, float]) -> tuple[str, list[str]]:
    recs: list[str] = []
    w, h = v.get("weight"), v.get("height")
    if w and h:
        bmi = w / (h / 100) ** 2
        if bmi >= 30:
            recs.append("BMI is in the obese range. Consider a diet and exercise plan.")
        elif bmi >= 25:
            recs.append("BMI is above the healthy range. Regular activity is recommended.")
        elif bmi < 18.5:
            recs.append("BMI is below the healthy range. Consider a nutrition review.")
    if (s := v.get("spo2")) is not None and s < 94:
        recs.append("Oxygen saturation is low. Please consult a doctor.")
    if (p := v.get("pulse")) is not None and (p > 100 or p < 50):
        recs.append("Pulse rate is outside the normal resting range.")
    if (t := v.get("temp")) is not None and t >= 37.5:
        recs.append("Temperature is elevated. Rest, hydrate and monitor for fever.")
    sys, dia = v.get("sys"), v.get("dia")
    if (sys or 0) >= 140 or (dia or 0) >= 90:
        recs.append("Blood pressure is high. Reduce salt intake and consult a doctor.")
    elif (sys or 0) >= 130 or (dia or 0) >= 80:
        recs.append("Blood pressure is slightly elevated. Monitor regularly.")
    risk = "high" if len(recs) >= 3 else "low" if not recs else "moderate"
    return risk, recs or ["All screened values are within normal ranges. Keep up a healthy lifestyle."]
