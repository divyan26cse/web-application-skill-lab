#!/usr/bin/env python3
"""Zero-dependency cross-platform backend for AI Topic Explainer.

Serves static assets from ./public and proxies POST /api/explain to the
Google Gemini API while keeping GEMINI_API_KEY strictly on the server.
"""

from __future__ import annotations

import json
import mimetypes
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

BASE_DIR = Path(__file__).resolve().parent
PUBLIC_DIR = (BASE_DIR / "public").resolve()
ENV_FILE = BASE_DIR / ".env"

MAX_REQUEST_BYTES = 65536
MIN_TOPIC_LENGTH = 2
MAX_TOPIC_LENGTH = 200
DEFAULT_MODEL = "gemini-flash-latest"
FALLBACK_MODELS = ("gemini-flash-latest", "gemini-2.5-flash", "gemini-2.0-flash")

CSP_HEADER = (
    "default-src 'self'; "
    "style-src 'self' 'unsafe-inline' https://fonts.googleapis.com; "
    "font-src 'self' https://fonts.gstatic.com; "
    "img-src 'self' data:; "
    "script-src 'self'; "
    "connect-src 'self'; "
    "frame-ancestors 'none'; "
    "base-uri 'self';"
)

EXTRA_MIME_TYPES = {
    ".html": "text/html; charset=utf-8",
    ".css": "text/css; charset=utf-8",
    ".js": "application/javascript; charset=utf-8",
    ".json": "application/json; charset=utf-8",
    ".svg": "image/svg+xml",
    ".png": "image/png",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".webp": "image/webp",
    ".ico": "image/x-icon",
    ".txt": "text/plain; charset=utf-8",
}


def read_dotenv(path: Path) -> dict[str, str]:
    """Parse key=value pairs from a .env file without external dependencies."""
    values: dict[str, str] = {}
    if not path.is_file():
        return values

    try:
        content = path.read_text(encoding="utf-8")
    except OSError:
        return values

    for raw_line in content.splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        key = key.strip()
        val = val.strip()
        if not key:
            continue
        if len(val) >= 2 and val[0] == val[-1] and val[0] in ("'", '"'):
            val = val[1:-1]
        values[key] = val
    return values


def get_server_config(port_override: int | None = None) -> dict[str, Any]:
    """Load runtime config from process environment first, then .env."""
    dot_env = read_dotenv(ENV_FILE)

    api_key = (os.environ.get("GEMINI_API_KEY") or dot_env.get("GEMINI_API_KEY") or "").strip()
    is_placeholder = (
        not api_key
        or api_key == "your_gemini_api_key_here"
        or (api_key.startswith("<") and api_key.endswith(">"))
    )

    model = (os.environ.get("GEMINI_MODEL") or dot_env.get("GEMINI_MODEL") or DEFAULT_MODEL).strip()
    if not model:
        model = DEFAULT_MODEL

    port = 3000
    if port_override and port_override > 0:
        port = port_override
    else:
        raw_port = os.environ.get("PORT") or dot_env.get("PORT") or "3000"
        try:
            parsed_port = int(raw_port)
            if 1 <= parsed_port <= 65535:
                port = parsed_port
        except ValueError:
            port = 3000

    return {
        "api_key": api_key,
        "configured": not is_placeholder,
        "model": model,
        "port": port,
    }


def validate_topic(raw_topic: Any) -> tuple[str | None, dict[str, str] | None]:
    """Validate and normalize the incoming topic string."""
    if not isinstance(raw_topic, str):
        return None, {"error": "Please enter an academic topic first.", "code": "EMPTY_TOPIC"}

    topic = raw_topic.strip()
    if not topic:
        return None, {"error": "Please enter an academic topic first.", "code": "EMPTY_TOPIC"}
    if len(topic) < MIN_TOPIC_LENGTH:
        return None, {
            "error": f"Please enter a topic with at least {MIN_TOPIC_LENGTH} characters.",
            "code": "TOPIC_TOO_SHORT",
        }
    if len(topic) > MAX_TOPIC_LENGTH:
        return None, {
            "error": f"Please keep your topic under {MAX_TOPIC_LENGTH} characters.",
            "code": "TOPIC_TOO_LONG",
        }
    return topic, None


