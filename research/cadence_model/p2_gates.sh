#!/bin/zsh
# Phase-2 gates for one recognizer: speech gate (fit on JIBO inner, gates.py) and word match refit
# with CAL single words (match.py --cal-lp) at 1% and 2% negative pass. One DEV clean inference
# (logged in model/eval/dev-looks.jsonl) is needed for the reports.
#   research/cadence_model/p2_gates.sh NAME CKPT
set -euo pipefail
NAME=$1; CKPT=$2
cd "$(dirname $0)/.."
E=../work/cadence-rebuild-20261204/phase2/eval/$NAME; mkdir -p $E
export PYTHONPATH=.:audio-head HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 OMP_NUM_THREADS=4
PY=../work/model-improvement-20261130/.venv/bin/python
[ -f $E/dev-clean.npz ] || $PY -W ignore -m cadence_model.infer $CKPT dev clean $E/dev-clean.npz --purpose "phase2 gates $NAME"
$PY -W ignore -m cadence_model.gates $CKPT $E/gates --dev-views clean
for pass in 0.01 0.02; do
  $PY -W ignore -m cadence_model.match $CKPT $E $E/match-cal-$pass --cal-lp $E/cal-lp.npz --max-pass $pass
  $PY - <<PYEOF
import json
g = json.load(open("$E/gates/gates.json"))
g["word_match"] = json.load(open("$E/match-cal-$pass/word_match.json"))
json.dump(g, open("$E/gates-$pass.json", "w"), indent=2)
PYEOF
done
echo "gates done $NAME"
