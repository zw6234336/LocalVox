import asyncio
import logging
import os
import subprocess
import tempfile
import threading
import time
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Optional

from fastapi import FastAPI, File, Form, HTTPException, UploadFile
from fastapi.responses import JSONResponse, PlainTextResponse

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
)
logger = logging.getLogger("cohere-transcribe-server")

MODEL_ID = os.environ.get("COHERE_TRANSCRIBE_MODEL", "CohereLabs/cohere-transcribe-2.0")
BACKEND = os.environ.get("COHERE_TRANSCRIBE_BACKEND", "mlx").strip().lower()
DEFAULT_LANGUAGE = os.environ.get("COHERE_TRANSCRIBE_LANGUAGE", "auto").strip() or "auto"
TRANSCRIPT_MODE = os.environ.get("COHERE_TRANSCRIBE_MODE", "clean").strip() or "clean"

SUPPORTED_LANGUAGE_PREFIXES = {
    "ar",
    "de",
    "el",
    "en",
    "es",
    "fr",
    "it",
    "ja",
    "ko",
    "nl",
    "pl",
    "pt",
    "vi",
    "zh",
}

_infer_lock = threading.Lock()
_state: dict = {
    "ready": False,
    "model": None,
    "processor": None,
    "device": None,
    "dtype": None,
    "error": None,
}


def normalize_language(raw: Optional[str]) -> str:
    if not raw:
        return DEFAULT_LANGUAGE
    cleaned = raw.strip().lower().replace("_", "-")
    if not cleaned or cleaned == "auto":
        return "auto"
    prefix = cleaned.split("-", 1)[0]
    if prefix in SUPPORTED_LANGUAGE_PREFIXES:
        return prefix
    return DEFAULT_LANGUAGE


def _warmup_mlx_pipeline(model) -> None:
    import numpy as np
    import soundfile as sf

    warmup_path = None
    t0 = time.perf_counter()
    try:
        samples = np.zeros(12000, dtype=np.float32)  # 0.25s @ 48 kHz Float32
        with tempfile.NamedTemporaryFile(delete=False, suffix=".wav") as tmp:
            warmup_path = tmp.name
        sf.write(warmup_path, samples, 48000, subtype="FLOAT")
        model.generate(
            warmup_path,
            language=DEFAULT_LANGUAGE,
            transcript_mode=TRANSCRIPT_MODE,
            word_timestamps=False,
        )
        logger.info("MLX 48kHz audio + shader warmup completed in %dms", int((time.perf_counter() - t0) * 1000))
    except Exception:
        logger.exception("MLX warmup failed (continuing anyway)")
    finally:
        if warmup_path and os.path.exists(warmup_path):
            try:
                os.remove(warmup_path)
            except OSError:
                pass


def _load_model() -> None:
    logger.info("Loading model %s using backend=%s", MODEL_ID, BACKEND)
    if BACKEND == "mlx":
        from mlx_audio.stt import load

        model = load(MODEL_ID)
        _warmup_mlx_pipeline(model)
        _state["model"] = model
        _state["ready"] = True
        logger.info("MLX model loaded and ready: %s", MODEL_ID)
    elif BACKEND == "transformers":
        import torch
        from transformers import AutoModelForSpeechSeq2Seq, AutoProcessor

        device = "mps" if torch.backends.mps.is_available() else "cpu"
        dtype = torch.bfloat16 if device == "mps" else torch.float32
        processor = AutoProcessor.from_pretrained(MODEL_ID)
        model = AutoModelForSpeechSeq2Seq.from_pretrained(
            MODEL_ID,
            torch_dtype=dtype,
        ).to(device)
        model.eval()
        _state["processor"] = processor
        _state["model"] = model
        _state["device"] = device
        _state["dtype"] = dtype
        _state["ready"] = True
        logger.info("Transformers model loaded on %s (%s): %s", device, dtype, MODEL_ID)
    else:
        raise ValueError(f"Unsupported COHERE_TRANSCRIBE_BACKEND: {BACKEND}")


