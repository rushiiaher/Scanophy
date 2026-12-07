"""Google Gemini calls. The AI only suggests; the doctor decides. Every failure raises AIError so callers can fall back."""
import json
import os

import httpx

LANGS = {"mr": "Marathi", "hi": "Hindi", "en": "English"}
SYSTEM = (
    "You assist a licensed doctor at an Indian primary-care clinic that uses a health screening kiosk. "
    "You only suggest; the doctor makes every decision. Be concise and clinically precise, plain English. "
    "Consider common conditions in India first, and always flag dangerous possibilities."
)


class AIError(Exception):
    pass


def _ask(prompt: str, schema: dict) -> dict:
    key = os.environ.get("GEMINI_API_KEY")
    if not key:
        raise AIError("AI is not configured (GEMINI_API_KEY missing in backend/.env)")
    model = os.environ.get("GEMINI_MODEL", "gemini-flash-latest")
    try:
        r = httpx.post(
            f"https://generativelanguage.googleapis.com/v1beta/models/{model}:generateContent",
            headers={"x-goog-api-key": key},
            json={
                "systemInstruction": {"parts": [{"text": SYSTEM}]},
                "contents": [{"role": "user", "parts": [{"text": prompt}]}],
                "generationConfig": {"responseMimeType": "application/json", "responseSchema": schema, "temperature": 0.2},
            },
            timeout=40,
        )
        if r.status_code == 429:
            raise AIError("AI free quota reached, try again in a minute")
        r.raise_for_status()
        return json.loads(r.json()["candidates"][0]["content"]["parts"][0]["text"])
    except AIError:
        raise
    except (httpx.HTTPError, KeyError, IndexError, ValueError) as e:
        raise AIError(f"AI request failed: {e}") from e


_STR = {"type": "STRING"}
_STRS = {"type": "ARRAY", "items": _STR}


def summarise(text: str, lang: str | None) -> str:
    res = _ask(
        f"A patient at the kiosk described how they feel, in {LANGS.get(lang or 'en', 'English')} "
        f"(speech-to-text, may contain recognition errors):\n\"\"\"{text}\"\"\"\n\n"
        "Translate to English and rewrite as a short complaint summary for the doctor (max 60 words). "
        "Keep durations, severity and body parts. Do not diagnose.",
        {"type": "OBJECT", "properties": {"summary": _STR}, "required": ["summary"]},
    )
    return str(res["summary"]).strip()


def _transcript(qa: list[dict]) -> str:
    return "\n".join(f"Q{i + 1}: {x['q']}\nA{i + 1}: {x['a']}" for i, x in enumerate(qa) if x.get("a") is not None) or "(none yet)"


def next_question(context: str, qa: list[dict], max_questions: int) -> dict:
    """{"done": bool, "question": str, "options": [str]}"""
    asked = sum(1 for x in qa if x.get("a") is not None)
    res = _ask(
        f"{context}\n\nQuestions already asked by the doctor and the patient's answers:\n{_transcript(qa)}\n\n"
        f"Choose the single most useful next question for the doctor to ask the patient to narrow the diagnosis "
        f"({asked} of at most {max_questions} asked). Give 3 to 5 short answer options; the app adds an 'Other' box "
        "itself, so do not include 'Other'. Do not repeat questions. Set done=true (question empty) when you have "
        "enough information or further questions would not change management.",
        {"type": "OBJECT", "properties": {"done": {"type": "BOOLEAN"}, "question": _STR, "options": _STRS},
         "required": ["done", "question", "options"]},
    )
    options = [str(o).strip() for o in res.get("options") or [] if str(o).strip()][:6]
    question = str(res.get("question") or "").strip()
    return {"done": bool(res.get("done")) or not question, "question": question, "options": options}


def suggest(context: str, qa: list[dict], catalogue: list[dict]) -> dict:
    """{"conditions": [{name, likelihood, reason}], "medicines": [{medicine_id, dose, days, instructions}],
    "tests": [str], "red_flags": [str]}"""
    cat = "\n".join(f"{m['id']} | {m['name']} {m['strength']} {m['form']} | usual {m['default_dose']} x {m['default_days']}d"
                    for m in catalogue)
    return _ask(
        f"{context}\n\nConsultation questions and answers:\n{_transcript(qa)}\n\n"
        "Suggest: (1) the 1-4 most likely conditions with likelihood high/medium/low and a one-line reason; "
        "(2) medicines for the most likely condition, ONLY from this catalogue, referenced by its id, with adult dose "
        "pattern (morning-noon-night, e.g. 1-0-1), number of days and short instructions (e.g. after food) - adjust "
        "for age, and suggest none if referral is more appropriate; (3) investigations to order; (4) red flags that "
        f"need urgent referral.\n\nMedicine catalogue (id | name | usual dose):\n{cat}",
        {"type": "OBJECT", "properties": {
            "conditions": {"type": "ARRAY", "items": {"type": "OBJECT", "properties": {
                "name": _STR, "likelihood": {"type": "STRING", "enum": ["high", "medium", "low"]}, "reason": _STR},
                "required": ["name", "likelihood", "reason"]}},
            "medicines": {"type": "ARRAY", "items": {"type": "OBJECT", "properties": {
                "medicine_id": {"type": "INTEGER"}, "dose": _STR, "days": {"type": "INTEGER"}, "instructions": _STR},
                "required": ["medicine_id", "dose", "days"]}},
            "tests": _STRS, "red_flags": _STRS},
         "required": ["conditions", "medicines", "tests", "red_flags"]},
    )
