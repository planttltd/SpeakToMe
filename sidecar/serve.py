"""SpeakToMe voice daemon.

Holds ONE Kokoro model warm in unified memory and returns raw float32 PCM for one
sentence at a time (the Swift app drives sentence pacing). Local `127.0.0.1` only.

  python serve.py                        # Kokoro-82M, am_michael (default)
  python serve.py --voice am_fenrir      # deeper / more authority
  python serve.py --voice bm_george      # British, more gravitas
  python serve.py --speed 0.9            # a touch slower for easier following

Clean, level male voices (not theatrical): am_michael (default), am_fenrir, bm_george.
Kokoro is 82M params - synthesis is a sub-second, low-power GPU blip; fans stay quiet.

"Accessibility permission" handling does NOT live here - Python never touches macOS
Accessibility. That's the Swift TextCapture layer. This process only traps model-load and
synthesis failures, which is what can actually go wrong on this side.
"""
import argparse, sys, traceback
import huggingface_hub
import numpy as np
from fastapi import Body, FastAPI
from fastapi.responses import Response, JSONResponse
import uvicorn

# In-memory synthesis path is load_model(...) -> model.generate(...) yielding segments with
# .audio / .sample_rate. (generate_audio() only writes a WAV to disk and returns None.)
try:
    from mlx_audio.tts.utils import load_model
except Exception as e:  # noqa: BLE001
    print(f"[fatal] mlx-audio not importable: {e}", file=sys.stderr)
    sys.exit(1)

app = FastAPI()
CFG = {"voice": "am_michael", "speed": 1.0, "lang_code": "en"}
MODEL = None
SAMPLE_RATE = 24_000            # Swift assumes 24 kHz; verified against the model at load


def synth(text: str, voice: str = None) -> np.ndarray:
    """One sentence -> float32 mono waveform. Concatenate segments, guard, normalize."""
    segments = MODEL.generate(
        text=text,
        voice=voice or CFG["voice"],
        speed=CFG["speed"],
        lang_code=CFG["lang_code"],
        temperature=0.7,
        verbose=False,
    )
    parts = [np.asarray(seg.audio, dtype=np.float32).reshape(-1) for seg in segments]
    audio = np.concatenate(parts) if parts else np.zeros(0, dtype=np.float32)
    audio = np.nan_to_num(audio, nan=0.0, posinf=0.0, neginf=0.0)   # decoder guard
    peak = float(np.max(np.abs(audio))) if audio.size else 0.0
    if peak > 1.0:
        audio = audio / peak                                        # avoid clipping
    return audio


@app.post("/speak")
def speak(body: dict = Body(...)):
    # Sync on purpose: synth() blocks for 40-350ms of MLX work, so FastAPI runs it on a
    # threadpool instead of wedging the event loop (which would stall /health past the
    # app's 1s timeout mid-read and make it think the daemon died).
    text = (body.get("text") or "").strip()
    if not text:
        return JSONResponse({"error": "empty text"}, status_code=400)
    # Voice comes per-request so switching it in Preferences doesn't need a daemon restart;
    # Kokoro loads the voice pack on demand and caches it.
    voice = body.get("voice")
    try:
        audio = synth(text, voice)   # one sentence at a time; the app drives pacing
    except Exception:  # noqa: BLE001 - surface, don't kill the daemon
        traceback.print_exc()
        if not voice or voice == CFG["voice"]:
            return JSONResponse({"error": "synthesis failed"}, status_code=500)
        try:
            audio = synth(text)      # voice pack unreachable (offline?) - read it in the default
        except Exception:  # noqa: BLE001
            traceback.print_exc()
            return JSONResponse({"error": "synthesis failed"}, status_code=500)

    return Response(content=audio.tobytes(), media_type="application/octet-stream")


@app.get("/health")
def health():
    return {"ok": MODEL is not None, "model": CFG.get("model"), "sample_rate": SAMPLE_RATE}


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", default="mlx-community/Kokoro-82M-bf16")
    ap.add_argument("--voice", default="am_michael")    # clean American male, some authority
    ap.add_argument("--speed", type=float, default=1.0)
    ap.add_argument("--port", type=int, default=8765)
    ap.add_argument("--warmup", action="store_true",
                    help="load the model (downloading it if needed) then exit - used by first-run setup")
    args = ap.parse_args()
    CFG.update(model=args.model, voice=args.voice, speed=args.speed, lang_code="en")

    try:
        print(f"[speaktome] loading {args.model} …", file=sys.stderr)
        MODEL = load_model(model_path=args.model)
        warm = list(MODEL.generate(text="Ready.", voice=args.voice, speed=args.speed,
                                   lang_code="en", temperature=0.7, verbose=False))
        if warm:                                        # confirm the 24 kHz assumption
            SAMPLE_RATE = int(getattr(warm[0], "sample_rate", 24_000))
            if SAMPLE_RATE != 24_000:
                print(f"[warn] model sample rate is {SAMPLE_RATE} Hz but the Swift app "
                      f"assumes 24000 - set `sampleRate:` in SpeechEngine.swift to "
                      f"{SAMPLE_RATE}.", file=sys.stderr)
        print("[speaktome] ready", file=sys.stderr)
    except Exception:  # noqa: BLE001
        traceback.print_exc()
        print("[fatal] model failed to load - check --model / --voice", file=sys.stderr)
        sys.exit(1)

    if args.warmup:            # first-run setup just needed the model pulled + verified
        sys.exit(0)

    # Startup resolved the model straight from cache with HF_HUB_OFFLINE=1 (saves a network
    # round trip on every spawn). Voice packs are a different repo and are fetched per voice on
    # first use, so re-open the network now the fast path is done: picking a new voice in
    # Preferences is a one-time ~500KB download, and everything after that is offline again.
    huggingface_hub.constants.HF_HUB_OFFLINE = False

    uvicorn.run(app, host="127.0.0.1", port=args.port, log_level="warning")