def resolve_static_path(request_path: str) -> tuple[Path | None, int]:
    """Resolve a URL path safely within PUBLIC_DIR, preventing path traversal."""
    decoded = urllib.parse.unquote(request_path)
    if ".." in decoded or "\\" in decoded or "\x00" in decoded:
        return None, HTTPStatus.BAD_REQUEST

    if decoded in ("", "/"):
        decoded = "/index.html"

    rel = decoded.lstrip("/")
    try:
        candidate = (PUBLIC_DIR / rel).resolve()
    except OSError:
        return None, HTTPStatus.BAD_REQUEST

    try:
        candidate.relative_to(PUBLIC_DIR)
    except ValueError:
        return None, HTTPStatus.FORBIDDEN

    if not candidate.is_file():
        return None, HTTPStatus.NOT_FOUND

    return candidate, HTTPStatus.OK


def get_mime_type(file_path: Path) -> str:
    ext = file_path.suffix.lower()
    if ext in EXTRA_MIME_TYPES:
        return EXTRA_MIME_TYPES[ext]
    guessed, _ = mimetypes.guess_type(str(file_path))
    return guessed or "application/octet-stream"


def parse_and_validate_ai_payload(content_text: str, fallback_topic: str, model_used: str) -> dict[str, Any]:
    """Clean, parse, and validate structured JSON returned by Gemini."""
    cleaned = content_text.strip()
    if cleaned.startswith("```"):
        cleaned = re.sub(r"^```(?:json)?\s*", "", cleaned)
        cleaned = re.sub(r"\s*```$", "", cleaned)
        cleaned = cleaned.strip()

    parsed = json.loads(cleaned)
    if not isinstance(parsed, dict):
        raise ValueError("AI response must be a JSON object.")

    topic = str(parsed.get("topic") or "").strip() or fallback_topic
    explanation = str(parsed.get("explanation") or "").strip()

    raw_points = parsed.get("keyPoints") or []
    key_points = [str(pt).strip() for pt in raw_points if str(pt).strip()] if isinstance(raw_points, list) else []

    quiz: list[dict[str, Any]] = []
    raw_quiz = parsed.get("quiz") or []
    if isinstance(raw_quiz, list):
        for q in raw_quiz:
            if not isinstance(q, dict):
                continue
            q_text = str(q.get("question") or "").strip()
            q_exp = str(q.get("explanation") or "").strip()
            raw_opts = q.get("options") or []
            opts = [str(o).strip() for o in raw_opts] if isinstance(raw_opts, list) else []
            try:
                c_idx = int(q.get("correctIndex", -1))
            except (TypeError, ValueError):
                c_idx = -1
            if q_text and len(opts) == 4 and all(opts) and 0 <= c_idx <= 3 and q_exp:
                quiz.append(
                    {
                        "question": q_text,
                        "options": opts,
                        "correctIndex": c_idx,
                        "explanation": q_exp,
                    }
                )

    if not explanation or len(key_points) < 5 or len(quiz) < 3:
        raise ValueError("Incomplete study guide returned by AI.")

    return {
        "topic": topic,
        "explanation": explanation,
        "keyPoints": key_points[:5],
        "quiz": quiz[:3],
        "model": model_used,
    }


