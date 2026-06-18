import numpy as np
from PIL import Image
from transformers import pipeline


class DepthEstimator:
    # TUNE THIS: place an object at 1m, 2m, 3m and adjust scale until
    # reported distances match real distances.
    DEPTH_SCALE = 2

    # Depth-Anything-V2-Small is lightweight enough to run on a single
    # resized full frame in well under what N per-object crops used to cost.
    INPUT_SIZE = 384

    def __init__(self):
        print("Loading Depth Anything V2 Small...")
        self.pipe = pipeline(
            task="depth-estimation",
            model="depth-anything/Depth-Anything-V2-Small-hf",
        )
        print("Depth model ready.")

    def estimate_depth_map(self, pil_image: Image.Image) -> np.ndarray | None:
        """
        Run the depth model ONCE on the whole frame and return the raw
        depth map. Every detected object's distance is then read out of
        this single map instead of re-running inference per object —
        this is what actually made the old per-crop approach slow with
        multiple detections (N model inferences instead of 1).
        """
        resized = pil_image.resize((self.INPUT_SIZE, self.INPUT_SIZE))
        try:
            result = self.pipe(resized)
        except Exception as e:
            print(f"    Depth model inference failed: {e}")
            return None

        depth_map = np.array(result["depth"], dtype=np.float32)
        return depth_map if depth_map.size else None

    def distance_for_box(
        self,
        depth_map: np.ndarray,
        frame_w: int,
        frame_h: int,
        x1: int,
        y1: int,
        x2: int,
        y2: int,
        d_min: float,
        d_max: float,
    ) -> float:
        """
        Slice the region of the already-computed full-frame depth map that
        corresponds to this YOLO box (mapping pixel coords from the
        original frame into the depth map's own resolution), then apply
        the same bottom-centre / 20th-percentile heuristic as before.

        d_min/d_max are passed in from the FULL depth map so every box in
        the frame is normalised against the same near/far range, instead
        of each box normalising only against itself (which was both wrong
        and is no longer how this works).
        """
        dh, dw = depth_map.shape

        rx1 = max(0, min(dw, int(x1 / frame_w * dw)))
        rx2 = max(0, min(dw, int(x2 / frame_w * dw)))
        ry1 = max(0, min(dh, int(y1 / frame_h * dh)))
        ry2 = max(0, min(dh, int(y2 / frame_h * dh)))
        rx1, rx2 = sorted((rx1, rx2))
        ry1, ry2 = sorted((ry1, ry2))

        if rx2 <= rx1 or ry2 <= ry1:
            return 10.0

        box_depth = depth_map[ry1:ry2, rx1:rx2]

        # Focus on bottom-centre of the box — closest part of most objects.
        h, w = box_depth.shape
        roi = box_depth[int(h * 0.5):, int(w * 0.2):int(w * 0.8)]
        if roi.size == 0:
            roi = box_depth

        raw = float(np.percentile(roi, 20))

        if d_max - d_min < 1e-6:
            return 5.0  # flat depth map = far away

        normalised = (raw - d_min) / (d_max - d_min)
        distance = self.DEPTH_SCALE * (1.0 - normalised)
        return round(float(np.clip(distance, 0.3, 10.0)), 2)
