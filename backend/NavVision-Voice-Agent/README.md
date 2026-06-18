# NavVision Voice Agent

A LiveKit-powered voice assistant for visually impaired users that integrates with the NavVision Flutter app.
Handles real-time navigation guidance, scene description, OCR text reading, and voice commands — entirely free to run.

---

## Table of Contents

1. [Project Context & Full Picture](#1-project-context--full-picture)
2. [Architecture Explained](#2-architecture-explained)
3. [Tech Stack — What, Why, and How Good](#3-tech-stack--what-why-and-how-good)
4. [The Ollama Question](#4-the-ollama-question)
5. [State Machine — How the Agent Thinks](#5-state-machine--how-the-agent-thinks)
6. [Quick Start](#6-quick-start)
7. [Configuration (.env)](#7-configuration-env)
8. [Testing Without the Flutter App](#8-testing-without-the-flutter-app)
9. [Flutter Integration Guide](#9-flutter-integration-guide)
10. [Data Channel Protocol Reference](#10-data-channel-protocol-reference)
11. [Google Maps Setup](#11-google-maps-setup)
12. [Switching to Fully Local (Ollama)](#12-switching-to-fully-local-ollama)
13. [TTS Voice Options](#13-tts-voice-options)
14. [Production Deployment](#14-production-deployment)
15. [Project File Structure](#15-project-file-structure)
16. [Agent Context (For AI Assistants)](#16-agent-context-for-ai-assistants)

---

## 1. Project Context & Full Picture

**NavVision** is a mobile app for visually impaired users. The Flutter app drives three AI pipelines:
- **YOLOv8n** — detects objects (chairs, doors, people) and their distances via DepthAnythingV2 (runs on the backend server, frames streamed from the phone)
- **Scene description** — describes the user's surroundings from a camera frame, via Groq-hosted Llama 4 Scout vision (proxied through the backend's `/caption` endpoint so the Groq key stays server-side)
- **OCR** — reads text from images aloud, same Llama 4 Scout vision pipeline as scene description

The app has a **4-corner button UI** (designed for blind users who navigate by touch):
- Top-right → Navigation assistance
- Bottom-right → Read text (OCR)
- Bottom-left → Describe scene
- Top-left → Voice command

**What was missing:** a smart voice agent that ties all of this together — greeting the user, speaking the pipeline outputs intelligently, listening for commands, and responding naturally.

**This repo** is that voice agent. It is a Python server that:
- Connects to the Flutter app in real-time over WebRTC (via LiveKit)
- Listens to the user's voice via microphone
- Speaks responses through the phone's speaker
- Receives text outputs from the Flutter pipeline (navigation directions, scene descriptions, OCR results) and reads them aloud smartly
- Sends commands back to Flutter to control which screen/module is active

---

## 2. Architecture Explained

```
┌──────────────────────────────────────────────────────────────┐
│                   YOUR LAPTOP / SERVER (Python)               │
│                                                               │
│   agent.py  ──  the brain / state machine                     │
│       │                                                       │
│       ├── VAD    (Silero, local)      when is user speaking?  │
│       ├── STT    (Groq Whisper)       speech → text           │
│       ├── LLM    (Groq llama-3.3-70b) understand + respond   │
│       └── TTS    (edge-tts)           text → spoken audio     │
│                                                               │
│   main.py  ──  FastAPI server (same machine)                  │
│       ├── /token     issues LiveKit access tokens              │
│       ├── /ws        YOLOv8n + DepthAnythingV2 obstacle feed   │
│       └── /caption    proxies image captions to Groq           │
│                       (Llama 4 Scout vision — scene + OCR)     │
│                                                               │
│   Everything connected through livekit-agents framework       │
└───────────────────────────┬──────────────────────────────────┘
                            │  WebRTC (agent) + HTTP/WS (main.py)
                            ▼
              ┌─────────────────────────┐
              │   LiveKit Cloud          │  just a relay/router
              │   (navvision-7cc6ji3o)   │  routes audio & data
              └─────────────┬───────────┘
                            │
                            ▼
┌──────────────────────────────────────────────────────────────┐
│                   Flutter App (phone)                         │
│                                                               │
│   Camera capture + UI only — all inference happens on the    │
│   backend server above. The phone streams frames out and     │
│   plays narration back; it does not run any model locally.   │
│                                                               │
│   Mic audio ─────────────────────────────────────────►       │
│   ◄─────────────────────────────────── TTS audio back        │
│   Pipeline texts ────────────────────────────────────►       │
│   ◄──────────────────────────────── agent commands back      │
└──────────────────────────────────────────────────────────────┘
```

**Key design principle:** The phone captures and displays; the backend server does all inference (vision and voice) and the agent narrates the results back. They communicate through LiveKit's data/audio channels (voice + commands) and a plain HTTP/WebSocket connection to `main.py` (camera frames + captions). The phone's CPU/GPU is never touched by any model.

---

## 3. Tech Stack — What, Why, and How Good

### LiveKit — WebRTC backbone

**What it is:** An open-source real-time communication platform. The Python agent and the Flutter app both join a "room" on LiveKit's servers. Audio streams bidirectionally over WebRTC. Structured data (JSON) travels over a separate data channel.

**Why it was chosen:**
- Industry standard for production voice AI agents
- Handles all the hard WebRTC complexity (NAT traversal, codecs, reconnection)
- `livekit-agents` Python SDK is purpose-built for STT→LLM→TTS pipelines
- Flutter's `livekit_client` package is mature and works on iOS and Android
- Free tier is generous enough for development and light production use

**How good for mobile:** Excellent. Designed for exactly this use case. Latency is 200–400ms end-to-end. Scales automatically. The phone app only needs a token to connect — no audio processing or AI runs on the device for the voice agent.

---

### Silero VAD — Voice Activity Detection

**What it is:** A tiny neural network (~1 MB) that runs fully offline on your CPU and detects when a human is speaking vs. silence or background noise.

**Why it was chosen:**
- Without VAD, the STT would run constantly, burning through the Groq free quota instantly
- Silero is the go-to VAD for Python voice agents — fast (~1ms per frame), accurate, no API key
- It's bundled directly into `livekit-agents[silero]` — zero extra setup

**How good for mobile:** VAD runs on the laptop server, not on the phone. The phone just streams raw mic audio over WebRTC. The server decides when speech starts/stops before calling the STT. This is the correct design — no battery drain on the phone.

---

### Groq Whisper — Speech to Text (STT)

**What it is:** OpenAI's Whisper speech recognition model, hosted on Groq's custom LPU (Language Processing Unit) chips. Exposed via an OpenAI-compatible REST API.

**Why it was chosen:**
- Fastest Whisper API available — typically 200–300ms to transcribe a sentence
- Free tier: 14,400 audio seconds per day (~4 hours of speech)
- OpenAI-API compatible — the `livekit-plugins-openai` package works with it by just changing the `base_url`
- Much faster than running Whisper locally on a laptop CPU

**How good for mobile:** Very good. The audio path is: phone mic → LiveKit → Python agent → Groq → text back to agent in ~300ms. The only risk is the free tier limit, which is plenty for testing but would need a paid plan for production with multiple simultaneous users.

**Model used:** `whisper-large-v3-turbo` — Groq's fastest Whisper variant.

---

### Groq LLM (llama-3.3-70b-versatile) — The Brain

**What it is:** Meta's Llama 3.3, a 70-billion parameter open-source language model, hosted on Groq's LPU infrastructure for free.

**Why it was chosen:**
- The LLM handles the genuinely smart parts: understanding ambiguous voice commands, generating varied natural-sounding responses, and extracting destinations from conversational speech
- Simple keyword matching cannot handle "I want to find that pharmacy I went to last week" — an LLM can
- Groq's free tier serves Llama 3.3 70B — a model that would require ~40GB of VRAM to run locally
- OpenAI-API compatible, so the same plugin that could talk to OpenAI talks to Groq with a different `base_url`

**How good for mobile:** The LLM runs entirely on Groq's servers — zero phone resource usage. Response time for short prompts (intent detection, varied phrases) is 200–500ms due to Groq's hardware advantage.

**Note on model naming:**
- `llama-3.3-70b-versatile` = what you're running now via Groq (Meta's Llama 3.3, 70 billion parameters)
- `llama3.2:3b` = what you'd use via Ollama locally (Meta's Llama 3.2, 3 billion parameters — much smaller)
- Meta makes the models. Groq hosts them fast. Ollama lets you run them locally.

---

### edge-tts — Text to Speech (TTS)

**What it is:** A Python library that calls Microsoft's Azure TTS endpoint — the same engine powering Windows Narrator and Edge browser read-aloud. No API key required. Microsoft provides this for free.

**Why it was chosen:**
- Free with no API key or signup
- `en-US-AriaNeural` sounds genuinely natural — warm, clear, not robotic
- For a project serving visually impaired users, voice quality is critical
- Alternatives: ElevenLabs (~$5/mo), Cartesia (~$0.10/1000 chars) — edge-tts is just as good for this use case

**How good for mobile:** TTS runs on the laptop and sends synthesized audio to the phone over WebRTC as a standard audio stream — the phone plays it exactly like a phone call audio. Requires internet (calls Microsoft's servers), but any navigation app needs internet anyway.

**Custom plugin:** Because `livekit-agents` doesn't have a built-in edge-tts plugin, a custom one was written in `plugins/edge_tts_plugin.py`. It calls edge-tts, decodes the returned MP3 to raw PCM using `miniaudio`, and feeds it to LiveKit's audio pipeline as 24kHz mono frames.

---

### livekit-agents 1.5.17 — Agent Framework

**What it is:** The Python SDK that wires VAD + STT + LLM + TTS into a single pipeline and handles all the WebRTC session management.

**Key classes used:**
- `Agent` — base class for the NavVision agent. Has `on_enter()` (greeting) and hooks into the speech pipeline
- `AgentSession` — the runtime that manages one user conversation. Has `say()` and `generate_reply()`
- `WorkerOptions` — configures the agent as a LiveKit worker process

---

## 4. The Ollama Question

### What Ollama is

Ollama is a tool that lets you download and run open-source AI models locally on your own machine. Think of it as a package manager for AI models. You run `ollama pull llama3.2:3b` and it downloads Meta's Llama 3.2 model to your hard drive. From then on, it runs entirely offline — no internet, no API key, no usage limits.

Ollama is NOT the model maker. The models come from:
- **Meta** — Llama series (llama3.2, llama3.3, llama3.1...)
- **Mistral AI** — Mistral, Mixtral
- **Google** — Gemma
- **Microsoft** — Phi-3
- Most are also downloadable from HuggingFace

### Why Ollama was originally planned

The original requirement was a "locally ran LLM from HuggingFace." Ollama is the standard way to achieve that. The plan was: LLM runs 100% on your laptop, no internet needed for the AI brain, no API costs.

### Why you don't need it right now

Groq offers the **same models** (Llama 3.3) but runs them on their own fast cloud hardware, for free. For testing, Groq is strictly better than Ollama because:
- Faster (Groq's LPU chips vs your CPU)
- Better quality (70B model vs 3B model locally)
- Already set up (just an API key in `.env`)
- No 2GB download

### When to switch to Ollama

| Reason | When |
|--------|------|
| Fully offline operation | If the deployment location has no reliable internet |
| Exceed Groq free limits | In production with many simultaneous users |
| Cost control | When paying per-request API costs at scale |
| Data privacy | If user voice data must never leave the local network |

### How to switch (one line change)

In `.env`, change:
```
LLM_PROVIDER=groq    →    LLM_PROVIDER=ollama
```

Then install Ollama from https://ollama.com and run:
```bash
ollama pull llama3.2:3b    # ~2GB, runs on CPU, good quality
ollama pull llama3.1:8b    # ~5GB, better quality
```

The agent code (`_build_llm()` function in `agent.py`) handles the switch automatically.

---

## 5. State Machine — How the Agent Thinks

The agent has 6 states. All transitions are logged to the console.

```
                    ┌─────────────────────────────────────┐
                    │                HOME                  │
                    │  greeting + 4-corner instructions    │
                    └──┬──────┬──────────┬────────────┬───┘
           button tap  │      │          │            │  button tap
           or voice    │      │          │            │  or voice
                       ▼      ▼          ▼            ▼
                  NAVIGATION SCENE_DESC  OCR      VOICE_CMD
                       │      │          │            │
                       └──────┴──────────┴────────────┘
                                    │
                           user says "stop/cancel/end"
                                    │
                                    ▼
                            CONFIRMING_EXIT
                           "Shall I end this?"
                            /              \
                      user: yes          user: no
                          /                  \
                       HOME            previous state resumes
```

### What each state does

**HOME** — plays a randomised greeting that includes the 4 corner button instructions. Waits for a button tap (data channel) or voice command.

**NAVIGATION** — runs `_nav_speak_loop()` as a background task. Receives navigation pipeline texts from Flutter, applies debouncing logic:
- Warnings ("Careful, obstacle at 1.2m") → spoken immediately, interrupts any current speech
- Directions ("Keep going forward") → queued, only the most recent one spoken after 2 seconds of silence

**SCENE_DESC** — tells Flutter to capture and caption (Groq-hosted Llama 4 Scout vision, via the backend's `/caption` proxy). Receives the description text, speaks it, then asks if the user wants another look.

**OCR** — tells Flutter to capture and run OCR. Receives the extracted text, reads it aloud prefixed with "I'm going to read the text I've extracted", then asks if the user wants to read more.

**VOICE_CMD** — listens to free-form user speech and classifies intent using keyword matching first, LLM fallback second. Can launch any module or start a Google Maps route.

**CONFIRMING_EXIT** — triggered by stop words (stop, cancel, quit, end, abort, halt, pause, nevermind). Asks the user to confirm. Yes → HOME. No → resumes previous state.

---

## 6. Quick Start

### Prerequisites

| Tool | Version | Where |
|------|---------|-------|
| Python | 3.10+ | https://python.org |
| LiveKit account | free | https://cloud.livekit.io |
| Groq account | free | https://console.groq.com |

### Windows setup

```bat
cd navvision_agent
setup_venv.bat
copy .env.example .env
```

### Linux / macOS setup

```bash
cd navvision_agent
chmod +x setup_venv.sh && ./setup_venv.sh
cp .env.example .env
```

### Run

```bat
.venv\Scripts\activate
python agent.py dev
```

Open `http://localhost:7880` in Chrome → click Connect → speak to the agent.

---

## 7. Configuration (.env)

### Minimum required (what you need to get running)

```env
LIVEKIT_URL=wss://your-project.livekit.cloud
LIVEKIT_API_KEY=APIxxxxxxxxxxxxxxx
LIVEKIT_API_SECRET=very-long-secret

GROQ_API_KEY=gsk_xxxxxxxxxxxxxxxx

LLM_PROVIDER=groq
```

### Full reference

```env
# LiveKit — from cloud.livekit.io → Settings → Keys
LIVEKIT_URL=wss://your-project.livekit.cloud
LIVEKIT_API_KEY=APIxxxxxxxxxxxxxxx
LIVEKIT_API_SECRET=very-long-secret

# Groq — from console.groq.com → API Keys
GROQ_API_KEY=gsk_xxxxxxxxxxxxxxxx
STT_BASE_URL=https://api.groq.com/openai/v1

# LLM provider: "groq" (default, no Ollama needed) or "ollama" (fully local)
LLM_PROVIDER=groq
GROQ_LLM_MODEL=llama-3.3-70b-versatile

# Ollama (only used when LLM_PROVIDER=ollama)
OLLAMA_BASE_URL=http://localhost:11434/v1
OLLAMA_MODEL=llama3.2:3b

# TTS voice — run: python -m edge_tts --list-voices
TTS_VOICE=en-US-AriaNeural

# Google Maps (optional — only for "take me to X" voice commands)
GOOGLE_MAPS_API_KEY=
```

---

## 8. Testing Without the Flutter App

### Step 1 — start the agent
```bat
.venv\Scripts\activate
python agent.py dev
```

### Step 2 — open the Agent Console
Go to `http://localhost:7880` in Chrome. Click **Connect** and allow mic access. The agent immediately greets you.

### Step 3 — test voice interactions
Speak naturally. Suggested test phrases:

| What to say | What should happen |
|-------------|-------------------|
| *(just connect)* | Agent greets you with all 4 corner button instructions |
| "stop" | Agent asks "Shall I end this and take you back home?" |
| "yes" | Agent confirms and gives home-screen greeting |
| "navigate" | Agent activates navigation mode |
| "describe the scene" | Agent activates scene description mode |
| "read text" | Agent activates OCR mode |
| "take me to the nearest hospital" | Agent extracts destination, starts Maps flow |

### Step 4 — simulate Flutter button taps (browser console)

Open Chrome DevTools (F12) → Console tab → paste these:

```javascript
// Simulate top-right corner tap (navigation)
room.localParticipant.publishData(
  new TextEncoder().encode(JSON.stringify({event:"module_start", module:"navigation"})),
  {reliable: true}
);

// Simulate a navigation pipeline warning
room.localParticipant.publishData(
  new TextEncoder().encode(JSON.stringify({event:"navigation_text", text:"Careful, chair at 1.2 meters"})),
  {reliable: true}
);

// Simulate a scene description result
room.localParticipant.publishData(
  new TextEncoder().encode(JSON.stringify({event:"scene_description", text:"A bright kitchen with a table and two chairs. A window on the left lets in natural light."})),
  {reliable: true}
);

// Simulate OCR result
room.localParticipant.publishData(
  new TextEncoder().encode(JSON.stringify({event:"ocr_text", text:"EXIT. Push bar to open."})),
  {reliable: true}
);
```

---

## 9. Flutter Integration Guide

### Step 1 — pubspec.yaml

```yaml
dependencies:
  livekit_client: ^2.4.0
```

### Step 2 — Connect to the room on app start

```dart
import 'package:livekit_client/livekit_client.dart';
import 'dart:convert';

class NavVisionService {
  late Room _room;

  Future<void> connect() async {
    final token = await _fetchToken(); // see Step 3
    _room = Room();
    await _room.connect('wss://navvision-7cc6ji3o.livekit.cloud', token);

    // Listen for commands from the agent
    _room.createListener()
      ..on<DataReceivedEvent>((event) {
        final msg = jsonDecode(utf8.decode(event.data)) as Map;
        _handleAgentCommand(msg);
      });
  }

  void _handleAgentCommand(Map msg) {
    final command = msg['command'];
    switch (command) {
      case 'go_home':          _navigateToHome(); break;
      case 'launch_module':    _launchModule(msg['module']); break;
      case 'capture_scene':    _triggerSceneCapture(); break;
      case 'capture_ocr':      _triggerOCRCapture(); break;
      case 'request_gps':      _sendGPS(); break;
      case 'maps_route':       _showMapRoute(msg['steps']); break;
      case 'start_maps_navigation': _openGoogleMaps(msg['query']); break;
    }
  }
}
```

### Step 3 — Token server (run on the same machine as the agent)

Never put the LiveKit API secret in the Flutter app. Generate tokens server-side:

```python
# token_server.py  —  run alongside agent.py
from livekit import api
from fastapi import FastAPI
import os

app = FastAPI()

@app.get("/token")
def get_token(user_id: str = "user"):
    token = (
        api.AccessToken(
            api_key=os.getenv("LIVEKIT_API_KEY"),
            api_secret=os.getenv("LIVEKIT_API_SECRET"),
        )
        .with_identity(user_id)
        .with_grants(api.VideoGrants(room_join=True, room="navvision"))
        .to_jwt()
    )
    return {"token": token}
```

Install and run:
```bash
pip install livekit-api fastapi uvicorn python-dotenv
uvicorn token_server:app --host 0.0.0.0 --port 8000
```

In Flutter fetch from: `http://YOUR_LAPTOP_IP:8000/token?user_id=user`

### Step 4 — Map 4 corner buttons to data channel messages

```dart
Future<void> _sendModuleStart(String module) async {
  final payload = utf8.encode(jsonEncode({
    'event': 'module_start',
    'module': module,
  }));
  await _room.localParticipant?.publishData(payload, reliable: true);
}

// Wire to your existing corner button handlers:
// Top-right corner    → _sendModuleStart('navigation')
// Bottom-right corner → _sendModuleStart('ocr')
// Bottom-left corner  → _sendModuleStart('scene')
// Top-left corner     → _sendModuleStart('voice_command')
```

### Step 5 — Forward pipeline outputs to the agent

```dart
// Called every time YOLOv8/DepthAnything produces a text line
void sendNavigationText(String text) {
  _room.localParticipant?.publishData(
    utf8.encode(jsonEncode({'event': 'navigation_text', 'text': text})),
    reliable: false, // fire-and-forget is fine for rapid nav texts
  );
}

// Called when the /caption backend proxy returns a scene description
void sendSceneDescription(String description) {
  _room.localParticipant?.publishData(
    utf8.encode(jsonEncode({'event': 'scene_description', 'text': description})),
    reliable: true,
  );
}

// Called when OCR produces its extracted text
void sendOCRText(String text) {
  _room.localParticipant?.publishData(
    utf8.encode(jsonEncode({'event': 'ocr_text', 'text': text})),
    reliable: true,
  );
}

// Called in response to agent's 'request_gps' command
void sendGPS(double lat, double lng) {
  _room.localParticipant?.publishData(
    utf8.encode(jsonEncode({'event': 'gps_location', 'lat': lat, 'lng': lng})),
    reliable: true,
  );
}

// Called if any pipeline throws an exception
void sendError(String message) {
  _room.localParticipant?.publishData(
    utf8.encode(jsonEncode({'event': 'module_error', 'message': message})),
    reliable: true,
  );
}
```

---

## 10. Data Channel Protocol Reference

### Flutter → Agent

| event | required fields | when to send |
|-------|----------------|-------------|
| `module_start` | `module`: `navigation` / `scene` / `ocr` / `voice_command` | User taps a corner button |
| `navigation_text` | `text` | Every line YOLOv8/DepthAnything outputs |
| `scene_description` | `text` | Vision caption (Groq Llama 4 Scout) completes a description |
| `ocr_text` | `text` | OCR model completes extraction |
| `gps_location` | `lat` (float), `lng` (float) | In response to agent's `request_gps` command |
| `module_error` | `message` (optional string) | Any pipeline exception |

### Agent → Flutter

| command | extra fields | what Flutter should do |
|---------|-------------|----------------------|
| `go_home` | — | Navigate to the home screen |
| `launch_module` | `module` (string) | Open the specified module screen |
| `capture_scene` | — | Trigger camera frame + caption via /caption proxy |
| `capture_ocr` | — | Trigger camera frame + run OCR |
| `request_gps` | — | Read device GPS and send `gps_location` back |
| `maps_route` | `destination` (string), `steps` (list of strings) | Show route on map |
| `start_maps_navigation` | `query` (string) | Open Google Maps app with this search query |

---

## 11. Google Maps Setup

Required only for voice commands like *"Take me to the nearest pharmacy"*.

1. Go to https://console.cloud.google.com
2. Create or select a project
3. Enable: **Directions API** and **Geocoding API**
4. Go to **Credentials** → **Create API Key**
5. Set it in `.env`: `GOOGLE_MAPS_API_KEY=your_key`

### What happens when a user says "Take me to X"

1. Agent sends the raw user speech to the LLM to extract just the destination name
2. Agent requests current GPS coordinates from Flutter (`request_gps` command)
3. Flutter responds with `gps_location` event
4. Agent calls Google Maps Directions API (walking mode) for a route
5. Agent speaks the first 3 steps turn-by-turn
6. Agent sends the full step list to Flutter via `maps_route` command (for map display)
7. Agent transitions to NAVIGATION state to continue with local pipeline guidance

---

## 12. Switching to Fully Local (Ollama)

When you want zero cloud dependency for the LLM:

### Step 1 — Install Ollama
Download from https://ollama.com/download/windows

### Step 2 — Pull a model
```bash
ollama pull llama3.2:3b    # recommended — fast, ~2GB, good quality
ollama pull llama3.1:8b    # better quality, ~5GB, needs 8GB+ RAM
ollama pull mistral:7b     # alternative, ~4GB
```

### Step 3 — Change one line in .env
```env
LLM_PROVIDER=ollama
```

That's it. Restart the agent. The `_build_llm()` function in `agent.py` handles the rest automatically.

### Model comparison

| | Groq cloud (default) | Ollama local |
|---|---|---|
| Model | Llama 3.3 70B | Llama 3.2 3B |
| Speed | Very fast (Groq LPU chips) | Moderate (your CPU) |
| Quality | Excellent (70B is huge) | Good (3B is capable) |
| Cost | Free with limits | Free, unlimited |
| Internet | Required | Not required |
| Setup | Already done | ~10 minutes |
| Who made it | Meta (Groq just hosts it) | Meta (Ollama just runs it) |

---

## 13. TTS Voice Options

List all available English voices:
```bash
.venv\Scripts\python.exe -m edge_tts --list-voices | findstr "en-"
```

Recommended voices for NavVision (clear and warm):

| Voice name | Style |
|-----------|-------|
| `en-US-AriaNeural` | Warm, friendly American female (default) |
| `en-US-GuyNeural` | Clear American male |
| `en-GB-SoniaNeural` | Clear British female |
| `en-US-JennyNeural` | Soft, calm American female |
| `en-AU-NatashaNeural` | Australian female |

Change voice in `.env`:
```env
TTS_VOICE=en-US-GuyNeural
```

---

## 14. Production Deployment

### Running on a cloud server

When you're ready to serve real users, move the agent to a VPS:

**Minimum specs for Groq LLM (no Ollama):** 1 vCPU, 1GB RAM — any $5/month VPS works  
**Minimum specs for Ollama llama3.2:3b:** 2 vCPU, 4GB RAM — ~$12/month on DigitalOcean/Hetzner

```bash
# On the server
git clone your-repo
cd navvision_agent
./setup_venv.sh
cp .env.example .env   # fill in values
source .venv/bin/activate
python agent.py start   # "start" instead of "dev" for production
```

### The Flutter app needs no changes

The phone connects to LiveKit Cloud, which routes to wherever your agent is running. The app doesn't care if the agent is on your laptop or a server in Frankfurt — it just needs the LiveKit room URL.

### Scaling

LiveKit's worker system automatically load-balances. If 10 users connect at once, LiveKit dispatches jobs to available agent workers. To handle more users, run more agent processes (or containers).

---

## 15. Project File Structure

```
navvision_agent/
├── agent.py                Main agent — state machine, LiveKit session, all module logic
├── config.py               Constants — stop words, intent keywords, debounce thresholds
├── maps_helper.py          Google Maps Directions API async wrapper
├── plugins/
│   ├── __init__.py
│   └── edge_tts_plugin.py  Custom livekit-agents TTS plugin using edge-tts + miniaudio
├── .env                    Your actual keys (never commit this)
├── .env.example            Template — safe to commit
├── requirements.txt        Python dependencies
├── setup_venv.bat          Windows one-click venv + install
├── setup_venv.sh           Linux/macOS one-click venv + install
└── README.md               This file
```

### Key dependencies

| Package | Version | Purpose |
|---------|---------|---------|
| `livekit-agents` | 1.5.17 | Agent framework, WebRTC session, STT/LLM/TTS pipeline |
| `livekit-plugins-openai` | 1.5.17 | STT (Groq Whisper) and LLM (Groq/Ollama) via OpenAI-compatible API |
| `livekit-plugins-silero` | 1.5.17 | Voice activity detection (local, no API key) |
| `edge-tts` | 7.2.8 | Microsoft TTS (free, no API key) |
| `miniaudio` | 1.71 | Decodes edge-tts MP3 output to raw PCM for LiveKit |
| `aiohttp` | 3.14.1 | Async HTTP for Google Maps API calls |
| `python-dotenv` | 1.2.2 | Loads `.env` file |

---

## 16. Agent Context (For AI Assistants)

*This section exists so a future AI assistant (like Claude) can pick up this project with full context without re-deriving everything.*

### What this project is
A Python LiveKit voice agent for the NavVision mobile app — a Flutter app that helps visually impaired users via backend-hosted YOLOv8n (navigation), Groq Llama 4 Scout vision (scene description and OCR, via the `/caption` proxy in `main.py`). The agent provides the voice layer: it greets users, speaks pipeline outputs intelligently, and listens for commands.

### Current working state (as of June 2026)
- All dependencies installed in `.venv` (Python 3.13, livekit-agents 1.5.17)
- `.env` configured with real keys (LiveKit + Groq)
- `LLM_PROVIDER=groq` — using Groq's llama-3.3-70b-versatile (no Ollama needed)
- `STT` — Groq Whisper large-v3-turbo
- `TTS` — edge-tts en-US-AriaNeural (custom plugin in `plugins/edge_tts_plugin.py`)
- Agent tested and imports cleanly. Run with: `python agent.py dev`
- Flutter integration not yet done — the agent is ready, Flutter side still needs the data channel wiring

### Architecture decisions made and why
- **Groq over Ollama for LLM** — same models, faster, already free, no 2GB download needed for testing. Switch via `LLM_PROVIDER=ollama` when going offline/production.
- **edge-tts over Cartesia/ElevenLabs** — free, no API key, natural voices, sufficient quality for accessibility use case.
- **Custom TTS plugin** — livekit-agents 1.5.17 has no edge-tts plugin. Built one in `plugins/edge_tts_plugin.py`. Key detail: `_run(self, output_emitter: AudioEmitter)` signature, `output_emitter.initialize()` then `output_emitter.push(pcm_bytes)` then `output_emitter.flush()`.
- **State machine** — 6 states (HOME, NAVIGATION, SCENE_DESC, OCR, VOICE_CMD, CONFIRMING_EXIT). Transitions driven by data channel (button taps) and voice (STT transcripts intercepted via `session.on("user_input_transcribed")`).
- **Navigation debouncing** — `_nav_speak_loop()` background task. Warnings spoken immediately. Directions queued, latest spoken after `NAV_DEBOUNCE_SECS` (2s) silence. Prevents audio chaos from rapid pipeline outputs.

### livekit-agents 1.5.17 API notes (verified against source)
- `Agent.on_enter(self)` — called once when session starts
- `Agent.on_user_turn_completed(self, turn_ctx, new_message)` — called after user speech, before LLM
- `session.say(text)` → returns `SpeechHandle` (awaitable via `__await__` → `wait_for_playout()`)
- `session.generate_reply()` → triggers LLM response
- `session.on("user_input_transcribed", handler)` — event has `.transcript` (str) and `.is_final` (bool)
- `ChunkedStream._run(self, output_emitter: AudioEmitter)` — correct signature in 1.5.x
- `output_emitter.initialize(request_id, sample_rate, num_channels, mime_type)`
- `output_emitter.push(pcm_bytes)` — raw S16LE bytes
- `output_emitter.flush()` — end of synthesis
- `utils.shortuuid()` — generates short unique ID for `request_id`

### What still needs to be done
1. Flutter side wiring — add `livekit_client` to pubspec, connect on app start, map 4 corner buttons to `publishData`, forward pipeline outputs (navigation texts, scene descriptions, OCR text) to agent
2. Token server — small FastAPI server to generate LiveKit access tokens (never put the secret in the Flutter app)
3. Google Maps API key — optional, only needed for "take me to X" voice commands
4. Ollama setup — optional, for fully offline LLM operation

### File locations of key logic
- State machine transitions: `agent.py` → `NavVisionAgent._on_user_transcribed()`
- Module activation: `agent.py` → `NavVisionAgent._activate_module()`
- Navigation debounce: `agent.py` → `NavVisionAgent._nav_speak_loop()`
- LLM provider selection: `agent.py` → `_build_llm()` (just before `entrypoint`)
- TTS audio generation: `plugins/edge_tts_plugin.py` → `EdgeTTSStream._run()`
- Intent keywords: `config.py`
- Google Maps: `maps_helper.py` → `MapsHelper.get_walking_directions()`
