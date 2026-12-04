#!/bin/zsh
# ONE-TIME TEST evaluation (phase 2). Builds the TEST cache (Preston + Torrington Eaton TEST children,
# never read before), then runs both frozen bundles end to end on it, plus actual-phone PER.
#   research/cadence_model/p2_test.sh V21_BUNDLE V21_CKPT V3_BUNDLE V3_CKPT
set -euo pipefail
B21=$1; C21=$2; B3=$3; C3=$4
cd "$(dirname $0)/.."
P=../work/cadence-rebuild-20261204/phase2; T=$P/eval/TEST; mkdir -p $T/v2.1 $T/v3
export PYTHONPATH=.:audio-head HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 OMP_NUM_THREADS=4
PY=../work/model-improvement-20261130/.venv/bin/python
echo "{\"time\": \"$(date -Iseconds)\", \"v2.1\": \"$B21\", \"v3\": \"$B3\"}" >> $P/test-access.jsonl
$PY -W ignore -m cadence_model.talkbank cache test
$PY -W ignore -m cadence_model.p2eval lp $C21 test $T/v2.1/test-lp.npz
$PY -W ignore -m cadence_model.p2eval lp $C3 test $T/v3/test-lp.npz
$PY -W ignore -m cadence_model.p2eval per $T/v2.1/test-lp.npz test $T/v2.1/test-per.json
$PY -W ignore -m cadence_model.p2eval per $T/v3/test-lp.npz test $T/v3/test-per.json
OMP_NUM_THREADS=1 $PY -W ignore -m cadence_model.p2eval e2e $B21 $T/v2.1/test-lp.npz test $T/v2.1/e2e --shuffle --workers 8
OMP_NUM_THREADS=1 $PY -W ignore -m cadence_model.p2eval e2e $B3 $T/v3/test-lp.npz test $T/v3/e2e --shuffle --workers 8
echo "TEST done"
