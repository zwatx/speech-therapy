# Cadence phone model (research prototype)

Implements `work/cadence-rebuild-20261204/CONTRACT.md` v1. Given a child's recording of a known prompt word (CMUdict ARPAbet, no stress) and target consonant positions, it returns what was heard, per-target verdicts (`correct | substitution | distortion | omission | unsure`), named error patterns, recording-quality gates, and a word-match check. Not a diagnostic device.

## Pipeline

1. **Recognizer (`train.py`).** Starts from Pasketti (WavLM-large CTC for child speech), swaps its 55-character IPA head for a 41-token head (blank + 39 ARPAbet + `DX` flap) initialized from matching Pasketti rows, and fine-tunes the full network on JIBO TRAIN-outer. `DX` counts as correct for `T`/`D`, and `ER` for `R`.
2. **Scoring (`score.py`, `build_bundle.py`, `operating_v3.py`, `gbdt_json.py`).** Combines CTC Viterbi forced alignment (timing), alignment-free CTC-GOP (prompt likelihood vs. every single-phone substitution and deletion), and free-decoding features. v2/v2.1 fitted logistic regression on 12 held-out TRAIN children (`build_bundle.py`) using child-grouped OOF thresholds: `threshold_error` (strictest reachable precision target) and `threshold_correct` (98% of "correct" verdicts truly correct), with `unsure` between them. v3 (`work/cadence-rebuild-20261204/phase2/RESULTS.md`) keeps the v2.1 recognizer and uses a plain-JSON GBDT (`scorer.json` kind `gbdt`, `gbdt_json.py`) fitted on GFTA, JIBO inner, and clean TalkBank CAL children, with per-class thresholds and an error-specific word-match threshold (`gates.json` `word_match.threshold_error`).
3. **Gates (`quality.py`, `gates.py`, `match.py`).** Checks duration, level, clipping, SNR estimate, a speech-presence logistic model on frame posteriors (negatives: training-only DEMAND environments and synthetic noise), and a word-match logistic model on non-target phones (`match.py`; negatives: other prompts and nonspeech, threshold passes 1% of inner negatives). `targets` is required; non-consonant targets return `unsure`. `e2e.py` evaluates bundles end to end.
4. **Patterns (`phones.pattern`).** `gliding`, `fronting`, `backing`, `stopping`, `lisp_interdental`, `th_fronting`, `voicing`, `deaffrication`, `vocalization`, `deletion`.

## Run the service

From the repository root:

```sh
cd research && PYTHONPATH=.:audio-head HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 \
  ../work/model-improvement-20261130/.venv/bin/python -m cadence_model.server --port 8765
```

Since 2026-12-05, the default bundle is `work/cadence-rebuild-20261204/model/bundle-v4-positive-zh-unsure`: positive-only, with per-phone clear thresholds set by a false-clear budget, flap-aware T, and ZH never called clear. The command above runs from `research/`, so append `--bundle ../work/cadence-rebuild-20261204/model/bundle-v3-positive` for the previous default, `--bundle ../work/cadence-rebuild-20261204/model/bundle-v3` for v3 error mode in research, or `--bundle ../work/cadence-rebuild-20261204/model/bundle` for v2.1. Pass `--host <private address>` so an iPhone on the same network can reach it.

Each bundle holds `bundle.json` (model version and relative checkpoint paths), `scorer.json`, and `gates.json`. The service binds to `127.0.0.1` only and runs one analysis at a time.

In another shell, run the same interpreter with `-m cadence_model.smoke_test`. It checks health, the public `bread` fixture, a wrong prompt, 44.1 kHz input, silence, and two error cases.

## Phase 2 and phase 3 tooling

- **Phase 2:** `talkbank.py` (splits, caches), `labels.py` (truth fixes), `p2eval.py` (CAL/TEST end-to-end), `operating_v3.py`, `build_bundle_v3.py`, `p2_eval_model.sh`, `p2_gates.sh`, `p2_test.sh` (one-time TEST).
- **Phase 3 (`work/cadence-rebuild-20261204/phase3/RESULTS.md`; error feedback stays off):** `speechocean.py` (SpeechOcean762 TRAIN ages 6–12 cut into single-word requests, truth from five accuracy votes), `p3report.py`, `operating_v4.py` (weighted GBDT, prevalence-aware thresholds, multi-try session rules), `p3v4report.py`, `unlock_power.py` (sample sizes for `phase3/UNLOCK-PROTOCOL.md`). `model/bundle-v4-candidate` is a research candidate, not the default. Scorers with `session_rules` add `session_evidence` per target (`P(error)` ≥ class session threshold with a strong word match); other bundles are unchanged.

## Evaluate and reproduce

`eval_run.sh NAME MODEL_SPEC` runs inner + DEV (clean, `DLIVING-10`, `PCAFETER-10`) PER, MDD features, the UltraSuite SSD benchmark, and `mdd.py evaluate`, logging every DEV inference to `work/cadence-rebuild-20261204/model/eval/dev-looks.jsonl`. JIBO TEST is never read: manifests filter on the serialized split key before JSON decoding (`jibo.py`).

Add training corpora with `train.py --extra manifest.jsonl` (rows with `audio`, optional `start`/`end` seconds, `phones` in ARPAbet or `ipa`, and `speaker`).

## Core ML

Run `coreml_export.py` with `work/cadence-rebuild-20261204/model/.venv-coreml`. It exports a fixed-length model with `torch.export` (no attention mask; clips are normalized, then zero-padded) and benchmarks each compute unit in a separate process. Local results are in `work/cadence-rebuild-20261204/model/RESULTS.md`.
