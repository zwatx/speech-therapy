# Mouth vision model (MouthStateNet)

Training and evaluation code for [`packages/cadence-mouth-vision`](../../packages/cadence-mouth-vision/README.md). Local results, limits, and decisions live in `work/cadence-rebuild-20261204/vision/RESULTS.md`, alongside `INTEGRATION.md`.

**Adults only.** Trained and tested on Lombard GRID (54 adult talkers, CC BY 4.0). No child data was used; children's faces, mouths, and dentition differ (missing incisors at ages 6–8).

## Model

MobileNetV3-small (torchvision ImageNet init) on a 128×128 eye-aligned mouth crop:

- 7 sigmoid outputs: `teeth_upper_visible`, `teeth_lower_visible`, `tongue_visible`, `tongue_between_teeth`, `lower_lip_under_upper_teeth`, `lips_closed`, `lips_rounded`;
- `mouth_visible`, trained against synthetic corruptions (occluding patches, blur, dark frames, off-mouth crops) as the "couldn't see clearly" gate;
- a 9-way weak viseme head used only in training.

Crops come from Apple Vision face landmarks (revision 3) via the Swift package so training and on-device crops match (`MouthCropRegion`: centered on outer lips, shifted down 0.08 inter-ocular distances, side 1.25 inter-ocular distances, roll removed).

## Pipeline

Run every Python step with `python -I` from `work/cadence-rebuild-20261204/vision/`, using its `.venv` (Python 3.13, torch 2.7.1, torchvision 0.22.1, coremltools 9.0; created with `uv venv`).

| Step | Command (from `vision/`) | Output |
| --- | --- | --- |
| Download | `curl` the official front-video, alignment and metadata zips (see `data/PROVENANCE.md`) | `data/raw/` + `SHA256SUMS` |
| Crops + geometry | `mouth-vision-tool extract-list <front-dir> data/derived lists/part_N` (6 processes) | `data/derived/crops/…jpg`, `frames/…jsonl` |
| Split | `make_split.py data/derived/split.json` | 38 train / 6 val / 10 test talkers |
| Frame table + weak labels | `build_frames.py data/derived <alignment-dir> split.json data/derived/frames.tsv` | per-frame phone and viseme class |
| Label sample | `sample_for_labels.py frames.tsv labels/sample` | stratified, shuffled across splits |
| Contact sheets | `contact_sheet.py crops list out --rows 7 --cols 8 --cell 160 --roi 14,24,114,104` | sheets for manual labels |
| Join labels | `join_labels.py`, `apply_pass2.py`, `join_supp.py` | `labels/all-labels.tsv` |
| Weak stage (Colab L4) | `train.py --stage weak …` via `colab_job.py` | `runs/weak/best.pt` |
| CV + final fine-tune (Colab L4) | `train.py --stage finetune --nfolds 4 --fold {0..3,-1} …` | `runs/cv*/f*/` |
| Evaluate | `evaluate.py --ckpt f-1/last.pt --oof f0..f3/oof.npz …` | `eval/final/metrics.{json,md}`, `thresholds.json` |
| Export | `export_coreml.py --ckpt … --thresholds … --out-dir model` | `.mlpackage`, `.mlmodelc`, `MouthStateNet.json` |
| Parity | `parity.py …`; `mouth-vision-tool predict-crops …` + `compare_swift.py` | parity JSON, Swift fixture |
| Latency / gates / demo | `mouth-vision-tool bench|stress|demo …` | numbers, demo video and stills |

The labeling protocol is `LABELING.md` in this folder. It is gitignored, so it exists only locally.

## Evaluation protocol

- **Talker-disjoint split.** Ten test talkers (5 F / 5 M) were fixed by seed before labeling; the labeler never saw split, talker, or phone.
- **Thresholds.** "Seen" is the lowest threshold with ≥ 90% precision. "Not seen" is the threshold below which ≤ 5% of positives fall. Both were chosen on talker-grouped out-of-fold predictions over the 44 train and validation talkers.
- **Caveats.** All folds shared a weakly pretrained encoder that had been exposed to development speakers. A preliminary model scored the same 1,550 test crops before the screening rule was recorded. The three passing labels are therefore exploratory adult findings. The BCE `pos_weight` cap (1 vs. 8) was chosen by development out-of-fold mean AP only.
- **Metrics.** Per label: AP, AUC, precision and recall of "seen", rate of "not seen" when visible, and unsure rate, with 95% talker-bootstrap intervals.