def invoke_gemini_explain(topic: str, api_key: str, primary_model: str) -> tuple[bool, int, dict[str, Any]]:
    """Call Google Gemini generateContent API with structured JSON schema."""
    prompt = f"""You are a friendly, patient tutor helping a beginner student understand an academic topic in simple, clear language.

Topic: "{topic}"

Please return a structured JSON object with:
1. "topic": the clean, properly capitalized topic name.
2. "explanation": a warm, beginner-friendly explanation written in simple everyday language (2 to 3 short paragraphs separated by blank lines). Include one relatable real-world analogy so a first-time learner immediately gets it. Avoid unexplained jargon.
3. "keyPoints": an array of EXACTLY 5 concise, high-value bullet points summarizing the most important things to remember. Each point should be 1 clear sentence without leading bullet characters or numbering.
4. "quiz": an array of EXACTLY 3 multiple-choice quiz questions that test understanding of the explanation and key points. Each question object must include:
   - "question": a clear beginner-friendly question string.
   - "options": an array of EXACTLY 4 distinct answer choices (strings, without "A)" / "B)" prefixes).
   - "correctIndex": integer 0, 1, 2, or 3 pointing to the single correct choice in "options".
   - "explanation": a short, encouraging 1-2 sentence explanation of why that answer is correct.

Stay accurate and educational. Never include HTML tags or markdown fences inside the JSON values."""

    payload = {
        "contents": [{"role": "user", "parts": [{"text": prompt}]}],
        "generationConfig": {
            "temperature": 0.5,
            "responseMimeType": "application/json",
            "responseSchema": {
                "type": "OBJECT",
                "properties": {
                    "topic": {"type": "STRING"},
                    "explanation": {"type": "STRING"},
                    "keyPoints": {"type": "ARRAY", "items": {"type": "STRING"}},
                    "quiz": {
                        "type": "ARRAY",
                        "items": {
                            "type": "OBJECT",
                            "properties": {
                                "question": {"type": "STRING"},
                                "options": {"type": "ARRAY", "items": {"type": "STRING"}},
                                "correctIndex": {"type": "INTEGER"},
                                "explanation": {"type": "STRING"},
                            },
                            "required": ["question", "options", "correctIndex", "explanation"],
                        },
                    },
                },
                "required": ["topic", "explanation", "keyPoints", "quiz"],
            },
        },
    }
    body_bytes = json.dumps(payload).encode("utf-8")

    models_to_try: list[str] = [primary_model]
    for fallback in FALLBACK_MODELS:
        if fallback not in models_to_try:
            models_to_try.append(fallback)

    last_error = {
        "error": "Unable to reach Gemini AI right now.",
        "code": "AI_UNAVAILABLE",
    }

    for model_name in models_to_try:
        safe_model = urllib.parse.quote(model_name, safe="")
        url = f"https://generativelanguage.googleapis.com/v1beta/models/{safe_model}:generateContent"
        req = urllib.request.Request(
            url,
            data=body_bytes,
            method="POST",
            headers={
                "Content-Type": "application/json; charset=utf-8",
                "x-goog-api-key": api_key,
            },
        )
        try:
            with urllib.request.urlopen(req, timeout=45) as resp:
                raw_text = resp.read().decode("utf-8")
        except urllib.error.HTTPError as exc:
            status = exc.code
            err_detail = ""
            try:
                err_json = json.loads(exc.read().decode("utf-8"))
                err_detail = str(err_json.get("error", {}).get("message", ""))
            except Exception:
                pass

            if status == 404:
                last_error = {
                    "error": f"The configured Gemini model ('{model_name}') was not found.",
                    "code": "MODEL_NOT_FOUND",
                }
                continue
            if status in (401, 403) or (status == 400 and "api key" in err_detail.lower()):
                return False, 401, {
                    "error": (
                        "Your Gemini API key was rejected by Google AI. Please double-check "
                        "GEMINI_API_KEY in your .env file and ensure the Generative Language API is enabled."
                    ),
                    "code": "INVALID_API_KEY",
                }
            if status == 429:
                return False, 429, {
                    "error": "Gemini AI rate limit reached. Please wait a few seconds and try again.",
                    "code": "RATE_LIMIT",
                }
            if status == 400:
                return False, 400, {
                    "error": "Gemini AI could not process that topic request. Please try rephrasing your topic.",
                    "code": "BAD_REQUEST",
                }
            return False, 502, {
                "error": f"Gemini AI returned an error (HTTP {status}). Please try again in a moment.",
                "code": "AI_UNAVAILABLE",
            }
        except TimeoutError:
            return False, 504, {
                "error": "Gemini AI took too long to respond. Please try again.",
                "code": "TIMEOUT",
            }
        except urllib.error.URLError:
            return False, 502, {
                "error": "Could not connect to the Gemini API. Please check your internet connection and try again.",
                "code": "NETWORK_ERROR",
            }

        try:
            api_data = json.loads(raw_text)
            candidates = api_data.get("candidates") or []
            if not candidates:
                return False, 502, {
                    "error": "Gemini AI did not return an explanation for that topic. Please try a different academic topic.",
                    "code": "EMPTY_AI_RESPONSE",
                }
            parts = candidates[0].get("content", {}).get("parts") or []
            content_text = "".join(str(p.get("text", "")) for p in parts if isinstance(p, dict))
            if not content_text.strip():
                return False, 502, {
                    "error": "Gemini AI returned an empty response. Please try again.",
                    "code": "EMPTY_AI_RESPONSE",
                }
            validated = parse_and_validate_ai_payload(content_text, topic, model_name)
            return True, 200, validated
        except (json.JSONDecodeError, ValueError):
            return False, 502, {
                "error": 'Gemini AI returned an unexpected format. Please click "Explain with AI" to try again.',
                "code": "MALFORMED_AI_JSON",
            }

    return False, 502, last_error


