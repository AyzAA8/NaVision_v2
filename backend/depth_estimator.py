import numpy as np
from PIL import Image
from transformers import pipeline
import cv2


class DepthEstimator:
    def __init__(self):
        print("Loading Depth Anything V2 Small...")
        self.pipe = pipeline(
            task="depth-estimation",
            model="depth-anything/Depth-Anything-V2-Small-hf",
        )
        print("Depth model ready.")

    def get_distance(self, pil_image: Image.Image) -> float:
        """
        Returns approximate distance in metres.
        Depth Anything V2 returns relative depth (higher = farther).
        We convert to approximate metres using a tunable scale factor.
        """
        # Resize to speed up inference — depth doesn't need full resolution
        pil_image = pil_image.resize((224, 224))
        cv2.imwrite("debug_input.jpg", cv2.cvtColor(np.array(pil_image), cv2.COLOR_RGB2BGR))    
    

        try:
            print("    Depth model inference started...")
            result = self.pipe(pil_image)
        except Exception as e:
            print(f"    Depth model inference failed: {e}")
            return 10.0

        depth_map = np.array(result["depth"], dtype=np.float32)

        if depth_map.size == 0:
            print("    Depth map empty. Returning fallback distance.")
            return 10.0

        # Focus on bottom-centre of crop — closest part of most objects
        h, w = depth_map.shape
        roi = depth_map[int(h * 0.5):, int(w * 0.2):int(w * 0.8)]
        if roi.size == 0:
            print("    ROI empty. Returning fallback distance.")
            return 10.0

        # 20th percentile = near pixels, avoids background noise
        raw = float(np.percentile(roi, 20))

        # Normalise to 0-1
        d_min = depth_map.min()
        d_max = depth_map.max()
        if d_max - d_min < 1e-6:
            return 5.0  # flat depth map = far away
        normalised = (raw - d_min) / (d_max - d_min)

        # Convert to metres
        # TUNE THIS: place an object at 1m, 2m, 3m and adjust scale
        # until reported distances match real distances
        DEPTH_SCALE = 2
        distance = DEPTH_SCALE * (1.0 - normalised)
        return round(float(np.clip(distance, 0.3, 10.0)), 2)