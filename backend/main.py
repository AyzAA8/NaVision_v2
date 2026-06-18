import asyncio
import base64
import json
import time
import os
import sys
import subprocess
from io import BytesIO

import cv2
import httpx
import numpy as np
import uvicorn
from fastapi import FastAPI, HTTPException, WebSocket, WebSocketDisconnect
from pydantic import BaseModel
from PIL import Image
from ultralytics import YOLO
from livekit import api

from depth_estimator import DepthEstimator
from dotenv import load_dotenv

from dotenv import load_dotenv
import os

backend_dir = os.path.dirname(os.path.abspath(__file__))

load_dotenv(
    os.path.join(
        backend_dir,
        "NavVision-Voice-Agent",
        ".env"
    )
)

app = FastAPI()

agent_process = None

@app.on_event("startup")
def start_agent():
    global agent_process
    print("Starting voice agent as a background process...")
    backend_dir = os.path.dirname(os.path.abspath(__file__))
    agent_dir = os.path.join(backend_dir, "NavVision-Voice-Agent")

    # Run the agent in the NavVision-Voice-Agent directory so it finds its modules
    # but it will still find the .env file in the backend directory automatically.
    agent_process = subprocess.Popen(
        [sys.executable, "agent.py", "dev"],
        cwd=agent_dir
    )

@app.on_event("shutdown")
def stop_agent():
    global agent_process
    if agent_process:
        print("Terminating voice agent process...")
        agent_process.terminate()
        agent_process.wait()

# ── Token Endpoint for LiveKit ─────────────────────────────────────────────────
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

# ── Image captioning proxy (keeps GROQ_API_KEY server-side only) ───────────────
GROQ_VISION_URL = "https://api.groq.com/openai/v1/chat/completions"
GROQ_VISION_MODEL = "meta-llama/llama-4-scout-17b-16e-instruct"


class CaptionRequest(BaseModel):
    image_base64: str
    prompt: str = (
        "Describe this image in one or two short sentences only. "
        "Be direct and concise."
    )
    max_tokens: int = 200


@app.post("/caption")
async def caption_image(req: CaptionRequest):
    groq_api_key = os.getenv("GROQ_API_KEY", "")
    if not groq_api_key:
        raise HTTPException(status_code=500, detail="GROQ_API_KEY not configured on server")

    payload = {
        "model": GROQ_VISION_MODEL,
        "messages": [
            {
                "role": "user",
                "content": [
                    {
                        "type": "image_url",
                        "image_url": {"url": f"data:image/jpeg;base64,{req.image_base64}"},
                    },
                    {"type": "text", "text": req.prompt},
                ],
            }
        ],
        "max_tokens": req.max_tokens,
        "temperature": 0.3,
    }

    async with httpx.AsyncClient(timeout=15.0) as client:
        response = await client.post(
            GROQ_VISION_URL,
            headers={
                "Content-Type": "application/json",
                "Authorization": f"Bearer {groq_api_key}",
            },
            json=payload,
        )

    if response.status_code != 200:
        raise HTTPException(
            status_code=502, detail=f"Groq error [{response.status_code}]: {response.text}"
        )

    data = response.json()
    caption = data["choices"][0]["message"]["content"].strip()
    return {"caption": caption}

# ── Load models once at startup ────────────────────────────────────────────────
print("Loading YOLO model...")
yolo = YOLO("best.pt")
print("YOLO ready.")

depth_estimator = DepthEstimator()

# Save one frame for debugging (first frame only)
SAVED_FRAME    = False
SAVED_RAW      = False
SAVED_YOLO_PLOT = False

# ── Thresholds ─────────────────────────────────────────────────────────────────
DANGER_THRESHOLD = 1.2   # metres — "Warning! X ahead" (urgent)
WARN_THRESHOLD   = 3.0   # metres — "X ahead, Y metres" (general)
MIN_CONFIDENCE   = 0.3