class TopicExplainerHandler(BaseHTTPRequestHandler):
    server_version = "AITopicExplainer/1.0"

    def log_message(self, format: str, *args: Any) -> None:
        # Keep console logs clean without logging request bodies or secrets.
        sys.stdout.write(f"[{self.log_date_time_string()}] {format % args}\n")

    def _send_bytes(
        self,
        status: int,
        content_type: str,
        body: bytes,
        cache_control: str = "no-store",
        head_only: bool = False,
    ) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", cache_control)
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Content-Security-Policy", CSP_HEADER)
        self.end_headers()
        if not head_only and body:
            self.wfile.write(body)

    def _send_json(self, status: int, data: dict[str, Any], head_only: bool = False) -> None:
        raw = json.dumps(data, ensure_ascii=False).encode("utf-8")
        self._send_bytes(status, "application/json; charset=utf-8", raw, head_only=head_only)

    def _handle_read(self, head_only: bool) -> None:
        parsed_url = urllib.parse.urlsplit(self.path)
        path = parsed_url.path

        if path == "/api/health":
            cfg = get_server_config()
            self._send_json(
                HTTPStatus.OK,
                {"ok": True, "configured": cfg["configured"], "model": cfg["model"]},
                head_only=head_only,
            )
            return

        if path.startswith("/api/"):
            self._send_json(HTTPStatus.NOT_FOUND, {"error": "API endpoint not found."}, head_only=head_only)
            return

        target_file, err_status = resolve_static_path(path)
        if target_file is None:
            msg = b"<h1>404 - Not Found</h1>" if err_status == HTTPStatus.NOT_FOUND else b"<h1>Invalid Request</h1>"
            self._send_bytes(err_status, "text/html; charset=utf-8", msg, head_only=head_only)
            return

        cache = "no-store" if target_file.name == "index.html" else "no-cache"
        self._send_bytes(err_status, get_mime_type(target_file), target_file.read_bytes(), cache, head_only=head_only)

    def do_GET(self) -> None:
        self._handle_read(head_only=False)

    def do_HEAD(self) -> None:
        self._handle_read(head_only=True)

    def do_POST(self) -> None:
        parsed_url = urllib.parse.urlsplit(self.path)
        if parsed_url.path != "/api/explain":
            self._send_json(HTTPStatus.NOT_FOUND, {"error": "API endpoint not found."})
            return

        try:
            content_length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            self._send_json(HTTPStatus.BAD_REQUEST, {"error": "Invalid Content-Length.", "code": "INVALID_JSON"})
            return

        if content_length < 0 or content_length > MAX_REQUEST_BYTES:
            self._send_json(HTTPStatus.REQUEST_ENTITY_TOO_LARGE, {"error": "Request payload is too large."})
            return

        try:
            raw_body = self.rfile.read(content_length).decode("utf-8") if content_length > 0 else ""
            body = json.loads(raw_body) if raw_body.strip() else {}
            if not isinstance(body, dict):
                raise ValueError("JSON body must be an object.")
        except (UnicodeDecodeError, json.JSONDecodeError, ValueError):
            self._send_json(
                HTTPStatus.BAD_REQUEST,
                {"error": "Invalid request body. Please enter a topic and try again.", "code": "INVALID_JSON"},
            )
            return

        topic, val_err = validate_topic(body.get("topic"))
        if val_err is not None or topic is None:
            self._send_json(HTTPStatus.BAD_REQUEST, val_err or {"error": "Invalid topic.", "code": "INVALID_TOPIC"})
            return

        cfg = get_server_config()
        if not cfg["configured"]:
            self._send_json(
                HTTPStatus.SERVICE_UNAVAILABLE,
                {
                    "error": (
                        "Gemini API key is not configured on the server yet. "
                        "Copy .env.example to .env, add your GEMINI_API_KEY, and try again."
                    ),
                    "code": "MISSING_API_KEY",
                },
            )
            return

        ok, status, payload = invoke_gemini_explain(topic, cfg["api_key"], cfg["model"])
        self._send_json(status, payload)


def main() -> None:
    port_override = None
    if len(sys.argv) > 1:
        try:
            port_override = int(sys.argv[1])
        except ValueError:
            print("Usage: python server.py [port]")
            sys.exit(1)

    cfg = get_server_config(port_override)
    host = (os.environ.get("HOST") or "127.0.0.1").strip() or "127.0.0.1"
    port = cfg["port"]
    httpd = ThreadingHTTPServer((host, port), TopicExplainerHandler)

    print("")
    print("=====================================================")
    print("   AI Topic Explainer Server (Python) is running!")
    print(f"   Listening on: http://{host}:{port}")
    print(f"   Model: {cfg['model']}")
    if cfg["configured"]:
        print("   API Key: Configured (kept securely server-side)")
    else:
        print("   API Key: NOT CONFIGURED YET")
        print("   -> Copy .env.example to .env and add GEMINI_API_KEY")
    print("   Press Ctrl+C to stop.")
    print("=====================================================")
    print("")

    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\nShutting down server...")
    finally:
        httpd.server_close()


if __name__ == "__main__":
    main()
