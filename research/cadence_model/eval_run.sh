#!/bin/zsh
# Full evaluation of one model spec (checkpoint dir or comma-joined ensemble).
#   research/cadence_model/eval_run.sh NAME MODEL_SPEC [views]
# Writes work/cadence-rebuild-20261204/model/eval/NAME/. Each DEV view is logged in eval/dev-looks.jsonl.
set -euo pipefail
NAME=$1; SPEC=$2; VIEWS=${3:-"clean DLIVING-10 PCAFETER-10"}
cd "$(dirname $0)/.."
W=../work/cadence-rebuild-20261204/model; E=$W/eval/$NAME; mkdir -p $E
export PYTHONPATH=.:audio-head HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 OMP_NUM_THREADS=6
PY=../work/model-improvement-20261130/.venv/bin/python
$PY -W ignore -m cadence_model.infer $SPEC inner clean $E/inner-clean.npz
$PY -W ignore -m cadence_model.eval_per $E/inner-clean.json inner $E/inner-clean-per.json
for v in ${=VIEWS}; do
  $PY -W ignore -m cadence_model.infer $SPEC dev $v $E/dev-$v.npz --purpose "eval_run $NAME"
  $PY -W ignore -m cadence_model.eval_per $E/dev-$v.json dev $E/dev-$v-per.json
done
$PY -W ignore -m cadence_model.mdd features $E/inner-clean.npz inner $E/inner-feats.jsonl --simulate
$PY -W ignore -m cadence_model.mdd features $E/dev-clean.npz dev $E/dev-feats.jsonl
$PY -W ignore -m cadence_model.ultrasuite ssd-features $SPEC $E/ssd-feats.jsonl
$PY -W ignore -m cadence_model.mdd evaluate $E/inner-feats.jsonl $E/dev-feats.jsonl $E/mdd --ssd $E/ssd-feats.jsonl > $E/mdd-summary.txt
echo "done $NAME"
