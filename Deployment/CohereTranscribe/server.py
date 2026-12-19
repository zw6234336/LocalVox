import asyncio
import logging
import os
import re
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
CODE_SWITCH_AUTO_MIN_SECONDS = float(
    os.environ.get("COHERE_TRANSCRIBE_CODE_SWITCH_AUTO_MIN_SECONDS", "4.0")
)
HOTWORD_BIAS_ENABLED = os.environ.get("COHERE_TRANSCRIBE_HOTWORD_BIAS", "1").strip().lower() not in {
    "0",
    "false",
    "off",
    "no",
}

_PROMPT_PREFIX_RE = re.compile(
    r"^\s*(?:重要术语|important\s*terms|hotwords|vocabulary)\s*[:：]\s*",
    re.IGNORECASE,
)
_PROMPT_SPLIT_RE = re.compile(r"[、,，;；\r\n]+")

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


def parse_prompt_hotwords(prompt: Optional[str], max_terms: int = 80) -> list[str]:
    if not prompt or max_terms <= 0:
        return []
    cleaned = _PROMPT_PREFIX_RE.sub("", prompt.strip())
    if not cleaned:
        return []
    seen: set[str] = set()
    terms: list[str] = []
    for raw_term in _PROMPT_SPLIT_RE.split(cleaned):
        term = raw_term.strip()
        if not (2 <= len(term) <= 64):
            continue
        if not any(ch.isascii() and ch.isalpha() for ch in term):
            continue
        key = term.lower()
        if key in seen:
            continue
        seen.add(key)
        terms.append(term)
        if len(terms) >= max_terms:
            break
    return terms


def resolve_effective_language(requested_language: str, duration_seconds: float) -> str:
    if (
        requested_language == "zh"
        and CODE_SWITCH_AUTO_MIN_SECONDS > 0
        and duration_seconds >= CODE_SWITCH_AUTO_MIN_SECONDS
    ):
        return "auto"
    return requested_language


def _get_audio_duration_seconds(audio_path: str) -> float:
    import soundfile as sf

    try:
        info = sf.info(audio_path)
        return float(info.duration) if info.duration else 0.0
    except Exception:
        return 0.0


class _TokenTrieNode:
    __slots__ = ("children", "is_end", "depth")

    def __init__(self, depth: int = 0):
        self.children: dict[int, _TokenTrieNode] = {}
        self.is_end = False
        self.depth = depth


def _build_hotword_trie(tokenizer, terms: list[str]) -> _TokenTrieNode:
    root = _TokenTrieNode(0)
    if not terms:
        return root
    ctx_prefix = tokenizer.encode("用", add_special_tokens=False).ids
    for raw in terms:
        term = raw.strip()
        if len(term) < 2 or not any(ch.isascii() and ch.isalpha() for ch in term):
            continue
        variants: set[tuple[int, ...]] = set()
        forms = {term, " " + term}
        if term[0].isascii() and term[0].isupper() and "-" in term:
            forms.add(term[0].lower() + term[1:])
        for form in forms:
            ids = tokenizer.encode(form, add_special_tokens=False).ids
            if len(ids) >= 2:
                variants.add(tuple(ids))
            full = tokenizer.encode("用" + form, add_special_tokens=False).ids
            if len(full) > len(ctx_prefix) and full[: len(ctx_prefix)] == ctx_prefix:
                sub = tuple(full[len(ctx_prefix) :])
                if len(sub) >= 2:
                    variants.add(sub)
        for seq in variants:
            node = root
            for tid in seq:
                nxt = node.children.get(tid)
                if nxt is None:
                    nxt = _TokenTrieNode(node.depth + 1)
                    node.children[tid] = nxt
                node = nxt
            node.is_end = True
    return root


def _clone_kv_cache(mx, cache):
    new_cache = []
    for layer_state in cache:
        c = layer_state["self"]
        nc = type(c)()
        nc.offset = c.offset
        if c.keys is not None:
            nc.keys = mx.array(c.keys)
            nc.values = mx.array(c.values)
        new_cache.append({"self": nc, "cross": layer_state["cross"]})
    return new_cache


