# JIBO XLS-R transfer

This research experiment transfers a local XLS-R/TIMIT phone model to manually
transcribed child speech. It compares three heads over frozen representations,
a head with waveform-noise augmentation, a deletion-ranking objective, and a new copy of the upper four
transformer blocks fine-tuned on the same productions. Each arm uses three
fixed seeds. There is no expected-word input.

JIBO Kids supplies broad produced-phone transcriptions from children ages 4–7 at
the corpus level. These experiments measure phoneme recognition on its existing
development partition. They do not supply ages 6–12 pronunciation-error or
clinical evidence. The separate SpeechOcean experiments predict observed votes.

All commands run from `research/audio-head`. The task-local plans, logs, tensors,
and checkpoints are under `work/model-improvement-20261130`. Reproductions need
new output directories. Previous model outputs remain required as pinned source
artifacts. The repository does not include recordings, cached features or model
weights. See the [JIBO and XLS-R provenance](../mdd_v1/README.md).

```sh
run=../../work/model-improvement-20261130
python="$run/.venv/bin/python"
export HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 TOKENIZERS_PARALLELISM=false

"$python" -B -W error -m unittest child_ctc_transfer.test_transfer child_ctc_transfer.test_upper
"$python" -B -m child_ctc_transfer.features train "$run/jibo-train-v1"
"$python" -B -m child_ctc_transfer.features train "$run/jibo-train-augmented-v1" --view train-room-colored
"$python" -B -m child_ctc_transfer.train "$run/jibo-train-v1" "$run/jibo-heads-v1"
"$python" -B -m child_ctc_transfer.upper fit "$run/jibo-train-v1" "$run/upper-arm/refits-v1"
"$python" -B -m child_ctc_transfer.train "$run/jibo-train-v1" "$run/jibo-heads-augmented-v1" \
  --arms temporal --augmented-cache "$run/jibo-train-augmented-v1"

"$python" -B -m child_ctc_transfer.train "$run/jibo-train-v1" "$run/jibo-heads-ranked-v1" \
  --arms temporal --rank-deletions

"$python" -B -m child_ctc_transfer.evaluate lock \
  "$run/jibo-heads-v1" "$run/jibo-heads-augmented-v1" "$run/upper-arm/refits-v1" "$run/jibo-heads-ranked-v1" \
  "$run/jibo-train-v1" "$run/jibo-train-augmented-v1" "$run/JIBO-PROTOCOL.md" \
  "$run/ROBUSTNESS-PROTOCOL.md" "$run/upper-arm/PLAN.md" "$run/RANKING-PROTOCOL.md" "$run/jibo-lock-v1.json"
"$python" -B -m child_ctc_transfer.incumbent "$run/jibo-lock-v1.json" "$run/jibo-stage-c-replay.json"
for view in clean dev-white-15 dev-room-colored-10; do
  "$python" -B -m child_ctc_transfer.features dev "$run/jibo-dev-$view-v1" \
    --lock "$run/jibo-lock-v1.json" --view "$view"
  "$python" -B -m child_ctc_transfer.evaluate evaluate "$run/jibo-lock-v1.json" \
    "$run/jibo-dev-$view-v1" "$run/jibo-evaluation-$view-v1" \
    --incumbent-receipt "$run/jibo-stage-c-replay.json" --view "$view"
  "$python" -B -m child_ctc_transfer.evaluate recount \
    "$run/jibo-lock-v1.json" "$run/jibo-evaluation-$view-v1" "$run/jibo-recount-$view-v1.json" --view "$view"
  cmp "$run/jibo-evaluation-$view-v1/metrics.json" "$run/jibo-recount-$view-v1.json"
done
```

Feature extraction and fitting default to MPS on a Mac. CPU evaluation reuses the
same frame cache. The saved Stage C DEV predictions are a historical comparison
on the exact same intervals. Results and checkpoint promotion decisions belong
to the specific fixed development protocol. No code in this package supplies
learner feedback.

For prompt-blind local research inference on one file, supply a mono 16 kHz
PCM16 or float32 WAV and explicitly choose a completed ensemble.

```sh
"$python" -B -m child_ctc_transfer.inference path/to/sample.wav "$run/jibo-lock-v1.json" --arm upper
```

The output is a broad phone sequence. Silence, background sounds and unreliable
recordings may still elicit phones. The CLI performs no speech-presence,
pronunciation-correctness, or diagnostic classification.
