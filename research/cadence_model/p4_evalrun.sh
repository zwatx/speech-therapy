#!/bin/zsh
# Phase-4 evaluation of one recognizer checkpoint on the Mac: log-posteriors for every set (MPS),
# flap features + traces (CPU), scorer with the pre-declared recipe (flap, weak weight 3, Fix-1 rule).
#   research/cadence_model/p4_evalrun.sh NAME CKPT
set -euo pipefail
NAME=$1; CKPT=$2
cd "$(dirname $0)/.."
P4=../work/cadence-rebuild-20261204/phase4
E=$P4/eval/rec-$NAME
export PYTHONPATH=.:audio-head HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 OMP_NUM_THREADS=4
PY=../work/model-improvement-20261130/.venv/bin/python
nice -n 5 $PY -W ignore -m cadence_model.p4feats lp $E $CKPT
$PY -W ignore -m cadence_model.p4feats feats $E --flap --workers 8
$PY -W ignore -m cadence_model.p4scorer $E/flap $P4/eval/scorer-$NAME --flap --weak-weight 3 \
    --budget $P4/eval/fix1-v3repro/budget.json --version cadence-phone-$NAME
echo "evalrun done $NAME"