def _decode_chunk_with_trie_beam(
    mx,
    model,
    memory,
    valid,
    prompt: list[int],
    trie_root: _TokenTrieNode,
    *,
    beam_size: int = 4,
    bonus_per_token: float = 1.5,
    end_bonus: float = 1.2,
    root_margin: float = 1.6,
    cont_margin: float = 2.8,
    max_tokens: int = 1024,
) -> list[int]:
    has_trie = bool(trie_root.children)
    root_ids_list = list(trie_root.children.keys()) if has_trie else []
    root_ids_arr = mx.array(root_ids_list) if has_trie else None
    eos_id = model.config.eos_token_id

    def advance_trie(node: _TokenTrieNode, pending: float, tok_id: int):
        if tok_id in node.children:
            nxt = node.children[tok_id]
            new_pending = pending + bonus_per_token
            if nxt.is_end:
                commit = new_pending + end_bonus
                return (nxt if nxt.children else trie_root), 0.0, commit
            return nxt, new_pending, 0.0
        refund = -pending
        if node is not trie_root and tok_id in trie_root.children:
            nxt = trie_root.children[tok_id]
            new_pending = bonus_per_token
            if nxt.is_end:
                commit = new_pending + end_bonus
                return (nxt if nxt.children else trie_root), 0.0, refund + commit
            return nxt, new_pending, refund
        return trie_root, 0.0, refund

    cache0 = model.make_cache()
    logits0 = model.decode(mx.array([prompt]), memory, valid, cache0)[0, -1]
    # Tuple: (score, pending_bonus, tokens, tnode, cache, last_id, finished, precomputed_logits)
    beams = [(0.0, 0.0, [], trie_root, cache0, None, False, logits0)]

    for _ in range(max_tokens):
        if all(b[6] for b in beams):
            break

        # Fast greedy path while single beam sits at trie_root with no nearby hotword start.
        if len(beams) == 1 and beams[0][3] is trie_root and not beams[0][6]:
            score, _, tokens, _, cache, last_id, _, pre_logits = beams[0]
            logits = (
                pre_logits
                if pre_logits is not None
                else model.decode(mx.array([[last_id]]), memory, valid, cache)[0, -1]
            )
            top_id = int(mx.argmax(logits).item())
            top_val = float(logits[top_id].item())

            trie_hits = []
            if has_trie:
                rvals = logits[root_ids_arr].tolist()
                for cid, val in zip(root_ids_list, rvals):
                    if top_val - val <= root_margin:
                        trie_hits.append((cid, val))

            if not trie_hits:
                is_eos = top_id == eos_id
                new_tokens = tokens if is_eos else tokens + [top_id]
                beams = [(0.0, 0.0, new_tokens, trie_root, cache, top_id, is_eos, None)]
                continue

            lse = float(mx.logsumexp(logits).item())
            cand_map = {top_id: top_val - lse}
            for cid, val in trie_hits:
                cand_map[cid] = val - lse
            cand_items = list(cand_map.items())
            next_beams = []
            for idx_c, (cid, clp) in enumerate(cand_items):
                c_cache = cache if idx_c == len(cand_items) - 1 else _clone_kv_cache(mx, cache)
                if cid == eos_id:
                    next_beams.append((score + clp, 0.0, tokens, trie_root, c_cache, cid, True, None))
                else:
                    nnode, npend, dcommit = advance_trie(trie_root, 0.0, cid)
                    bscore = score + clp + dcommit + npend
                    next_beams.append((bscore, npend, tokens + [cid], nnode, c_cache, cid, False, None))
            next_beams.sort(key=lambda x: x[0], reverse=True)
            beams = next_beams[:beam_size]
            continue

        # Multi-beam or inside an active trie branch.
        next_candidates = []
        for score, pending, tokens, tnode, cache, last_id, finished, pre_logits in beams:
            if finished:
                next_candidates.append((score, pending, tokens, tnode, cache, last_id, True, None))
                continue
            logits = (
                pre_logits
                if pre_logits is not None
                else model.decode(mx.array([[last_id]]), memory, valid, cache)[0, -1]
            )
            top_id = int(mx.argmax(logits).item())
            top_val = float(logits[top_id].item())
            lse = float(mx.logsumexp(logits).item())

            cand_map = {top_id: top_val - lse}
            if tnode.children:
                cids = list(tnode.children.keys())
                cvals = logits[mx.array(cids)].tolist()
                for cid, val in zip(cids, cvals):
                    if top_val - val <= cont_margin:
                        cand_map[cid] = val - lse
            if has_trie and tnode is trie_root:
                rvals = logits[root_ids_arr].tolist()
                for cid, val in zip(root_ids_list, rvals):
                    if top_val - val <= root_margin:
                        cand_map[cid] = val - lse

            cand_items = list(cand_map.items())
            for idx_c, (cid, clp) in enumerate(cand_items):
                c_cache = cache if idx_c == len(cand_items) - 1 else _clone_kv_cache(mx, cache)
                if cid == eos_id:
                    next_candidates.append((score + clp - pending, 0.0, tokens, trie_root, c_cache, cid, True, None))
                else:
                    nnode, npend, dcommit = advance_trie(tnode, pending, cid)
                    bscore = score + clp + dcommit + (npend - pending)
                    next_candidates.append((bscore, npend, tokens + [cid], nnode, c_cache, cid, False, None))

        next_candidates.sort(key=lambda x: x[0], reverse=True)
        pruned = []
        seen: set[tuple[int, ...]] = set()
        for item in next_candidates:
            key = tuple(item[2])
            if key not in seen:
                seen.add(key)
                pruned.append(item)
                if len(pruned) >= beam_size:
                    break

        if all(b[3] is trie_root for b in pruned):
            best = pruned[0]
            beams = [(0.0, 0.0, best[2], trie_root, best[4], best[5], best[6], best[7])]
        else:
            beams = pruned

    best = max(beams, key=lambda b: b[0] - b[1])
    return best[2]


