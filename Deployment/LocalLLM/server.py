import asyncio
import inspect
import logging
import os
import re
import threading
import time
import uuid
from contextlib import asynccontextmanager
from typing import Any, Optional

from fastapi import FastAPI, HTTPException
from fastapi.responses import JSONResponse
from pydantic import BaseModel

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
)
logger = logging.getLogger("local-llm-server")

MODEL_ID = os.environ.get("LOCAL_LLM_MODEL", "mlx-community/Qwen3-4B-Instruct-2507-4bit")

_infer_lock = threading.Lock()
_state: dict[str, Any] = {
    "ready": False,
    "model": None,
    "tokenizer": None,
    "error": None,
}


class ChatMessage(BaseModel):
    role: str
    content: str


class ChatCompletionRequest(BaseModel):
    model: Optional[str] = None
    messages: list[ChatMessage]
    temperature: Optional[float] = 0.1
    max_tokens: Optional[int] = 512


def _strip_think_tags(text: str) -> str:
    cleaned = re.sub(r"<think>.*?</think>", "", text, flags=re.DOTALL)
    return cleaned.strip()


def _generate_text(messages: list[dict[str, str]], temperature: float, max_tokens: int) -> str:
    import mlx_lm

    model = _state["model"]
    tokenizer = _state["tokenizer"]

    if hasattr(tokenizer, "apply_chat_template"):
        prompt = tokenizer.apply_chat_template(
            messages,
            tokenize=False,
            add_generation_prompt=True,
        )
    else:
        prompt = "\n".join(f"{m['role']}: {m['content']}" for m in messages) + "\nassistant:"

    kwargs: dict[str, Any] = {
        "prompt": prompt,
        "max_tokens": max_tokens,
        "verbose": False,
    }

    sig = inspect.signature(mlx_lm.generate)
    if "sampler" in sig.parameters:
        try:
            from mlx_lm.sample_utils import make_sampler

            kwargs["sampler"] = make_sampler(temp=max(0.0, float(temperature)))
        except Exception:
            pass
    elif "temp" in sig.parameters:
        kwargs["temp"] = max(0.0, float(temperature))

    with _infer_lock:
        output = mlx_lm.generate(model, tokenizer, **kwargs)
    return _strip_think_tags(output or "")


def _load_model() -> None:
    import mlx_lm

    logger.info("Loading local LLM %s via mlx_lm", MODEL_ID)
    model, tokenizer = mlx_lm.load(MODEL_ID)
    _state["model"] = model
    _state["tokenizer"] = tokenizer

    # Warm up Metal shaders so the first dictation refinement is fast.
    t0 = time.perf_counter()
    try:
        _ = _generate_text(
            messages=[
                {"role": "system", "content": "Reply with OK."},
                {"role": "user", "content": "ping"},
            ],
            temperature=0.0,
            max_tokens=8,
        )
        logger.info("Local LLM warmup completed in %dms", int((time.perf_counter() - t0) * 1000))
    except Exception:
        logger.exception("Local LLM warmup failed (continuing anyway)")

    _state["ready"] = True
    logger.info("Local LLM ready: %s", MODEL_ID)


@asynccontextmanager
async def lifespan(app: FastAPI):
    try:
        await asyncio.to_thread(_load_model)
    except Exception as exc:
        _state["error"] = str(exc)
        logger.exception("Failed to load local LLM %s", MODEL_ID)
        raise
    yield
    _state["ready"] = False
    _state["model"] = None
    _state["tokenizer"] = None


app = FastAPI(title="VoiceInput Local Offline LLM", lifespan=lifespan)


@app.get("/health")
async def health():
    return {
        "status": "ok" if _state["ready"] else "error",
        "model": MODEL_ID,
        "backend": "mlx_lm",
        "ready": _state["ready"],
        "error": _state["error"],
    }


@app.post("/v1/chat/completions")
async def chat_completions(payload: ChatCompletionRequest):
    if not _state["ready"] or _state["model"] is None or _state["tokenizer"] is None:
        raise HTTPException(status_code=503, detail="Model is not ready")
    if not payload.messages:
        raise HTTPException(status_code=400, detail="messages must not be empty")

    messages = [{"role": m.role, "content": m.content} for m in payload.messages]
    temperature = 0.1 if payload.temperature is None else float(payload.temperature)
    max_tokens = 512 if payload.max_tokens is None else max(1, min(4096, int(payload.max_tokens)))

    t0 = time.perf_counter()
    try:
        content = await asyncio.to_thread(_generate_text, messages, temperature, max_tokens)
    except Exception as exc:
        logger.exception("Local LLM generation failed")
        raise HTTPException(status_code=500, detail=str(exc)) from exc

    elapsed_ms = int((time.perf_counter() - t0) * 1000)
    logger.info(
        "Chat completion finished (%d msgs, %dms) -> %d chars",
        len(messages),
        elapsed_ms,
        len(content),
    )

    return JSONResponse(
        {
            "id": f"chatcmpl-{uuid.uuid4().hex}",
            "object": "chat.completion",
            "created": int(time.time()),
            "model": payload.model or MODEL_ID,
            "choices": [
                {
                    "index": 0,
                    "message": {
                        "role": "assistant",
                        "content": content,
                    },
                    "finish_reason": "stop",
                }
            ],
        }
    )
