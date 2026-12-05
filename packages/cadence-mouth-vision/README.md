# CadenceMouthVision

On-device mouth-state reading for Cadence: Apple Vision lip landmarks, an eye-aligned 128×128
mouth crop, light/pose/size gates, and a small Core ML model (`MouthStateNet`, 2.2 MB) that reads
visible teeth, tongue and lip states. Swift 6 language mode (Swift tools 6.2+), iOS 18 / macOS 15, no dependencies.

**Research model trained on adults only** (Lombard GRID, CC BY 4.0). Not validated for children.
Results and limits: `work/cadence-rebuild-20261204/vision/RESULTS.md`. App guidance:
`work/cadence-rebuild-20261204/vision/INTEGRATION.md`. Training code: `research/mouth_vision/`.

```swift
import CadenceMouthVision

let analyzer = MouthAnalyzer()
let state = analyzer.analyze(pixelBuffer: buffer, orientation: orientation, timestamp: t)
let researchReading = state.reading(.lipsClosed)
```

Raw readings and phone-window summaries are adult research data. Upper teeth, lower teeth and closure met an exploratory frame-level screen on ten adult talkers. A preliminary model had already scored the same 1,550 test crops before the rule was recorded. Every child-display eligibility check returns false. Geometry-only frames and unavailable predictions abstain. The iOS `MouthCapture` adapter accepts a single frame at a time and verifies the tracked face before attaching its jaw measurement.

## Development

```sh
swift test                                   # includes bundled-model parity
swift build -c release
.build/release/mouth-vision-tool             # extract | demo | predict-crops | bench | stress (macOS)
```

The model ships precompiled (`Resources/MouthStateNet.mlmodelc`) with `MouthStateNet.json`
(output order, thresholds, display list, version), so neither SwiftPM nor Xcode needs to compile
it. Regenerate with `research/mouth_vision/export_coreml.py`.

The Audio-Visual Lombard Grid Speech corpus, University of Sheffield
Najwa Alghamdi, Steve Maddock, Ricard Marxer, Jon Barker and Guy J. Brown.
“A corpus of audio-visual Lombard speech with frontal and profile views,” JASA 143, EL523 (2018).
https://doi.org/10.1121/1.5042758
Source: https://spandh.dcs.shef.ac.uk/avlombard/
Corpus license: Creative Commons Attribution 4.0 International
https://creativecommons.org/licenses/by/4.0/

Cadence extracted eye-aligned mouth crops and lip geometry, derived weak labels from
alignments, annotated selected crops, trained a mouth-state model, and rendered annotated
demonstrations. The three adult findings are exploratory. No child display is validated.
Backbone: torchvision MobileNetV3-small, initialized with ImageNet weights.