@app.websocket("/ws")
async def websocket_endpoint(websocket: WebSocket):
    await websocket.accept()
    print("Phone connected.")
    loop = asyncio.get_event_loop()

    try:
        while True:
            raw  = await websocket.receive_text()
            data = json.loads(raw)

            frame_b64 = data.get("frame", "")
            if not frame_b64:
                continue

            width  = data.get("width",  640)
            height = data.get("height", 480)

            frame_bytes = base64.b64decode(frame_b64)
            np_arr      = np.frombuffer(frame_bytes, np.uint8)

            expected_len = width * height * 3 // 2
            if np_arr.size != expected_len:
                print(f"NV21 size mismatch: got={np_arr.size}, expected={expected_len}")

            yuv       = np_arr.reshape((height * 3 // 2, width))
            frame_bgr = cv2.cvtColor(yuv, cv2.COLOR_YUV2BGR_NV21)
            frame_bgr = cv2.rotate(frame_bgr, cv2.ROTATE_90_CLOCKWISE)
            if frame_bgr is None:
                continue

            global SAVED_FRAME, SAVED_RAW
            if not SAVED_FRAME:
                cv2.imwrite("debug_frame.jpg", frame_bgr)
                SAVED_FRAME = True
            if not SAVED_RAW:
                with open("debug_frame_nv21.raw", "wb") as f:
                    f.write(frame_bytes)
                SAVED_RAW = True

            frame_h, frame_w = frame_bgr.shape[:2]

            # ── YOLO — offloaded so it never blocks the event loop ─────────
            t0 = time.perf_counter()
            results_list = await loop.run_in_executor(
                None,
                lambda: yolo(frame_bgr, conf=MIN_CONFIDENCE, imgsz=640, verbose=False),
            )
            results = results_list[0]
            print(f"YOLO: {(time.perf_counter()-t0)*1000:.0f} ms")

            boxes      = results.boxes
            detections = None
            if boxes is not None and hasattr(boxes, "data") and boxes.data is not None:
                try:
                    detections = boxes.data.cpu().numpy()
                except Exception:
                    detections = None

            global SAVED_YOLO_PLOT
            if not SAVED_YOLO_PLOT and detections is not None and len(detections):
                try:
                    cv2.imwrite("debug_yolo_plot.jpg", results.plot())
                    SAVED_YOLO_PLOT = True
                except Exception:
                    pass

            if detections is None or len(detections) == 0:
                await websocket.send_text(json.dumps({"clear": True}))
                continue

            # ── Depth — ONE inference for the whole frame ──────────────────
            frame_rgb = cv2.cvtColor(frame_bgr, cv2.COLOR_BGR2RGB)
            pil_frame = Image.fromarray(frame_rgb)

            t1 = time.perf_counter()
            depth_map = await loop.run_in_executor(
                None, depth_estimator.estimate_depth_map, pil_frame
            )
            print(f"Depth: {(time.perf_counter()-t1)*1000:.0f} ms")

            if depth_map is None:
                await websocket.send_text(json.dumps({"clear": True}))
                continue

            d_min = float(depth_map.min())
            d_max = float(depth_map.max())

            # ── Per-detection: distance + direction (pure numpy, fast) ─────
            candidates = []
            for det in detections:
                try:
                    x1_f, y1_f, x2_f, y2_f, conf_f, cls_f = det
                except ValueError:
                    continue

                x1 = max(0, min(frame_w, int(x1_f)))
                y1 = max(0, min(frame_h, int(y1_f)))
                x2 = max(0, min(frame_w, int(x2_f)))
                y2 = max(0, min(frame_h, int(y2_f)))

                if (x2 - x1) < 20 or (y2 - y1) < 20:
                    continue

                label   = yolo.names[int(cls_f)] if hasattr(yolo, "names") else str(int(cls_f))
                conf    = float(conf_f)
                is_door = label.lower() == "door"

                distance = depth_estimator.distance_for_box(
                    depth_map, frame_w, frame_h, x1, y1, x2, y2, d_min, d_max
                )

                center_x = (x1 + x2) / 2
                if center_x < frame_w * 0.4:
                    direction = "left"
                elif center_x > frame_w * 0.6:
                    direction = "right"
                else:
                    direction = "straight"

                if distance < DANGER_THRESHOLD:
                    level = "danger"
                elif distance < WARN_THRESHOLD:
                    level = "warning"
                else:
                    level = "safe"

                print(
                    f"  {label}: {distance}m {direction} ({level})"
                    f"{' [DOOR]' if is_door else ''}"
                )

                # Include danger/warning objects and doors at any range (wayfinding)
                if level in ("danger", "warning") or is_door:
                    candidates.append({
                        "label":     label,
                        "distance":  distance,
                        "level":     level,
                        "direction": direction,
                        "is_door":   is_door,
                        "conf":      round(conf, 2),
                    })

            if not candidates:
                await websocket.send_text(json.dumps({"clear": True}))
                continue

            # ── Priority: door-arrival > danger > door-guidance > warning ──
            def _priority(c):
                if c["is_door"] and c["distance"] <= 1.0:
                    return (0, c["distance"])   # door arrival
                if not c["is_door"] and c["level"] == "danger":
                    return (1, c["distance"])   # urgent obstacle
                if c["is_door"]:
                    return (2, c["distance"])   # door wayfinding
                return (3, c["distance"])       # general warning

            candidates.sort(key=_priority)
            best = candidates[0]

            # ── Natural-language text built server-side ────────────────────
            dist_str   = f"{best['distance']:.1f}"
            direction  = best["direction"]
            dir_phrase = "straight ahead" if direction == "straight" else f"on your {direction}"

            if best["is_door"]:
                if best["distance"] <= 1.0:
                    text = "You've reached the door!"
                elif best["distance"] <= DANGER_THRESHOLD:
                    text = f"Door {dist_str} metres {dir_phrase}. You're almost there."
                else:
                    nav_cmd = direction if direction != "straight" else "forward"
                    text = f"Door detected {dist_str} metres {dir_phrase}. Head {nav_cmd}."
            elif best["level"] == "danger":
                text = f"Warning! {best['label']} {dist_str} metres {dir_phrase}."
            else:
                text = f"{best['label'].capitalize()} {dist_str} metres {dir_phrase}."

            best["text"] = text
            print(f"Alert → {text}")

            await websocket.send_text(json.dumps(best))

    except WebSocketDisconnect:
        print("Phone disconnected.")
    except Exception as e:
        print(f"WebSocket error: {e}")


if __name__ == "__main__":
    uvicorn.run(app, host="0.0.0.0", port=8000, log_level="info")
