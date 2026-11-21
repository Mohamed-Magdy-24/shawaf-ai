"""
Shawaf AI — Object Detection Strategy & Factory (OOP)
Defines Strategy interface BaseDetector, concrete OnnxDetector, and Factory DetectorFactory.
"""

from abc import ABC, abstractmethod
import time
from typing import List, Tuple
import cv2
import numpy as np
import onnxruntime as ort


class BaseDetector(ABC):
    """Strategy interface for deep learning detection models."""

    @abstractmethod
    def detect(self, frame: np.ndarray) -> Tuple[List[Tuple[float, float, float, float, float, int]], float]:
        """
        Runs object detection on frame.
        Returns:
            detections: List of [x1, y1, x2, y2, confidence, class_id] in original frame coordinates
            latency_ms: Inference time in milliseconds
        """
        pass


class OnnxDetector(BaseDetector):
    """Concrete Strategy: ONNX Runtime detection engine."""

    def __init__(self, model_path: str, conf_threshold: float = 0.45):
        self.model_path = model_path
        self.conf_threshold = conf_threshold

        opts = ort.SessionOptions()
        opts.intra_op_num_threads = 4
        opts.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_ALL

        # Prefer CPUExecutionProvider for local dev and deterministic benchmarks
        providers = ['CPUExecutionProvider']
        if 'CUDAExecutionProvider' in ort.get_available_providers():
            providers.insert(0, 'CUDAExecutionProvider')

        self.session = ort.InferenceSession(model_path, sess_options=opts, providers=providers)
        self.input_name = self.session.get_inputs()[0].name
        self.output_name = self.session.get_outputs()[0].name
        self.input_shape = self.session.get_inputs()[0].shape  # [1, 3, 416, 416]
        self.target_h = self.input_shape[2]
        self.target_w = self.input_shape[3]
        print(f"[Detector] Loaded {model_path} on {self.session.get_providers()[0]}")

    def detect(self, frame: np.ndarray) -> Tuple[List[Tuple[float, float, float, float, float, int]], float]:
        orig_h, orig_w = frame.shape[:2]

        # Preprocessing: BGR -> RGB, Resize, Normalize 0-1, HWC -> CHW, Add Batch
        img_rgb = cv2.cvtColor(frame, cv2.COLOR_BGR2RGB)
        resized = cv2.resize(img_rgb, (self.target_w, self.target_h), interpolation=cv2.INTER_LINEAR)
        blob = resized.astype(np.float32) / 255.0
        blob = np.transpose(blob, (2, 0, 1))
        blob = np.expand_dims(blob, axis=0)

        t0 = time.perf_counter()
        outputs = self.session.run([self.output_name], {self.input_name: blob})
        t1 = time.perf_counter()
        latency_ms = (t1 - t0) * 1000.0

        out = outputs[0][0]
        detections = []

        scale_x = orig_w / float(self.target_w)
        scale_y = orig_h / float(self.target_h)

        if out.shape[-1] > 6:
            # YOLOX grid decoding
            grids = []
            strides_list = []
            for s in [8, 16, 32]:
                gw = self.target_w // s
                gh = self.target_h // s
                gx, gy = np.meshgrid(np.arange(gw), np.arange(gh))
                grid = np.stack((gx, gy), axis=2).reshape(-1, 2)
                grids.append(grid)
                strides_list.append(np.full((grid.shape[0], 1), s))
            grid_matrix = np.concatenate(grids, axis=0)
            stride_matrix = np.concatenate(strides_list, axis=0)

            if len(grid_matrix) == out.shape[0]:
                xy = (out[:, :2] + grid_matrix) * stride_matrix
                wh = np.exp(out[:, 2:4]) * stride_matrix
                x1 = xy[:, 0] - wh[:, 0] / 2.0
                y1 = xy[:, 1] - wh[:, 1] / 2.0
                x2 = xy[:, 0] + wh[:, 0] / 2.0
                y2 = xy[:, 1] + wh[:, 1] / 2.0

                obj_conf = out[:, 4:5]
                class_scores = out[:, 5:] * obj_conf
                cls_ids = np.argmax(class_scores, axis=1)
                confs = np.max(class_scores, axis=1)

                mask = confs >= self.conf_threshold
                x1_m = x1[mask]
                y1_m = y1[mask]
                x2_m = x2[mask]
                y2_m = y2[mask]
                confs_m = confs[mask]
                cls_ids_m = cls_ids[mask]

                boxes = []
                scores = []
                ids = []
                for bx1, by1, bx2, by2, cnf, cid in zip(x1_m, y1_m, x2_m, y2_m, confs_m, cls_ids_m):
                    orig_x1 = max(0.0, float(bx1 * scale_x))
                    orig_y1 = max(0.0, float(by1 * scale_y))
                    orig_x2 = min(float(orig_w), float(bx2 * scale_x))
                    orig_y2 = min(float(orig_h), float(by2 * scale_y))
                    bw = orig_x2 - orig_x1
                    bh = orig_y2 - orig_y1
                    if bw > 1 and bh > 1:
                        boxes.append([orig_x1, orig_y1, bw, bh])
                        scores.append(float(cnf))
                        ids.append(int(cid))

                if boxes:
                    indices = cv2.dnn.NMSBoxes(boxes, scores, self.conf_threshold, 0.45)
                    if len(indices) > 0:
                        for idx in indices.flatten():
                            bx, by, bw, bh = boxes[idx]
                            detections.append((bx, by, bx + bw, by + bh, scores[idx], ids[idx]))
        else:
            for det in out:
                x1, y1, x2, y2, score, class_id = det[:6]
                if score >= self.conf_threshold:
                    orig_x1 = max(0.0, float(x1 * scale_x))
                    orig_y1 = max(0.0, float(y1 * scale_y))
                    orig_x2 = min(float(orig_w), float(x2 * scale_x))
                    orig_y2 = min(float(orig_h), float(y2 * scale_y))
                    detections.append((orig_x1, orig_y1, orig_x2, orig_y2, float(score), int(class_id)))

        return detections, latency_ms


class DetectorFactory:
    """Factory Pattern for creating object detection strategies."""

    @staticmethod
    def create(detector_type: str = "onnx", model_path: str = "", conf_threshold: float = 0.45) -> BaseDetector:
        if detector_type.lower() == "onnx":
            return OnnxDetector(model_path=model_path, conf_threshold=conf_threshold)
        raise ValueError(f"Unknown detector type: {detector_type}")
