# NavVision — AI Navigation Assistant for the Visually Impaired

NavVision is a real-time assistive application that gives visually impaired users a complete voice-driven interface to navigate their environment, read text, and understand their surroundings. The system is split into a Flutter mobile app (the user-facing interface) and a Python backend (AI models + voice agent).

---

## Table of Contents

1. [System Overview](#1-system-overview)
2. [High-Level Architecture](#2-high-level-architecture)
3. [Backend — Python Server](#3-backend--python-server)
   - 3.1 [FastAPI Application (main.py)](#31-fastapi-application-mainpy)
   - 3.2 [YOLO Object Detection](#32-yolo-object-detection)
   - 3.3 [Depth Estimation](#33-depth-estimation)
   - 3.4 [Navigation Pipeline (/ws WebSocket)](#34-navigation-pipeline-ws-websocket)
   - 3.5 [Image Captioning Proxy (/caption)](#35-image-captioning-proxy-caption)
   - 3.6 [LiveKit Token Endpoint (/token)](#36-livekit-token-endpoint-token)
4. [Voice Agent — Python (NavVision-Voice-Agent/)](#4-voice-agent--python-navvision-voice-agent)
   - 4.1 [Agent Architecture](#41-agent-architecture)
   - 4.2 [State Machine](#42-state-machine)
   - 4.3 [STT — Speech-to-Text](#43-stt--speech-to-text)
   - 4.4 [LLM — Language Model](#44-llm--language-model)
   - 4.5 [TTS — Text-to-Speech (EdgeTTS Plugin)](#45-tts--text-to-speech-edgetts-plugin)
   - 4.6 [VAD — Voice Activity Detection](#46-vad--voice-activity-detection)
   - 4.7 [Data Channel Protocol (Flutter ↔ Agent)](#47-data-channel-protocol-flutter--agent)
   - 4.8 [Navigation Narration Loop](#48-navigation-narration-loop)
   - 4.9 [Google Maps Integration](#49-google-maps-integration)
   - 4.10 [Configuration (config.py)](#410-configuration-configpy)
5. [Flutter App](#5-flutter-app)
   - 5.1 [App Entry Point](#51-app-entry-point)
   - 5.2 [HomeScreen](#52-homescreen)
   - 5.3 [Navigation Module (SpeechPage)](#53-navigation-module-speechpage)
   - 5.4 [Scene Description Module (CameraReaderScreen)](#54-scene-description-module-camerareaderscreen)
   - 5.5 [OCR / Text Reading Module (TextPage)](#55-ocr--text-reading-module-textpage)
   - 5.6 [VoiceAgentService](#56-voiceagentservice)
   - 5.7 [WebSocketService](#57-websocketservice)
   - 5.8 [GemmaService (Caption Proxy Client)](#58-gemmaservice-caption-proxy-client)
6. [Communication Flows](#6-communication-flows)
   - 6.1 [Session Startup Flow](#61-session-startup-flow)
   - 6.2 [Navigation Flow](#62-navigation-flow)
   - 6.3 [Scene Description Flow](#63-scene-description-flow)
   - 6.4 [OCR Flow](#64-ocr-flow)
   - 6.5 [Stop / Exit Flow](#65-stop--exit-flow)
   - 6.6 [Module Back-Button Flow](#66-module-back-button-flow)
7. [Models Used](#7-models-used)
8. [Environment Variables (.env)](#8-environment-variables-env)
9. [Dependencies](#9-dependencies)
   - 9.1 [Python Backend](#91-python-backend)
   - 9.2 [Flutter App](#92-flutter-app)
10. [Permissions](#10-permissions)
11. [Project File Structure](#11-project-file-structure)
12. [Running the Project](#12-running-the-project)
13. [Network Configuration](#13-network-configuration)
14. [Security Notes](#14-security-notes)

---

## 1. System Overview

NavVision operates as two processes running on the same machine (laptop/server), communicating with a Flutter app running on the user's phone:

```
┌─────────────────────────────────────┐          ┌──────────────────────────────┐
│           Phone (Flutter)           │          │    Laptop / Server           │
│                                     │          │                              │
│  ┌────────────────────────────┐     │◄─WS/HTTP─►  FastAPI (port 8000)        │
│  │  HomeScreen (always open)  │     │          │   • /ws  — nav frames        │
│  │  • VoiceAgentService       │     │          │   • /caption — OCR/scene     │
│  │    (LiveKit room, mic on)  │◄──LiveKit──►   │   • /token — JWT             │
│  └────────┬───────────────────┘     │          │                              │
│           │ push/pop routes         │          │  Voice Agent (subprocess)    │
│  ┌────────▼──────────────────────┐  │          │   • LiveKit room member      │
│  │  Navigation / Scene / OCR     │  │          │   • Groq STT (Whisper)       │
│  │  screens (pushed on demand)   │  │          │   • Groq LLM (Llama 3.3)    │
│  └───────────────────────────────┘  │          │   • Edge-TTS (Microsoft)     │
│                                     │          │   • Silero VAD               │
└─────────────────────────────────────┘          └──────────────────────────────┘
```

All AI inference (YOLO, Depth-Anything, Groq APIs, Edge-TTS) runs on the server. The phone only handles camera streaming and UI rendering.

---

## 2. High-Level Architecture

There are **two independent communication channels** between the phone and the server:

| Channel | Protocol | Purpose |
|---|---|---|
| **Navigation pipe** | WebSocket (`ws://server:8000/ws`) | Raw camera frames → obstacle alerts |
| **Voice agent pipe** | LiveKit WebRTC room | Two-way audio (mic + TTS) + JSON data channel (commands) |

These two channels are completely independent. The navigation WebSocket is only active while the Navigation screen is open. The LiveKit voice channel stays connected for the entire app session.

---

## 3. Backend — Python Server

**Entry point:** `backend/main.py`  
**Started with:** `python main.py` (from inside `backend/` using the venv)

The FastAPI server starts on `0.0.0.0:8000` and immediately spawns the Voice Agent as a child subprocess using `sys.executable` (ensuring the same Python/venv is used).

### 3.1 FastAPI Application (main.py)

- Built with **FastAPI** served by **Uvicorn** (single-threaded async event loop).
- On startup (`@app.on_event("startup")`), spawns the Voice Agent subprocess via `subprocess.Popen([sys.executable, "agent.py", "dev"], cwd=NavVision-Voice-Agent/)`.
- On shutdown, terminates the agent subprocess.
- Exposes three endpoints: `/token`, `/caption`, `/ws`.
- At module level (import time), loads YOLO and the Depth Estimator — this happens once and both objects are shared across all requests.

### 3.2 YOLO Object Detection

**Model file:** `backend/best.pt`  
**Library:** `ultralytics` (YOLOv8/v11)  
**Classes:** 103 custom classes including class `"door"` (critical for wayfinding)  
**Confidence threshold:** `MIN_CONFIDENCE = 0.3`  
**Input resolution:** `imgsz=640`

The YOLO model is loaded once at startup:
```python
yolo = YOLO("best.pt")
```

During each WebSocket frame, YOLO inference is offloaded to a thread pool via `asyncio.get_event_loop().run_in_executor(None, lambda: yolo(...))` so it never blocks the async event loop (which would also block `/caption` requests).

**Detection filtering:**
- Bounding boxes smaller than 20×20 pixels are discarded as noise.
- Only objects within `WARN_THRESHOLD = 3.0m` are included in alerts, **except doors** which are tracked at any distance for wayfinding.

### 3.3 Depth Estimation

**File:** `backend/depth_estimator.py`  
**Model:** `depth-anything/Depth-Anything-V2-Small-hf` (HuggingFace)  
**Library:** `transformers.pipeline("depth-estimation", ...)`

**Key design — single full-frame inference:**

The model is called **exactly once per frame** regardless of how many objects YOLO detects:

```
Frame → estimate_depth_map(pil_frame) → depth_map (HxW float32 array)
                                              ↓
For each YOLO box: distance_for_box(depth_map, box_coords)  ← pure numpy, no model inference
```

**`DepthEstimator` class:**

| Method | Description |
|---|---|
| `estimate_depth_map(pil_image)` | Resizes frame to 384×384, runs model once, returns full-frame depth map as `np.ndarray` |
| `distance_for_box(depth_map, frame_w, frame_h, x1, y1, x2, y2, d_min, d_max)` | Maps YOLO box pixel coords into depth map coords; slices the bottom-centre 50% × 60% ROI; takes the 20th percentile; normalises against full-frame min/max; returns distance in metres clipped to [0.3, 10.0] |

**Distance formula:**
```
normalised = (raw_depth - d_min) / (d_max - d_min)
distance_m = DEPTH_SCALE * (1.0 - normalised)   # DEPTH_SCALE = 2
```
Higher raw depth value = farther away (depth-anything outputs inverse depth). `DEPTH_SCALE` is a calibration constant — adjust by placing an object at a known distance and tuning until the reading matches.

### 3.4 Navigation Pipeline (/ws WebSocket)

**Endpoint:** `ws://server:8000/ws`

**Per-frame processing pipeline:**

```
1. Receive JSON:  { "frame": "<base64 NV21>", "width": W, "height": H }
2. Decode base64 → NV21 bytes → numpy array
3. Reshape to (H*3//2, W) → cv2.cvtColor(YUV2BGR_NV21) → BGR frame
4. Rotate 90° clockwise (camera sensor is landscape)
5. [thread pool] YOLO inference → detections array
6. [thread pool] Depth estimation → full-frame depth map (once)
7. Compute d_min, d_max from depth map
8. For each detection:
   a. Clamp box to frame bounds, skip if < 20×20 px
   b. distance_for_box() → distance in metres
   c. Direction: center_x < 40% → "left", > 60% → "right", else "straight"
   d. Level: distance < 1.2m → "danger", < 3.0m → "warning", else "safe"
   e. Include if danger/warning OR is_door (any distance)
9. Priority sort: door-arrival (≤1m) > danger > door-guidance > warning
10. Build natural-language text server-side
11. Send JSON alert to Flutter
```

**Alert JSON sent to Flutter:**
```json
{
  "label": "person",
  "distance": 1.4,
  "level": "warning",
  "direction": "left",
  "is_door": false,
  "conf": 0.82,
  "text": "Person 1.4 metres on your left."
}
```
or `{ "clear": true }` when no objects of concern are detected.

**Thresholds:**

| Constant | Value | Meaning |
|---|---|---|
| `DANGER_THRESHOLD` | 1.2 m | Urgent — "Warning! X ahead" |
| `WARN_THRESHOLD` | 3.0 m | Informational — "X Y metres ahead" |
| `MIN_CONFIDENCE` | 0.3 | Ignore YOLO detections below this score |

**Door-seeking mode:**  
Doors (`label == "door"`) are always included in candidates regardless of distance. A door at 8 metres generates `"Door detected 8.0 metres straight ahead. Head forward."` A door at ≤1 metre generates `"You've reached the door!"`

**Text phrasing logic:**

```python
# Door arrival
if is_door and distance <= 1.0:
    "You've reached the door!"

# Door almost there
elif is_door and distance <= DANGER_THRESHOLD:
    "Door {dist}m {dir_phrase}. You're almost there."

# Door guidance
elif is_door:
    "Door detected {dist}m {dir_phrase}. Head {nav_cmd}."

# Danger obstacle
elif level == "danger":
    "Warning! {label} {dist}m {dir_phrase}."

# Warning obstacle
else:
    "{Label} {dist}m {dir_phrase}."
```

**Frame format — NV21 (YUV 4:2:0):**  
Flutter's `ImageFormatGroup.yuv420` produces YUV frames. These are repackaged client-side into NV21 (interleaved VU chroma plane) and base64-encoded before transmission. The server decodes with `cv2.COLOR_YUV2BGR_NV21`.

**Frame rate control:**  
The Flutter client enforces a minimum interval between frames (`_frameIntervalMs = 1200 ms`) and uses a `waitingForResponse` flag so only one frame is in-flight at a time — preventing server queue buildup.

### 3.5 Image Captioning Proxy (/caption)

**Endpoint:** `POST /caption`

Acts as a secure proxy to the Groq vision API. The Groq API key is **never sent to the Flutter app** — it stays in the server `.env` file.

**Request body:**
```json
{
  "image_base64": "<base64 JPEG>",
  "prompt": "Describe the surroundings...",
  "max_tokens": 70
}
```

**Response:**
```json
{ "caption": "A hallway with a door at the far end..." }
```

**Model used:** `meta-llama/llama-4-scout-17b-16e-instruct` (Groq cloud)  
**Timeout:** 15 seconds (httpx async client)  
**Used by:** Scene Description module and OCR module

### 3.6 LiveKit Token Endpoint (/token)

**Endpoint:** `GET /token?user_id=flutter_user`

Generates a short-lived JWT that the Flutter app uses to authenticate with the LiveKit cloud room. Uses `LIVEKIT_API_KEY` and `LIVEKIT_API_SECRET` from the `.env` file.

```python
token = AccessToken(api_key, api_secret)
    .with_identity(user_id)
    .with_grants(VideoGrants(room_join=True, room="navvision"))
    .to_jwt()
```

---

## 4. Voice Agent — Python (NavVision-Voice-Agent/)

**Entry point:** `NavVision-Voice-Agent/agent.py`  
**Framework:** LiveKit Agents SDK 1.6.x  
**Started by:** `main.py` startup hook as a subprocess

### 4.1 Agent Architecture

The agent is a `livekit.agents.Agent` subclass (`NavVisionAgent`) running inside an `AgentSession`. The session wires together four components:

```
AgentSession
├── VAD  (Silero) — detects when user starts/stops speaking
├── STT  (Groq Whisper) — transcribes user speech to text
├── LLM  (Groq Llama 3.3 70B or Ollama) — generates free-form replies
└── TTS  (Edge-TTS via EdgeTTSPlugin) — converts text to speech audio
```

The agent uses a **custom `on_enter` hook** to register a `user_input_transcribed` event listener and deliver the first greeting. Most user responses are handled directly in `_on_user_transcribed` (the agent's own state machine) without going through the LLM — the LLM is only called as a fallback for unrecognised HOME-state questions.

### 4.2 State Machine

```
              ┌─────────┐
  app launch  │  HOME   │◄──── go_home command / module_closed
              └────┬────┘
         voice/tap │
       ┌───────────┼──────────────────┐
       ▼           ▼                  ▼
 ┌──────────┐ ┌──────────┐     ┌──────────────┐
 │NAVIGATION│ │SCENE_DESC│     │     OCR      │
 └──────────┘ └──────────┘     └──────────────┘
       │           │                  │
       └───────────┴──────────────────┘
                   │  stop word heard
                   ▼
           ┌───────────────┐
           │CONFIRMING_EXIT│
           └───────┬───────┘
               yes │ no
            ┌──────┴──────┐
            ▼             ▼
          HOME      resume previous
```

**`VOICE_CMD`** is a sub-state of HOME where the agent listens for a module-launch command or Maps destination. It does not push a separate screen.

**State transitions:**

| Trigger | Transition |
|---|---|
| Say "navigation" / tap top-right button | HOME → NAVIGATION |
| Say "scene description" / tap bottom-left button | HOME → SCENE_DESC |
| Say "read text" / tap top-left button | HOME → OCR |
| Say "voice command" | HOME → VOICE_CMD |
| Say stop word in any active module | current → CONFIRMING_EXIT |
| Say "yes" in CONFIRMING_EXIT | CONFIRMING_EXIT → HOME |
| Say "no" in CONFIRMING_EXIT | CONFIRMING_EXIT → previous state |
| Flutter back button / `module_closed` event | any → HOME (silent resync) |

### 4.3 STT — Speech-to-Text

**Model:** `whisper-large-v3-turbo`  
**Provider:** Groq cloud (`https://api.groq.com/openai/v1`)  
**Library:** `livekit-plugins-openai` (OpenAI-compatible endpoint)  
**Language:** English (`language="en"`)

The VAD detects speech onset/offset, then the audio segment is sent to Groq's Whisper endpoint for transcription. The resulting transcript fires the `user_input_transcribed` event which is handled by `_on_user_transcribed`.

### 4.4 LLM — Language Model

**Default:** Groq cloud, model `llama-3.3-70b-versatile`  
**Alternative:** Ollama (local), model configurable via `OLLAMA_MODEL` env var  
**Library:** `livekit-plugins-openai` (OpenAI-compatible endpoint)

The LLM is constrained by a system prompt that restricts it to only discuss NavVision's four features. It is called:
1. Directly via `session.generate_reply()` when the user asks a general question in HOME state.
2. As a one-shot query (`_ask_llm()`) to extract a destination name from the user's Maps request.

**Switching providers:**  
Set `LLM_PROVIDER=ollama` in `.env` to route LLM calls to a local Ollama server. STT always uses Groq Whisper regardless of this setting.

### 4.5 TTS — Text-to-Speech (EdgeTTS Plugin)

**File:** `NavVision-Voice-Agent/plugins/edge_tts_plugin.py`  
**Service:** Microsoft Edge-TTS (free, no API key required, internet required)  
**Default voice:** `en-US-AriaNeural` (configurable via `TTS_VOICE` env var)  
**Audio format pipeline:**

```
Edge-TTS service
    → MP3 audio bytes (streamed)
    → miniaudio.decode() → S16LE PCM at 24 kHz mono
    → AudioEmitter.push(pcm_bytes)
    → LiveKit room audio track → phone speaker
```

**Class hierarchy:**
- `EdgeTTSPlugin(tts.TTS)` — registered with `AgentSession`
- `EdgeTTSStream(tts.ChunkedStream)` — one instance per `session.say()` call; runs `_run(output_emitter)` async

### 4.6 VAD — Voice Activity Detection

**Model:** Silero VAD (bundled with `livekit-plugins-silero`)  
**Note:** In livekit-agents ≥1.6, `AgentSession` bundles Silero VAD by default. The explicit `vad=silero.VAD.load()` argument is passed for compatibility.

Silero VAD is a lightweight neural network (~1 MB) that runs locally to detect speech onset and offset with ~100 ms latency, eliminating the need to send silence to the STT endpoint.

### 4.7 Data Channel Protocol (Flutter ↔ Agent)

Commands are exchanged as JSON over the LiveKit room's reliable data channel. Both sides publish and listen.

**Flutter → Agent (events):**

| `event` field | Additional fields | Meaning |
|---|---|---|
| `module_start` | `module` | Flutter opened a module screen |
| `module_closed` | — | Flutter back button — resync agent state to HOME |
| `navigation_text` | `text` | Pass navigation alert text for the agent to speak |
| `scene_description` | `text` | Scene caption result — agent speaks it |
| `ocr_text` | `text` | OCR result — agent speaks it |
| `gps_location` | `lat`, `lng` | Device GPS for Maps navigation |
| `module_error` | `reason` | Unrecoverable error in a module |

**Agent → Flutter (`agent_command` events):**

| `command` field | Additional fields | Meaning |
|---|---|---|
| `go_home` | — | Pop all routes, return to HomeScreen |
| `launch_module` | `module` | Push a module screen (`navigation`/`scene`/`ocr`) |
| `capture_scene` | — | Trigger camera capture in CameraReaderScreen |
| `capture_ocr` | — | Trigger camera capture in TextPage |
| `request_gps` | — | Flutter should respond with `gps_location` |
| `maps_route` | `destination`, `steps` | Display route on map |

### 4.8 Navigation Narration Loop

When the NAVIGATION state is active, a background asyncio task (`_nav_speak_loop`) drains the navigation text queue with debouncing:

```
while state == NAVIGATION:
    sleep 0.3s
    if urgent warning in queue (age < 2s):
        speak immediately (allow_interruptions=True)
        continue
    if queue non-empty AND elapsed >= NAV_DEBOUNCE_SECS (1.0s):
        speak most recent item (allow_interruptions=True)
```

**Urgency detection:** Text containing any of `{"warning", "careful", "danger", "obstacle", "alert", "watch out", "stop"}` is treated as urgent.  
**Debounce purpose:** Rapid-fire obstacle alerts (arriving every 1.2s from the phone) are coalesced — only the most recent direction text is spoken after the debounce window, preventing the agent from speaking stale alerts.

### 4.9 Google Maps Integration

**File:** `NavVision-Voice-Agent/maps_helper.py`  
**API:** Google Maps Directions API + Geocoding API  
**Requires:** `GOOGLE_MAPS_API_KEY` in `.env` (optional — gracefully degrades)

**Flow:**
1. User says "take me to [place]" in VOICE_CMD or HOME state.
2. LLM extracts destination name from the utterance.
3. Agent requests GPS from Flutter (`request_gps` command).
4. Flutter responds with `gps_location`.
5. `MapsHelper.get_walking_directions(origin, destination)` calls the Directions API.
6. Steps are returned as plain English strings (HTML tags stripped).
7. Agent speaks the first few steps and pushes the navigation screen.

### 4.10 Configuration (config.py)

```python
NAV_DEBOUNCE_SECS    = 1.0    # seconds between navigation narration utterances

STOP_WORDS = {
    "stop", "cancel", "end", "quit", "exit", "halt", "pause", "close",
    "back", "home", "return", "never mind", "nevermind", "abort",
}
```

Stop-word matching uses **phrase containment** (not word-set intersection), allowing multi-word phrases like `"never mind"` to match correctly:
```python
@staticmethod
def _has_stop_word(text: str) -> bool:
    return any(phrase in text for phrase in config.STOP_WORDS)
```

---

## 5. Flutter App

**Language:** Dart  
**Framework:** Flutter  
**Minimum SDK:** Dart ^3.9.2

### 5.1 App Entry Point

`lib/main.dart` — Calls `WidgetsFlutterBinding.ensureInitialized()` and runs `NavVision` → `MaterialApp` with `HomeScreen` as the root route.

### 5.2 HomeScreen

`lib/home.dart` — `StatefulWidget` with `TickerProviderStateMixin` for animations.

**Responsibilities:**
- Owns the single `VoiceAgentService` instance for the entire session lifetime.
- Connects to the LiveKit room on `initState()` via `_connect()`.
- Owns `GlobalKey<CameraReaderScreenState>` and `GlobalKey<TextPageState>` so agent `capture_scene` / `capture_ocr` commands can reach into pushed screens.
- Pushes module screens via `_pushModule()` which registers a `.then()` callback to call `sendModuleClosed()` on any pop (back button, system back, or agent-initiated).

**Corner buttons (tap shortcuts):**

| Position | Module | Icon |
|---|---|---|
| Top-left | OCR / Text Reading | `Icons.text_fields` |
| Top-right | Navigation | `Icons.navigation` |
| Bottom-left | Scene Description | `Icons.visibility` |

**Center:** Animated microphone button. Tap to mute/unmute. Shows wave rings when AI is speaking; pulse animation when mic is active. Displays the app logo (`lib/assets/nav-logo.png`) above the mic button.

**Status line:** Displays connection state (`"Connecting..." / "Listening..." / "Muted"`).

### 5.3 Navigation Module (SpeechPage)

`lib/navigation.dart`

**Camera:** Uses `ImageFormatGroup.yuv420` at `ResolutionPreset.medium` with the first available back camera.

**Frame streaming pipeline:**
```
CameraImage (YUV420) → _convertToNV21() [isolate] → base64 → WebSocketService.sendFrame()
```

- Runs in a `compute()` isolate to avoid blocking the UI thread.
- Y plane: copied row-by-row respecting `bytesPerRow` stride.
- UV plane: interleaved as VU (NV21 format: V byte then U byte per pair).
- Interval: `_frameIntervalMs = 1200 ms` — no new frame sent until previous response received.
- Auto-starts on screen open (no manual tap needed).

**Alert display:** Colour-coded banner at bottom of camera preview:
- Blue — door detected
- Red — danger (< 1.2m)
- Orange — warning (1.2–3.0m)

Shows label, direction, and distance. Auto-dismisses after 3 seconds.

**Voice narration:** Alert `text` field from the WebSocket response is sent to `voiceAgent?.sendNavigationText(text)` — the LiveKit agent speaks it through the phone speaker.

### 5.4 Scene Description Module (CameraReaderScreen)

`lib/camerareader.dart`

- Opens back camera at `ResolutionPreset.low`.
- `captureForAgent()` (called via `GlobalKey` from `HomeScreen`) or manual button tap: takes a picture → compresses to 224×224 JPEG at quality 40 → POSTs to `/caption` endpoint.
- **Prompt used:** `"Describe the surroundings for a blind person in exactly one sentence, 15 to 25 words. Mention only what matters most: nearby obstacles, people, or the general layout. Skip colors, lighting, and minor background details."`
- `max_tokens: 70` — intentionally short for quick delivery.
- Caption displayed in UI overlay and sent to voice agent via `sendSceneDescription()` — agent speaks it.
- No local TTS — all speech goes through the LiveKit agent to avoid double-voice.

### 5.5 OCR / Text Reading Module (TextPage)

`lib/texttospeech.dart`

- Opens back camera at `ResolutionPreset.medium`.
- Supports two capture modes:
  1. **Camera capture** (`captureForAgent()` / shutter button): takes picture with `CameraController.takePicture()`.
  2. **Gallery picker** (top-right icon): uses `ImagePicker` to pick from the photo library.
- Both modes compress to 224×224 JPEG quality 40, then POST to `/caption`.
- **OCR prompt:** `"You are an OCR engine. Extract every word of text visible in this image exactly as written. Return only the text, nothing else."`
- Result sent to agent via `sendOcrText()`.
- "Repeat" button (volume icon): re-sends the last extracted text to the agent without recapturing.
- No local TTS — agent speaks all text.

**OCR activation flow (agent-driven):**  
Agent asks "Aim your camera at the text, then say yes and I'll capture it. Shall I go ahead?" → user says yes → agent sends `capture_ocr` command → `captureForAgent()` fires → result sent back via `ocr_text` event → agent reads it aloud.

### 5.6 VoiceAgentService

`lib/services/voice_agent_service.dart`

The single long-lived service that manages the LiveKit room connection. Created once in `HomeScreen.initState()` and disposed in `HomeScreen.dispose()`.

**Connection:** `Room.connect(livekitUrl, token)` — token fetched from `/token` endpoint before connecting.

**Microphone:** Enabled by default on connect (`setMicrophoneEnabled(true)`). Isolated in a separate try/catch so a mic permission error doesn't fail the whole session.

**Outbound events (Flutter → Agent):**

| Method | Event sent | Reliability |
|---|---|---|
| `sendModuleStart(module)` | `module_start` | reliable |
| `sendModuleClosed()` | `module_closed` | reliable |
| `sendNavigationText(text)` | `navigation_text` | unreliable (best-effort) |
| `sendSceneDescription(text)` | `scene_description` | reliable |
| `sendOcrText(text)` | `ocr_text` | reliable |
| `sendGpsLocation(lat, lng)` | `gps_location` | reliable |
| `sendModuleError(reason)` | `module_error` | reliable |

**Inbound commands (Agent → Flutter):** Handled in `_handleAgentCommand()` which dispatches to registered callbacks (`onGoHome`, `onLaunchModule`, `onCaptureScene`, `onCaptureOcr`, `onRequestGps`, `onMapsRoute`, `onStartMapsNavigation`).

### 5.7 WebSocketService

`lib/services/websocket_service.dart`

Manages the navigation-only WebSocket connection (`ws://server:8000/ws`).

- Auto-reconnects every 3 seconds on disconnect/error.
- `waitingForResponse` flag: prevents sending a new frame before the server responds to the previous one.
- 2-second safety timeout resets `waitingForResponse` if a response is never received (e.g., server crash).
- Parses JSON response; calls `onAlert(data)` for normal alert payloads. A `{"clear": true}` response resets the alert UI without calling `onAlert`.

### 5.8 GemmaService (Caption Proxy Client)

`lib/services/gemma_service.dart`

HTTP client that POSTs to the backend `/caption` endpoint. Named `GemmaService` for historical reasons — no Gemma model is actually used; the backend calls Groq.

```dart
GemmaService({this.baseUrl = 'http://192.168.18.59:8000'})
```

- `generateCaption(imageBytes, {prompt, maxTokens})` — base64-encodes the JPEG and POSTs to `/caption`.
- 20-second HTTP timeout.
- Used by both Scene Description and OCR modules.

---

## 6. Communication Flows

### 6.1 Session Startup Flow

```
User opens app
    → HomeScreen.initState()
    → VoiceAgentService.connectSession()
        → GET /token  (HTTP)
        → Room.connect(livekitUrl, token)  (WebRTC)
        → setMicrophoneEnabled(true)
    → Agent receives participant-joined event
    → Agent.on_enter() fires
        → session.say(FIRST_GREETING)  [TTS → phone speaker]
        → User hears greeting
```

### 6.2 Navigation Flow

```
User says "navigation" (or taps top-right)
    → _on_user_transcribed → _activate_module("navigation")
        → session.say("Navigation mode on...")
        → _send_cmd("launch_module", module="navigation")
    → Flutter receives launch_module
        → Navigator.push(SpeechPage)
        → SpeechPage._init() → WebSocket connects → camera starts
    Every 1.2s:
        Camera frame → NV21 → WebSocket → /ws
        YOLO + Depth → alert JSON
        Flutter receives alert → sendNavigationText(alert.text)
        Agent._nav_speak_loop() → session.say(text)
        User hears: "Person 1.4 metres on your left."
```

### 6.3 Scene Description Flow

```
User says "describe" (or taps bottom-left)
    → _activate_module("scene")
        → session.say("Scene description mode. Capturing a look...")
        → _send_cmd("capture_scene")
    → Flutter.onCaptureScene() → CameraReaderScreen.captureForAgent()
        → takePicture() → compress → POST /caption
        → Groq Llama-4-Scout → caption text
        → sendSceneDescription(caption)
    → Agent._speak_scene(caption)
        → session.say("Here is what I see. {caption}")
        → session.say("Shall I describe again?")
    User says "yes" → _handle_scene_response → _send_cmd("capture_scene") [repeat]
    User says "no"  → _go_home()
```

### 6.4 OCR Flow

```
User says "read text" (or taps top-left)
    → _activate_module("ocr")
        → session.say("Aim your camera... Shall I go ahead?")
    User says "yes"
    → _handle_ocr_response → session.say("Capturing now...")
        → _send_cmd("capture_ocr")
    → Flutter.onCaptureOcr() → TextPage.captureForAgent()
        → takePicture() → compress → POST /caption (OCR prompt)
        → Groq Llama-4-Scout → extracted text
        → sendOcrText(text)
    → Agent._speak_ocr(text)
        → session.say("I'm going to read the text. {text}")
        → session.say("Would you like me to read more?")
    User says "yes" → _handle_ocr_response → capture again
    User says "no"  → _go_home()
```

### 6.5 Stop / Exit Flow

```
User says "stop" / "never mind" / "close" / etc.
    → _on_user_transcribed → _has_stop_word() → True
    → _ask_exit_confirmation()
        → _prev_state = current_state
        → state = CONFIRMING_EXIT
        → session.say("Shall I end this and take you back home?")
    User says "yes"
        → _go_home()
            → state = HOME
            → _send_cmd("go_home")
            → Flutter: Navigator.popUntil(isFirst)
            → session.say("Alright, taking you home.")
            → session.say(RETURN_HOME_GREETING)
    User says "no"
        → state = prev_state (resumes previous module)
        → session.say("Got it, resuming.")
        → if NAVIGATION: restarts _nav_speak_loop
```

### 6.6 Module Back-Button Flow

```
User taps back button / system back on any module screen
    → Navigator.pop()
    → HomeScreen._pushModule.then() fires
        → VoiceAgentService.sendModuleClosed()
    → Agent receives module_closed event
        → if state != HOME/CONFIRMING_EXIT:
            cancel nav task, clear nav queue, state = HOME
            (no speech — user knows they left the module)
```

---

## 7. Models Used

| Model | Role | Where runs | API / Library |
|---|---|---|---|
| Custom YOLO (`best.pt`) | Object detection — 103 classes | Local GPU/CPU | `ultralytics` |
| Depth-Anything-V2-Small | Monocular depth estimation | Local CPU | `transformers` (HuggingFace) |
| `meta-llama/llama-4-scout-17b-16e-instruct` | Scene description + OCR vision | Groq cloud | Groq API (HTTP proxy via `/caption`) |
| `whisper-large-v3-turbo` | Speech-to-text | Groq cloud | `livekit-plugins-openai` |
| `llama-3.3-70b-versatile` | Conversational LLM / intent extraction | Groq cloud (or Ollama local) | `livekit-plugins-openai` |
| Microsoft Edge-TTS (`en-US-AriaNeural`) | Text-to-speech | Microsoft cloud (free, no key) | `edge-tts` library |
| Silero VAD | Voice activity detection | Local CPU | `livekit-plugins-silero` (bundled) |

---

## 8. Environment Variables (.env)

**Location:** `backend/NavVision-Voice-Agent/.env`  
**Loaded by:** Both `main.py` (explicit path) and `agent.py` (`load_dotenv()` in cwd)

```env
# LiveKit cloud credentials
LIVEKIT_URL=wss://your-project.livekit.cloud
LIVEKIT_API_KEY=your_api_key
LIVEKIT_API_SECRET=your_api_secret

# Groq API key — used for STT (Whisper), LLM (Llama 3.3), and Vision (Llama 4 Scout)
GROQ_API_KEY=gsk_...

# STT endpoint (Groq's OpenAI-compatible URL)
STT_BASE_URL=https://api.groq.com/openai/v1

# LLM provider: "groq" for cloud, "ollama" for local
LLM_PROVIDER=groq
GROQ_LLM_MODEL=llama-3.3-70b-versatile

# Ollama settings (only when LLM_PROVIDER=ollama)
OLLAMA_BASE_URL=http://localhost:11434/v1
OLLAMA_MODEL=llama3.2:3b

# Edge-TTS voice
TTS_VOICE=en-US-AriaNeural

# Google Maps (optional — only needed for "take me to X" voice commands)
GOOGLE_MAPS_API_KEY=your_maps_key
```

**Security:** The `GROQ_API_KEY` is **never sent to the Flutter app**. `/caption` proxies requests server-side. The Flutter app only holds the short-lived LiveKit JWT and the backend's local IP address.

---

## 9. Dependencies

### 9.1 Python Backend

**`backend/requirements.txt`:**

| Package | Purpose |
|---|---|
| `fastapi` | HTTP + WebSocket server framework |
| `uvicorn` | ASGI server for FastAPI |
| `ultralytics` | YOLOv8/v11 object detection |
| `torch` + `torchvision` | PyTorch (required by YOLO and Depth-Anything) |
| `transformers` | HuggingFace `pipeline("depth-estimation", ...)` |
| `Pillow` | Image loading and resizing |
| `numpy` | Array operations for depth map processing |
| `opencv-python` | NV21 → BGR conversion, frame rotation |
| `httpx` | Async HTTP client for `/caption` → Groq proxy |
| `livekit-api` | LiveKit JWT token generation |
| `python-dotenv` | `.env` file loading |
| `livekit-agents[openai,silero]>=1.0,<2.0` | Agent framework + STT/LLM/VAD plugins |
| `edge-tts>=6.1.9` | Microsoft Edge TTS (free, no API key) |
| `miniaudio>=1.58` | MP3 → PCM decoder for Edge-TTS output |
| `aiohttp>=3.9.0` | Async HTTP for Google Maps API calls |
| `websockets` | WebSocket support (transitive) |

### 9.2 Flutter App

**`pubspec.yaml` key dependencies:**

| Package | Purpose |
|---|---|
| `livekit_client: ^2.8.0` | LiveKit WebRTC room (voice + data channel) |
| `camera: ^0.11.2` | Camera access and YUV frame streaming |
| `flutter_image_compress: ^2.0.0` | JPEG compression before `/caption` POST |
| `google_mlkit_text_recognition` | (present but unused — OCR now via Groq `/caption`) |
| `permission_handler: ^11.3.1` | Camera and microphone permission requests |
| `image_picker: ^1.2.0` | Gallery image selection in OCR module |
| `web_socket_channel: ^2.4.0` | WebSocket client for navigation `/ws` |
| `http` | HTTP client for token fetch and `/caption` |
| `flutter_tts: ^4.2.3` | (present but unused — all TTS via LiveKit agent) |
| `speech_to_text: ^7.3.0` | (present but unused — STT via LiveKit agent) |
| `tflite_flutter: ^0.12.1` | (present but unused — inference now server-side) |

**Dev dependencies:**

| Package | Purpose |
|---|---|
| `flutter_launcher_icons: ^0.14.1` | Generates Android/iOS launcher icons from `nav-logo.png` |

**Launcher icon config in `pubspec.yaml`:**
```yaml
flutter_launcher_icons:
  android: true
  ios: true
  image_path: "lib/assets/nav-logo.png"
  adaptive_icon_background: "#020618"
  adaptive_icon_foreground: "lib/assets/nav-logo.png"
```

---

## 10. Permissions

### Android (`android/app/src/main/AndroidManifest.xml`)

```xml
<uses-permission android:name="android.permission.CAMERA" />
```

Additional permissions required at runtime (requested by libraries):
- `RECORD_AUDIO` — LiveKit microphone
- `INTERNET` — implicit

### iOS (`ios/Runner/Info.plist`)

```xml
<key>NSCameraUsageDescription</key>
<string>Camera access is required to describe scenes and capture images.</string>
```

Also required:
- `NSMicrophoneUsageDescription` — LiveKit microphone

---

## 11. Project File Structure

```
navvision/
├── lib/
│   ├── main.dart                          # App entry point
│   ├── home.dart                          # Root screen — mic UI, module routing
│   ├── navigation.dart                    # Navigation module — camera + WS + alerts
│   ├── camerareader.dart                  # Scene description — camera + caption
│   ├── texttospeech.dart                  # OCR module — camera + Groq text extraction
│   ├── assets/
│   │   └── nav-logo.png                   # App logo (UI + launcher icon)
│   └── services/
│       ├── voice_agent_service.dart        # LiveKit room + data channel
│       ├── websocket_service.dart          # Navigation WebSocket (/ws client)
│       └── gemma_service.dart             # /caption HTTP proxy client
│
├── backend/
│   ├── main.py                            # FastAPI: /token, /caption, /ws
│   ├── depth_estimator.py                 # Depth-Anything-V2-Small wrapper
│   ├── best.pt                            # Custom YOLO weights (103 classes)
│   ├── requirements.txt                   # Python dependencies
│   ├── venv/                              # Python virtual environment
│   └── NavVision-Voice-Agent/
│       ├── agent.py                       # LiveKit voice agent (state machine)
│       ├── config.py                      # Debounce timings + stop words
│       ├── maps_helper.py                 # Google Maps Directions API wrapper
│       ├── .env                           # API keys (never committed to git)
│       ├── .env.example                   # Template for .env
│       ├── requirements.txt               # Voice agent Python deps
│       ├── setup_venv.sh                  # Venv setup script (Mac/Linux)
│       ├── setup_venv.bat                 # Venv setup script (Windows)
│       └── plugins/
│           ├── __init__.py
│           └── edge_tts_plugin.py         # Custom LiveKit TTS plugin
│
├── android/                               # Android platform code
├── ios/                                   # iOS platform code
├── pubspec.yaml                           # Flutter package manifest
└── README.md                              # This file
```

---

## 12. Running the Project

### Python Backend

```bash
# 1. Create and activate virtual environment
cd backend
python -m venv venv
source venv/bin/activate          # Mac/Linux
# venv\Scripts\activate           # Windows

# 2. Install Python dependencies
pip install -r requirements.txt
pip install -r NavVision-Voice-Agent/requirements.txt

# 3. Configure environment variables
cp NavVision-Voice-Agent/.env.example NavVision-Voice-Agent/.env
# Edit .env — fill in LIVEKIT_URL, LIVEKIT_API_KEY, LIVEKIT_API_SECRET, GROQ_API_KEY

# 4. Start the server (must run from backend/ with venv active)
python main.py
```

The server will:
1. Load YOLO (`best.pt`) — may take ~10–30 seconds first run
2. Load Depth-Anything-V2-Small (downloads from HuggingFace on first run, ~100 MB)
3. Start FastAPI on `0.0.0.0:8000`
4. Automatically spawn the Voice Agent subprocess

### Flutter App

```bash
# 1. Install Flutter dependencies
flutter pub get

# 2. Update the server IP address in three files to match your machine:
#    lib/home.dart                        → backendUrl
#    lib/services/websocket_service.dart  → serverUrl
#    lib/services/gemma_service.dart      → baseUrl default

# 3. (Optional) Regenerate launcher icons after logo changes
dart run flutter_launcher_icons

# 4. Run on a connected physical device
flutter run
```

---

## 13. Network Configuration

NavVision requires the phone and server to be on the **same local Wi-Fi network**. The server's local IP must be set in three places in the Flutter codebase:

| File | Variable | Default value |
|---|---|---|
| `lib/home.dart` | `backendUrl` | `http://192.168.18.59:8000` |
| `lib/services/websocket_service.dart` | `serverUrl` | `ws://192.168.18.59:8000/ws` |
| `lib/services/gemma_service.dart` | `baseUrl` constructor default | `http://192.168.18.59:8000` |

**Finding your server IP:**
```bash
# Mac / Linux
ifconfig | grep "inet " | grep -v 127.0.0.1

# Windows
ipconfig | findstr /i "IPv4"
```

Replace `192.168.18.59` in all three files with your machine's current local IP, then run `flutter run` to rebuild.

The LiveKit cloud URL (`wss://navvision-7cc6ji3o.livekit.cloud`) is set in `lib/home.dart` and does not need changing unless you create a different LiveKit project.

---

## 14. Security Notes

- **GROQ_API_KEY** is stored only in `backend/NavVision-Voice-Agent/.env`. It is never included in the Flutter app binary, never sent to the phone over the network, and never logged to stdout.
- The `/caption` endpoint is a server-side proxy — the phone sends base64 image data but the Groq API call is made server-side only.
- The LiveKit JWT (`/token` response) is short-lived and grants access only to the `"navvision"` room.
- `LIVEKIT_API_KEY` and `LIVEKIT_API_SECRET` must stay server-side only (same `.env` file — never in Flutter).
- The `.env` file must never be committed to version control. Add it to `.gitignore` if not already excluded.
