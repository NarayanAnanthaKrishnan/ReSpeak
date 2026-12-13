"""Run pinned MuseTalk with stable face crops for the quality comparison."""

import runpy
import sys


def stabilize_boxes(boxes, frames):
    if not boxes or len(boxes) != len(frames):
        raise ValueError("MuseTalk needs one detection per input frame.")
    for (left, top, right, bottom), frame in zip(boxes, frames):
        height, width = frame.shape[:2]
        if not (0 <= left < right <= width and 0 <= top < bottom <= height):
            raise ValueError("A frame has a missing or invalid face crop.")

    # Keep the endpoints and suppress one-frame crop jumps without dropping frames.
    smoothed = list(boxes)
    for index in range(1, len(boxes) - 1):
        smoothed[index] = tuple(sorted(edge)[1] for edge in zip(*boxes[index - 1:index + 2]))
    return smoothed


def main():
    import torch

    if not torch.cuda.is_available():
        raise RuntimeError("CUDA required")
    from musetalk.utils import preprocessing

    detect = preprocessing.get_landmark_and_bbox

    def detect_stable_boxes(*args, **kwargs):
        boxes, frames = detect(*args, **kwargs)
        return stabilize_boxes(boxes, frames), frames

    preprocessing.get_landmark_and_bbox = detect_stable_boxes
    runpy.run_path(sys.argv.pop(1), run_name="__main__")


if __name__ == "__main__":
    main()
