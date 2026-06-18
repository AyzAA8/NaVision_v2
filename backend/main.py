import asyncio
import base64
import json
import time
import os
import sys
import subprocess
from io import BytesIO

import cv2
import numpy as np
import uvicorn
from fastapi import FastAPI, WebSocket, WebSocketDisconnect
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

# ── Load models once at startup ────────────────────────────────────────────────
print("Loading YOLO model...")
yolo = YOLO("best.pt")   # use PyTorch model
print("YOLO ready.")

depth_estimator = DepthEstimator()

# Save one frame for debugging
SAVED_FRAME = False
SAVED_RAW = False
SAVED_BOXES = False
SAVED_YOLO_PLOT = False

# ── Thresholds ─────────────────────────────────────────────────────────────────
DANGER_THRESHOLD = 1.5   # metres — "Warning! X ahead"
WARN_THRESHOLD   = 1.2   # metres — "X ahead, Y metres"
MIN_CONFIDENCE   = 0.3   # ignore weak detections


@app.websocket("/ws")
async def websocket_endpoint(websocket: WebSocket):
    await websocket.accept()
    print("Phone connected.")

    try:
        while True:
            # Receive frame from Flutter
            raw = await websocket.receive_text()
            print("Request received.")
            data = json.loads(raw)

            # Decode NV21 frame sent from Flutter
            frame_b64 = data.get("frame", "")
            if not frame_b64:
                continue
            print("Frame received.")

            width = data.get("width", 640)
            height = data.get("height", 480)

            frame_bytes = base64.b64decode(frame_b64)
            np_arr = np.frombuffer(frame_bytes, np.uint8)

            expected_len = width * height * 3 // 2
            if np_arr.size != expected_len:
                print(
                    f"NV21 size mismatch: got={np_arr.size}, expected={expected_len} "
                    f"(w={width}, h={height})"
                )

            # Reshape and convert NV21 → BGR for OpenCV/YOLO
            yuv = np_arr.reshape((height * 3 // 2, width))
            frame_bgr = cv2.cvtColor(yuv, cv2.COLOR_YUV2BGR_NV21)

            # Rotate to correct orientation (camera sensor is landscape)
            frame_bgr = cv2.rotate(frame_bgr, cv2.ROTATE_90_CLOCKWISE)

            if frame_bgr is None:
                continue

            global SAVED_FRAME
            if not SAVED_FRAME:
                cv2.imwrite("debug_frame.jpg", frame_bgr)
                print("Saved debug frame to debug_frame.jpg")
                SAVED_FRAME = True

            global SAVED_RAW
            if not SAVED_RAW:
                with open("debug_frame_nv21.raw", "wb") as f:
                    f.write(frame_bytes)
                print("Saved raw NV21 to debug_frame_nv21.raw")
                SAVED_RAW = True

            # ── Run YOLO ───────────────────────────────────────────
            results = yolo(frame_bgr, conf=MIN_CONFIDENCE, imgsz=640, verbose=False)[0]
            boxes = results.boxes
            detections = None
            if boxes is not None and hasattr(boxes, "data") and boxes.data is not None:
                try:
                    detections = boxes.data.cpu().numpy()
                except Exception:
                    detections = None

            det_count = 0 if detections is None else len(detections)
            print(f"YOLO detections: {det_count}")
            if boxes is not None:
                print(f"Frame size: {frame_bgr.shape[1]}x{frame_bgr.shape[0]}")
                print(f"YOLO orig_shape: {results.orig_shape}")

            if detections is None or len(detections) == 0:
                print("No detections in frame.")
                # No detections — send clear signal so Flutter can update UI
                await websocket.send_text(json.dumps({"clear": True}))
                continue

            global SAVED_BOXES
            global SAVED_YOLO_PLOT
            if not SAVED_YOLO_PLOT:
                try:
                    plotted = results.plot()
                    cv2.imwrite("debug_yolo_plot.jpg", plotted)
                    print("Saved YOLO plot to debug_yolo_plot.jpg")
                    SAVED_YOLO_PLOT = True
                except Exception as e:
                    print(f"Failed to save YOLO plot: {e}")
            if not SAVED_BOXES:
                boxed = frame_bgr.copy()
                for det in detections:
                    try:
                        x1_f, y1_f, x2_f, y2_f, conf_f, cls_f = det
                    except ValueError:
                        continue
                    print(
                        f"  Raw box: ({x1_f:.2f}, {y1_f:.2f}, {x2_f:.2f}, {y2_f:.2f})"
                    )
                    x1, y1, x2, y2 = map(int, [x1_f, y1_f, x2_f, y2_f])
                    label = yolo.names[int(cls_f)] if hasattr(yolo, "names") else str(int(cls_f))
                    conf = float(conf_f)
                    cv2.rectangle(boxed, (x1, y1), (x2, y2), (0, 255, 0), 2)
                    cv2.putText(
                        boxed,
                        f"{label} {conf:.2f}",
                        (x1, max(0, y1 - 8)),
                        cv2.FONT_HERSHEY_SIMPLEX,
                        0.5,
                        (0, 255, 0),
                        1,
                        cv2.LINE_AA,
                    )
                cv2.imwrite("debug_frame_boxes.jpg", boxed)
                print("Saved debug frame with boxes to debug_frame_boxes.jpg")
                SAVED_BOXES = True

            # ── Convert frame to PIL for depth model ───────────────
            frame_rgb = cv2.cvtColor(frame_bgr, cv2.COLOR_BGR2RGB)
            pil_frame = Image.fromarray(frame_rgb)

            alerts = []
            processed_boxes = 0
            skipped_tiny = 0

            for det in detections:
                try:
                    x1_f, y1_f, x2_f, y2_f, conf_f, cls_f = det
                except ValueError:
                    continue

                print(
                    f"  Box raw: ({x1_f:.2f}, {y1_f:.2f}, {x2_f:.2f}, {y2_f:.2f})"
                )
                x1, y1, x2, y2 = map(int, [x1_f, y1_f, x2_f, y2_f])
                label = yolo.names[int(cls_f)] if hasattr(yolo, "names") else str(int(cls_f))
                conf  = float(conf_f)

                # Clamp box to frame bounds
                x1 = max(0, x1)
                y1 = max(0, y1)
                x2 = min(frame_bgr.shape[1], x2)
                y2 = min(frame_bgr.shape[0], y2)

                # Skip tiny boxes — usually noise
                if (x2 - x1) < 20 or (y2 - y1) < 20:
                    skipped_tiny += 1
                    print(
                        f"  Skipping tiny box for {label}: "
                        f"{x2 - x1}x{y2 - y1} (conf={conf:.2f})"
                    )
                    if SAVED_BOXES:
                        continue
                    # Mark tiny box center on debug image (first frame only)
                    cx = max(0, min(frame_bgr.shape[1] - 1, x1))
                    cy = max(0, min(frame_bgr.shape[0] - 1, y1))
                    cv2.circle(frame_bgr, (cx, cy), 3, (0, 0, 255), -1)
                    continue

                processed_boxes += 1

                # Crop detected object for depth
                crop = pil_frame.crop((x1, y1, x2, y2))

                # Run depth in thread pool so it doesn't block the event loop
                print(f"  Depth estimation started for {label}...")
                try:
                    start_time = time.perf_counter()
                    distance = await asyncio.get_event_loop().run_in_executor(
                        None, depth_estimator.get_distance, crop
                    )
                    elapsed_ms = (time.perf_counter() - start_time) * 1000.0
                    print(f"  Depth estimated for {label}: {distance}m")
                    print(f"  Depth estimation time for {label}: {elapsed_ms:.2f} ms")
                except Exception as e:
                    print(f"  Depth estimation failed for {label}: {e}")
                    continue

                if distance < DANGER_THRESHOLD:
                    level = "danger"
                elif distance < WARN_THRESHOLD:
                    level = "warning"
                else:
                    level = "safe"

                print(
                    f"  {label}: {distance}m (conf={conf:.2f}) -> {level} "
                    f"[danger<{DANGER_THRESHOLD}m, warn<{WARN_THRESHOLD}m]"
                )

                if distance < DANGER_THRESHOLD:
                    alerts.append({
                        "label":    label,
                        "distance": distance,
                        "level":    "danger",
                        "conf":     round(conf, 2),
                    })
                elif distance < WARN_THRESHOLD:
                    alerts.append({
                        "label":    label,
                        "distance": distance,
                        "level":    "warning",
                        "conf":     round(conf, 2),
                    })

            # Send only the closest/most urgent alert
            if alerts:
                alerts.sort(key=lambda x: x["distance"])
                await websocket.send_text(json.dumps(alerts[0]))
            else:
                await websocket.send_text(json.dumps({"clear": True}))

            print(
                f"Frame summary: processed={processed_boxes}, "
                f"skipped_tiny={skipped_tiny}, alerts={len(alerts)}"
            )
            if processed_boxes == 0:
                print("No valid boxes for depth estimation in this frame.")

    except WebSocketDisconnect:
        print("Phone disconnected.")
    except Exception as e:
        print(f"Error: {e}")


if __name__ == "__main__":
    uvicorn.run(app, host="0.0.0.0", port=8000, log_level="info")