"""MouthStateNet: MobileNetV3-small on a 128x128 eye-aligned mouth crop.

Outputs
- 7 visible-articulator sigmoid outputs (LABELS) + `mouth_visible` (MOUTH_VISIBLE)
- 9 weak viseme logits (training only; not exported)

The exported Core ML model takes an RGB image (0-255) and returns the 8 sigmoid probabilities.
"""

import torch
import torch.nn as nn
import torchvision

LABELS = [
    "teeth_upper_visible",
    "teeth_lower_visible",
    "tongue_visible",
    "tongue_between_teeth",
    "lower_lip_under_upper_teeth",
    "lips_closed",
    "lips_rounded",
]
MOUTH_VISIBLE = "mouth_visible"
OUTPUTS = LABELS + [MOUTH_VISIBLE]
VISEMES = ["sil", "bilabial", "labiodental", "dental", "rounded", "spread", "open", "lateral", "other"]
CODE = {"U": 0, "L": 1, "T": 2, "B": 3, "F": 4, "C": 5, "R": 6}
INPUT_SIDE = 128
MEAN = (0.485, 0.456, 0.406)
STD = (0.229, 0.224, 0.225)


class MouthStateNet(nn.Module):
    def __init__(self, pretrained: bool = True, width: float = 1.0):
        super().__init__()
        weights = torchvision.models.MobileNet_V3_Small_Weights.IMAGENET1K_V1 if pretrained else None
        backbone = torchvision.models.mobilenet_v3_small(weights=weights)
        self.features = backbone.features
        self.pool = nn.AdaptiveAvgPool2d(1)
        self.neck = nn.Sequential(nn.Linear(576, 256), nn.Hardswish(), nn.Dropout(0.2))
        self.labels = nn.Linear(256, len(OUTPUTS))
        self.visemes = nn.Linear(256, len(VISEMES))

    def forward(self, x: torch.Tensor) -> tuple[torch.Tensor, torch.Tensor]:
        """x: normalized float tensor (N, 3, 128, 128). Returns (label logits, viseme logits)."""
        h = self.neck(torch.flatten(self.pool(self.features(x)), 1))
        return self.labels(h), self.visemes(h)


class ExportWrapper(nn.Module):
    """Takes 0-255 RGB, normalizes, returns the 8 sigmoid probabilities."""

    def __init__(self, net: MouthStateNet):
        super().__init__()
        self.net = net
        self.register_buffer("mean", torch.tensor(MEAN).view(1, 3, 1, 1) * 255.0)
        self.register_buffer("std", torch.tensor(STD).view(1, 3, 1, 1) * 255.0)

    def forward(self, image: torch.Tensor) -> torch.Tensor:
        logits, _ = self.net((image - self.mean) / self.std)
        return torch.sigmoid(logits)


def parse_code(code: str) -> tuple[list[float], list[float], float]:
    """Manual code -> (targets[7], mask[7], mouth_visible). 'X' = unusable crop."""
    code = code.strip()
    targets = [0.0] * len(LABELS)
    mask = [1.0] * len(LABELS)
    if code.upper().startswith("X"):
        return targets, [0.0] * len(LABELS), 0.0
    i = 0
    while i < len(code):
        ch = code[i].upper()
        uncertain = i + 1 < len(code) and code[i + 1] == "?"
        if ch in CODE:
            k = CODE[ch]
            if uncertain:
                mask[k] = 0.0
            else:
                targets[k] = 1.0
        i += 2 if uncertain else 1
    # Tongue between teeth implies tongue visible.
    if targets[3] == 1.0 and mask[2] == 1.0:
        targets[2] = 1.0
    return targets, mask, 1.0
