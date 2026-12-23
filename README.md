# AI Topic Explainer – Learn Anything, Simply!

A modern, beginner-friendly web application that turns difficult academic topics into clear explanations, concise revision bullets, and interactive quizzes—powered live by the **Google Gemini AI API** through a secure local backend server.

## Features

For any academic topic you enter, **AI Topic Explainer** generates three structured cards:

1. **Simple Explanation** — Clear, jargon-free explanation with a relatable real-world analogy, estimated reading time, and a one-click **Copy** button.
2. **5 Important Key Points** — Five concise takeaways tailored for quick revision and exams.
3. **Interactive 3-Question Quiz** — Four choices per question, instant right/wrong feedback, live score counter, **Show/Hide All Answers** toggle, short explanations, and **Reset Quiz** button.

Additional polish:
- Responsive light blue, white, and purple UI with smooth loading states and skeleton placeholders
- Ready-to-click example topic chips for instant exploration
- Client-side & server-side input validation (2–200 characters)
- Live `/api/health` status pill in the navbar (shows whether the server API key is configured—never exposing the key)
- Graceful handling for missing/invalid API keys, rate limits, timeouts, and malformed AI output

## Project Structure

```text
ai-topic-explainer/
├── .env.example     # Environment variable template (copy to .env)
├── .gitignore       # Excludes secrets (.env*), node_modules, build outputs, logs, OS files
├── README.md        # Setup, configuration & run guide
├── start.bat        # One-click Windows launcher (PowerShell backend)
├── server.ps1       # Zero-dependency Windows PowerShell server + Gemini API proxy
├── server.py        # Zero-dependency cross-platform Python 3 server + Gemini API proxy
└── public/
    ├── index.html   # Responsive page layout (Home, How It Works, About)
    ├── styles.css   # Modern light blue, white & purple theme with animations
    └── app.js       # Input validation, API client, safe DOM rendering & interactive quiz
```

## Architecture Overview

```text
Student Browser (public/)  --->  Local Backend (/api/explain, /api/health)  --->  Google Gemini API
```

- Both `server.ps1` and `server.py` expose the exact same endpoints using **zero third-party packages**, so there are no external dependencies to install.
- All secrets remain strictly on the server; the browser never sees `GEMINI_API_KEY`.

## Environment Variables

Copy `.env.example` to `.env` in the project root and set your values:

| Variable | Required | Default | Description |
| :--- | :--- | :--- | :--- |
| `GEMINI_API_KEY` | Yes | — | Your Google Gemini API key from [Google AI Studio](https://aistudio.google.com/apikey) |
| `GEMINI_MODEL` | No | `gemini-flash-latest` | Primary Gemini model name (falls back to `gemini-2.5-flash` / `gemini-2.0-flash` if unavailable) |
| `PORT` | No | `3000` | Port for the local web server |

> **Security:** Never commit `.env`, `.env.local`, API keys, or GitHub tokens to version control. Both `.env` and `.env.local` are excluded in `.gitignore`.

## Quick Start

### Option A: Windows (PowerShell — Zero Installs)

1. Copy `.env.example` to `.env` and add your `GEMINI_API_KEY`.
2. Double-click `start.bat` **or** run:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\server.ps1
   ```
3. Open `http://localhost:3000` in your browser.

### Option B: Cross-Platform (Python 3 — Windows, macOS, Linux)

1. Copy `.env.example` to `.env` and add your `GEMINI_API_KEY`.
2. Run:
   ```bash
   python server.py
   ```
   *(You can optionally pass a custom port, e.g., `python server.py 8080`.)*
3. Open `http://localhost:3000` in your browser.

## API Endpoints

- `GET /api/health` — Returns `{ "ok": true, "configured": boolean, "model": string }`.
- `POST /api/explain` — Accepts `{ "topic": "Photosynthesis" }` and returns `{ "topic", "explanation", "keyPoints": [5], "quiz": [3], "model" }`.

## Deploy Live (Free Public HTTPS Link on Render)

This repository includes `render.yaml` and `Procfile` so you can deploy both the frontend and backend securely in ~1 minute:

1. Sign in at [render.com](https://render.com) with your GitHub account.
2. Click **New + → Blueprint** (or **Web Service**) and select **`divyan26cse/web-application-skill-lab`**.
3. When prompted for environment variables, paste your **`GEMINI_API_KEY`** from [Google AI Studio](https://aistudio.google.com/apikey) (`HOST=0.0.0.0` and `GEMINI_MODEL=gemini-flash-latest` are preconfigured).
4. Click **Apply / Create Web Service** — Render will publish your live HTTPS URL (e.g., `https://ai-topic-explainer-xxxx.onrender.com`).

> **Note:** GitHub Pages alone only hosts static HTML/CSS/JS and cannot run `/api/explain` securely with a hidden server-side API key. Use Render (or another backend host like Railway/Fly.io) for a full working live link.

## Security Highlights

- `GEMINI_API_KEY` is read strictly server-side and passed via the `x-goog-api-key` HTTP header.
- Frontend code renders all AI output with `textContent` to prevent XSS/script injection.
- Static file serving blocks path traversal (`..`, `\`, null bytes) and serves strict security headers (`Content-Security-Policy`, `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: no-referrer`).
- Request payload size is capped at 64 KB.

## License

Built for educational purposes. AI-generated explanations are a study aid—always cross-check critical facts with course materials.
