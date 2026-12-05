# Cadence phone model (research prototype)

Implements `work/cadence-rebuild-20261204/CONTRACT.md` v1: given a child's recording of a known
prompt word (CMUdict ARPAbet, no stress) and target consonant positions, return what was heard,
per-target verdicts (`correct | substitution | distortion | omission | unsure`), named error
patterns, recording-quality gates and a word-match check. Not a diagnostic device.

## Pipeline
1. **Recognizer**: Pasketti (WavLM-large CTC, child speech) with its 55-character IPA head replaced
   by a 41-token head (blank + 39 ARPAbet + DX flap), initialised from the matching Pasketti rows,
   then fully fine-tuned on JIBO TRAIN-outer (`train.py`). DX counts as correct for T/D, ER for R.
2. **Scoring** (`score.py`): CTC Viterbi forced alignment of the prompt (timing) and an
   alignment-free CTC-GOP: the prompt's CTC likelihood against every single-phone substitution and
   the deletion of each target. Features + free-decoding features feed a logistic regression fit on
   12 held-out TRAIN children (`build_bundle.py`). Thresholds come from child-grouped out-of-fold
   predictions: `threshold_error` (strictest reachable precision target) and `threshold_correct`
   (98% of "correct" verdicts truly correct). Between them the answer is `unsure`.
3. **Gates** (`quality.py`, `gates.py`): duration, level, clipping, SNR estimate, a speech-presence
   logistic model on frame posteriors (negatives: training-only DEMAND environments and synthetic
   noise), and a word-match logistic model on the NON-target phones (`match.py`; negatives: other
   clips' prompts and nonspeech; threshold passes 1% of inner negatives). `targets` is required;
   non-consonant targets get `unsure`. `e2e.py` evaluates a bundle end to end.
4. **Patterns** (`phones.pattern`): gliding, fronting, backing, stopping, lisp_interdental,
   th_fronting, voicing, deaffrication, vocalization, deletion.

## Run the service
From the repository root (default bundle since 2026-12-04: `model/bundle-v3`; roll back to v2.1 with
`--bundle ../work/cadence-rebuild-20261204/model/bundle`):

```sh
cd research && PYTHONPATH=.:audio-head HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 \
  ../work/model-improvement-20261130/.venv/bin/python -m cadence_model.server --port 8765
```

v3 (`work/cadence-rebuild-20261204/phase2/RESULTS.md`) keeps the v2.1 recognizer and replaces the
scorer with a GBDT (`scorer.json` kind `gbdt`, plain-JSON trees, `gbdt_json.py`) fitted on GFTA, JIBO
inner and clean TalkBank CAL children, with per-class `threshold_error`/`threshold_correct` and an
error-specific word-match threshold (`gates.json` `word_match.threshold_error`). Phase-2 tooling:
`talkbank.py` (split, caches), `labels.py` (truth fixes), `p2eval.py` (CAL/TEST end-to-end),
`operating_v3.py` (scorer + thresholds), `build_bundle_v3.py`, `p2_eval_model.sh`, `p2_gates.sh`,
`p2_test.sh` (one-time TEST).

Phase 3 (`work/cadence-rebuild-20261204/phase3/RESULTS.md`; error feedback stays off):
`speechocean.py` (SpeechOcean762 TRAIN ages 6–12 cut into single-word requests; truth from the five
accuracy votes), `p3report.py` (SpeechOcean end-to-end tables), `operating_v4.py` (weighted GBDT,
prevalence-aware thresholds, multi-try session rules), `p3v4report.py`, `unlock_power.py` (sample
sizes for `phase3/UNLOCK-PROTOCOL.md`). `model/bundle-v4-candidate` is a research candidate, not
the default. When a scorer has `session_rules`, each target also carries `session_evidence`
(P(error) ≥ the class's session threshold, with a strong word match); other bundles' responses are
unchanged.

Then, in another shell, `... -m cadence_model.smoke_test` (uses the public `bread` fixture,
checks health, a wrong prompt, 44.1 kHz input, silence and two error cases).

The bundle directory holds `bundle.json` (model version and checkpoint paths, relative to the
bundle), `scorer.json` and `gates.json`. The service binds to 127.0.0.1 only and handles one
analysis at a time.

## Evaluate / reproduce
`eval_run.sh NAME MODEL_SPEC` runs inner + DEV (clean, DLIVING-10, PCAFETER-10) PER, MDD features,
the UltraSuite SSD benchmark and `mdd.py evaluate`. Every DEV inference is appended to
`work/cadence-rebuild-20261204/model/eval/dev-looks.jsonl`. JIBO TEST is never read: manifests
are filtered on the serialized split key before JSON decoding (`jibo.py`).

Additional training corpora: pass `--extra manifest.jsonl` to `train.py` (rows with `audio`,
optional `start`/`end` seconds, `phones` in ARPAbet or `ipa`, and `speaker`).

## Core ML
`coreml_export.py` (run with `work/cadence-rebuild-20261204/model/.venv-coreml`) exports a
fixed-length model via `torch.export` (no attention mask; clips are normalised then zero-padded)
and benchmarks each compute unit in a separate process. See RESULTS.md in the workspace.