@asynccontextmanager
async def lifespan(app: FastAPI):
    try:
        await asyncio.to_thread(_load_model)
    except Exception as exc:
        _state["error"] = str(exc)
        logger.exception("Failed to load model %s", MODEL_ID)
        raise
    yield
    _state["ready"] = False
    _state["model"] = None
    _state["processor"] = None


app = FastAPI(title="Cohere Transcribe 2.0 Local ASR", lifespan=lifespan)


@app.get("/health")
async def health():
    return {
        "status": "ok" if _state["ready"] else "error",
        "model": MODEL_ID,
        "backend": BACKEND,
        "ready": _state["ready"],
        "error": _state["error"],
    }


def _convert_to_wav_16k(src_path: str, dst_path: str) -> None:
    cmd = [
        "ffmpeg",
        "-y",
        "-loglevel",
        "error",
        "-i",
        src_path,
        "-ar",
        "16000",
        "-ac",
        "1",
        "-c:a",
        "pcm_s16le",
        dst_path,
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if proc.returncode != 0:
        raise RuntimeError(f"ffmpeg conversion failed: {proc.stderr.strip()}")


def _run_inference(audio_path: str, language: str) -> str:
    with _infer_lock:
        if BACKEND == "mlx":
            model = _state["model"]
            result = model.generate(
                audio_path,
                language=language,
                transcript_mode=TRANSCRIPT_MODE,
                word_timestamps=False,
            )
            text = getattr(result, "text", None)
            if text is None and isinstance(result, dict):
                text = result.get("text", "")
            return (text or "").strip()

        import soundfile as sf
        import torch

        processor = _state["processor"]
        model = _state["model"]
        device = _state["device"]
        dtype = _state["dtype"]
        waveform, sr = sf.read(audio_path, dtype="float32")
        if waveform.ndim > 1:
            waveform = waveform.mean(axis=1)
        inputs = processor(
            waveform,
            sampling_rate=sr,
            language=language,
            transcript_mode=TRANSCRIPT_MODE,
            return_tensors="pt",
        ).to(device, dtype=dtype)
        with torch.no_grad():
            outputs = model.generate(**inputs)
        decoded = processor.batch_decode(outputs, skip_special_tokens=True)
        return (decoded[0] if decoded else "").strip()


@app.post("/v1/audio/transcriptions")
async def create_transcription(
    file: UploadFile = File(...),
    model: str = Form(...),
    language: Optional[str] = Form(None),
    prompt: Optional[str] = Form(None),
    stream: Optional[str] = Form(None),
    response_format: str = Form("json"),
):
    if not _state["ready"] or _state["model"] is None:
        raise HTTPException(status_code=503, detail="Model is not ready")

    resolved_language = normalize_language(language)
    suffix = Path(file.filename or "audio.wav").suffix.lower() or ".wav"
    temp_paths: list[str] = []

    try:
        with tempfile.NamedTemporaryFile(delete=False, suffix=suffix) as tmp_in:
            content = await file.read()
            if not content:
                raise HTTPException(status_code=400, detail="Uploaded audio file is empty")
            tmp_in.write(content)
            input_path = tmp_in.name
            temp_paths.append(input_path)

        audio_path = input_path
        if suffix != ".wav":
            with tempfile.NamedTemporaryFile(delete=False, suffix=".wav") as tmp_wav:
                wav_path = tmp_wav.name
            temp_paths.append(wav_path)
            await asyncio.to_thread(_convert_to_wav_16k, input_path, wav_path)
            audio_path = wav_path

        t0 = time.perf_counter()
        text = await asyncio.to_thread(_run_inference, audio_path, resolved_language)
        elapsed_ms = int((time.perf_counter() - t0) * 1000)
        logger.info(
            "Transcribed audio (%d bytes, lang=%s, %dms) -> %d chars",
            len(content),
            resolved_language,
            elapsed_ms,
            len(text),
        )

        if response_format == "text":
            return PlainTextResponse(text)
        return JSONResponse({"text": text})
    except HTTPException:
        raise
    except Exception as exc:
        logger.exception("Transcription failed")
        raise HTTPException(status_code=500, detail=str(exc)) from exc
    finally:
        for path in temp_paths:
            try:
                if os.path.exists(path):
                    os.remove(path)
            except OSError:
                pass
