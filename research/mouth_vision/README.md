# Mouth vision model (MouthStateNet)

Training and evaluation code for the on-device mouth-state model in
`packages/cadence-mouth-vision`. Results, limits and the decision record are in
`work/cadence-rebuild-20261204/vision/RESULTS.md`; app guidance in `INTEGRATION.md` next to it.

**Adults only.** Trained and tested on the Lombard GRID corpus (54 adult talkers, CC BY 4.0).
No child data was used. Children's faces, mouths and dentition differ (missing incisors at 6–8).

## Model

MobileNetV3-small (torchvision ImageNet init) on a 128×128 eye-aligned mouth crop, with
- 7 sigmoid outputs: `teeth_upper_visible`, `teeth_lower_visible`, `tongue_visible`,
  `tongue_between_teeth`, `lower_lip_under_upper_teeth`, `lips_closed`, `lips_rounded`;
- `mouth_visible` (trained against synthetic corruptions: occluding patches, blur, dark, off-mouth
  crops) used as the "couldn't see clearly" gate;
- a 9-way weak viseme head used only in training.

The crop comes from Apple Vision face landmarks (revision 3) in the Swift package, so training
crops and on-device crops come from the same code (`MouthCropRegion`: centred on the outer lips,
shifted down 0.08 inter-ocular distances, side 1.25 inter-ocular distances, roll removed).

## Pipeline

All Python reads downloaded data, so run it with `python -I` from
`work/cadence-rebuild-20261204/vision/` using its `.venv` (Python 3.13, torch 2.7.1,
torchvision 0.22.1, coremltools 9.0; created with `uv venv`).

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

Labelling protocol: `LABELING.md`.

## Evaluation protocol

- Talker-disjoint: 10 test talkers (5 F / 5 M) fixed by seed before any labelling; the labeller
  never saw split, talker or phone while labelling.
- Thresholds: "seen" = lowest threshold with ≥ 90% precision, "not seen" = below which ≤ 5% of
  positives fall; both chosen on talker-grouped out-of-fold predictions over the 44 train+val
  talkers. All folds shared a weakly pretrained encoder exposed to development speakers. A preliminary model scored the same 1,550 test crops before the screening rule was recorded. The three passing labels are exploratory adult findings. The config (BCE `pos_weight` cap 1 vs 8) was chosen by
  development OOF mean AP only.
- Reported per label: AP, AUC, precision and recall of "seen", rate of "not seen" when visible,
  unsure rate, with 95% talker-bootstrap intervals.