def _generate_mlx_with_hotwords(
    model,
    audio_path: str,
    language: str,
    transcript_mode: str,
    hotwords: list[str],
    max_tokens: int = 1024,
) -> str:
    import mlx.core as mx
    from mlx_audio.stt.models.cohere_asr_v2.alignment import _is_chinese_or_japanese_script
    from mlx_audio.stt.utils import load_audio

    waveform = load_audio(audio_path, sr=model.sample_rate)
    if waveform.size == 0:
        return ""

    prompt = model.prompt_tokens(language or "auto", transcript_mode)
    budget = min(
        max_tokens,
        model.config.decoder_config.get("max_position_embeddings", 4096) - len(prompt),
    )
    trie_root = _build_hotword_trie(model._tokenizer, hotwords)
    if not trie_root.children:
        result = model.generate(
            audio_path,
            language=language,
            transcript_mode=transcript_mode,
            word_timestamps=False,
        )
        text = getattr(result, "text", None)
        if text is None and isinstance(result, dict):
            text = result.get("text", "")
        return (text or "").strip()

    chunk_size, search_size, window = 35 * model.sample_rate, 5 * model.sample_rate, 1600
    segments: list[str] = []
    position = 0
    dtype = model.model["encoder"].subsampler.layers[0].weight.dtype

    while position < len(waveform):
        end = min(position + chunk_size, len(waveform))
        if end < len(waveform):
            start = end - search_size
            candidates = range(start, end - window, window)
            end = min(
                candidates,
                key=lambda i: float(mx.mean(waveform[i : i + window] ** 2).item()),
            )
        features, lengths = model._frontend([waveform[position:end]])
        features = features.astype(dtype)
        encoded, valid, _ = model.encode(features, lengths, timestamps=False)
        memory = model.model["decoder"].proj(encoded)
        tokens = _decode_chunk_with_trie_beam(
            mx,
            model,
            memory,
            valid,
            prompt,
            trie_root,
            max_tokens=budget,
        )
        text = model._tokenizer.decode(tokens, skip_special_tokens=True).strip()
        segments.append(text)
        position = end

    joined = "".join(segments)
    no_space = language in ("ja", "zh") or (
        language in (None, "auto") and _is_chinese_or_japanese_script(joined)
    )
    separator = "" if no_space else " "
    return separator.join(segments).strip()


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


def _run_inference(
    audio_path: str,
    requested_language: str,
    prompt: Optional[str] = None,
) -> tuple[str, str, float, int]:
    duration_s = _get_audio_duration_seconds(audio_path)
    effective_language = resolve_effective_language(requested_language, duration_s)
    hotwords = parse_prompt_hotwords(prompt) if HOTWORD_BIAS_ENABLED else []

    with _infer_lock:
        if BACKEND == "mlx":
            model = _state["model"]
            if HOTWORD_BIAS_ENABLED and hotwords:
                try:
                    text = _generate_mlx_with_hotwords(
                        model,
                        audio_path,
                        language=effective_language,
                        transcript_mode=TRANSCRIPT_MODE,
                        hotwords=hotwords,
                    )
                    return text, effective_language, duration_s, len(hotwords)
                except Exception:
                    logger.exception("Hotword-biased MLX decoding failed; falling back to standard generate()")

            result = model.generate(
                audio_path,
                language=effective_language,
                transcript_mode=TRANSCRIPT_MODE,
                word_timestamps=False,
            )
            text = getattr(result, "text", None)
            if text is None and isinstance(result, dict):
                text = result.get("text", "")
            return (text or "").strip(), effective_language, duration_s, 0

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
            language=effective_language,
            transcript_mode=TRANSCRIPT_MODE,
            return_tensors="pt",
        ).to(device, dtype=dtype)
        with torch.no_grad():
            outputs = model.generate(**inputs)
        decoded = processor.batch_decode(outputs, skip_special_tokens=True)
        return (decoded[0] if decoded else "").strip(), effective_language, duration_s, 0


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
        text, effective_language, duration_s, hotword_count = await asyncio.to_thread(
            _run_inference, audio_path, resolved_language, prompt
        )
        elapsed_ms = int((time.perf_counter() - t0) * 1000)
        logger.info(
            "Transcribed audio (%d bytes, dur=%.2fs, req_lang=%s, eff_lang=%s, hotwords=%d, %dms) -> %d chars",
            len(content),
            duration_s,
            resolved_language,
            effective_language,
            hotword_count,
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
