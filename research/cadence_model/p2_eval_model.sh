#!/bin/zsh
# Phase-2 evaluation of one recognizer checkpoint (no DEV, no TEST):
#   research/cadence_model/p2_eval_model.sh NAME CKPT
# Writes work/cadence-rebuild-20261204/phase2/eval/NAME/: inner PER + MDD features, CAL/GFTA
# log-posteriors, actual-phone PER, scorer features, and the GBDT operating point.
set -euo pipefail
NAME=$1; CKPT=$2
cd "$(dirname $0)/.."
E=../work/cadence-rebuild-20261204/phase2/eval/$NAME; mkdir -p $E
export PYTHONPATH=.:audio-head HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 OMP_NUM_THREADS=4
PY=../work/model-improvement-20261130/.venv/bin/python
$PY -W ignore -m cadence_model.infer $CKPT inner clean $E/inner-clean.npz
$PY -W ignore -m cadence_model.eval_per $E/inner-clean.json inner $E/inner-clean-per.json
$PY -W ignore -m cadence_model.p2eval lp $CKPT cal $E/cal-lp.npz
$PY -W ignore -m cadence_model.p2eval lp $CKPT gfta $E/gfta-lp.npz
$PY -W ignore -m cadence_model.p2eval per $E/cal-lp.npz cal $E/cal-per.json
$PY -W ignore -m cadence_model.mdd features $E/inner-clean.npz inner $E/inner-feats.jsonl
$PY -W ignore -m cadence_model.p2eval feats $E/cal-lp.npz cal $E/cal-feats.jsonl
$PY -W ignore -m cadence_model.p2eval feats $E/gfta-lp.npz gfta $E/gfta-feats.jsonl
$PY -W ignore -m cadence_model.operating_v3 $E $E/op-gbdt-cal-s88 --with-cal --model gbdt --select-target 0.88 --min-cross 0.85 > /dev/null
$PY -W ignore -m cadence_model.operating_v3 $E $E/op-logreg-cal --with-cal > /dev/null
$PY -m cadence_model.p2show $E/op-gbdt-cal-s88/operating.json
echo "done $NAME"
