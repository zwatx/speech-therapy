"""Export a Cadence checkpoint to Core ML and measure size, parity and latency.

Run with the separate venv (coremltools 9):
    work/cadence-rebuild-20261204/model/.venv-coreml/bin/python -m cadence_model.coreml_export \
        CKPT OUT_DIR [--seconds 2,4] [--int8]

The model takes a fixed-length, per-clip normalised waveform (16 kHz) plus a 0/1 mask and
returns CTC log-probabilities (frames x 41). Shorter recordings are zero-padded.
"""
import argparse
import json
import subprocess
import sys
from pathlib import Path
import time

import numpy as np
import torch

from .model import load_checkpoint


class Wrapper(torch.nn.Module):
    def __init__(self, model):
        super().__init__()
        self.model = model

    def forward(self, audio):
        # No attention mask: shorter clips are zero-padded after per-clip normalisation.
        return self.model(audio).logits.log_softmax(-1)


def patch_conv_layernorm():
    """Express the conv feature extractor's channel LayerNorm without transposes (Core ML GPU)."""
    from transformers.models.wavlm import modeling_wavlm as mw

    def forward(self, hidden_states):
        h = self.conv(hidden_states)
        mean = h.mean(1, keepdim=True)
        var = ((h - mean) ** 2).mean(1, keepdim=True)
        h = (h - mean) / torch.sqrt(var + self.layer_norm.eps)
        h = h * self.layer_norm.weight[None, :, None] + self.layer_norm.bias[None, :, None]
        return self.activation(h)
    mw.WavLMLayerNormConvLayer.forward = forward


def probe_audio(n):
    """A real TRAIN-inner child utterance, normalised per clip and zero-padded to n samples."""
    from .jibo import load_audio
    cache = Path(__file__).resolve().parents[2] / "work/cadence-rebuild-20261204/model/cache"
    audio = load_audio(cache / "inner-audio.npz")
    clip = max((a for a in audio.values() if len(a) <= n), key=len)
    clip = (clip - clip.mean()) / np.sqrt(clip.var() + 1e-7)
    out = np.zeros((1, n), np.float32)
    out[0, :len(clip)] = clip
    return out


def dir_size(path):
    return sum(f.stat().st_size for f in Path(path).rglob("*") if f.is_file())


def patch_int_cast():
    """coremltools 9 fails on aten::Int of a 1-element constant array (from WavLM shape math)."""
    from coremltools.converters.mil import Builder as mb
    from coremltools.converters.mil.frontend.torch import ops
    from coremltools.converters.mil.frontend.torch.torch_op_registry import register_torch_op

    @register_torch_op(torch_alias=["int"], override=True)
    def _int(context, node):
        x = ops._get_inputs(context, node, expected=1)[0]
        if x.val is not None:
            context.add(mb.const(val=np.int32(np.asarray(x.val).reshape(-1)[0]), name=node.name))
        else:
            context.add(mb.cast(x=mb.reshape(x=x, shape=[]) if x.rank else x, dtype="int32", name=node.name))


def bench(path, unit_name, probe, ref_path):
    import coremltools as ct
    unit = {"cpu_only": ct.ComputeUnit.CPU_ONLY, "cpu_and_ne": ct.ComputeUnit.CPU_AND_NE,
            "cpu_and_gpu": ct.ComputeUnit.CPU_AND_GPU, "all": ct.ComputeUnit.ALL}[unit_name]
    x = np.load(probe)
    ref = np.load(ref_path)
    t0 = time.time()
    loaded = ct.models.MLModel(path, compute_units=unit)
    load_s = time.time() - t0
    name = loaded.get_spec().description.input[0].name
    out_name = loaded.get_spec().description.output[0].name
    t0 = time.time()
    out = loaded.predict({name: x})[out_name]
    first = time.time() - t0
    times = []
    for _ in range(10):
        t0 = time.time(); loaded.predict({name: x}); times.append(time.time() - t0)
    print(json.dumps({"load_s": round(load_s, 1), "first_ms": round(first * 1000),
                      "median_ms": round(float(np.median(times)) * 1000),
                      "max_abs_logprob_diff": float(np.abs(out - ref).max()),
                      "argmax_agree": float((out.argmax(-1) == ref.argmax(-1)).mean()),
                      "nan": bool(np.isnan(out).any())}))


def main():
    if len(sys.argv) > 1 and sys.argv[1] == "--bench":
        return bench(*sys.argv[2:6])
    import coremltools as ct
    # patch_int_cast() is only needed for the torch.jit.trace path (it was not sufficient there).
    ap = argparse.ArgumentParser()
    ap.add_argument("ckpt")
    ap.add_argument("out", type=Path)
    ap.add_argument("--seconds", default="2,4")
    ap.add_argument("--int8", action="store_true")
    ap.add_argument("--patch-ln", action="store_true")
    ap.add_argument("--precisions", default="fp32,fp16")
    ap.add_argument("--units", default="cpu_only,cpu_and_ne,cpu_and_gpu")
    ap.add_argument("--parity-npz", type=Path, help="npz of waveforms to compare (optional)")
    args = ap.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    # WavLM draws torch.rand([]) for LayerDrop even in eval mode; make it a constant for export.
    torch.rand = lambda *a, **k: torch.zeros(*a, **{x: y for x, y in k.items() if x in ("dtype", "device")})
    if args.patch_ln:
        patch_conv_layernorm()
    model = load_checkpoint(args.ckpt, "cpu")
    model.config.layerdrop = 0.0
    wrapper = Wrapper(model).eval()
    report = {"ckpt": str(args.ckpt), "variants": []}
    rng = np.random.default_rng(0)
    for sec in [float(s) for s in args.seconds.split(",")]:
        n = int(sec * 16000)
        x = torch.from_numpy(probe_audio(n))
        with torch.no_grad():
            traced = torch.export.export(wrapper, (x,)).run_decompositions({})
            ref = wrapper(x).numpy()
        for precision in args.precisions.split(","):
            t0 = time.time()
            ml = ct.convert(traced,
                            outputs=[ct.TensorType("logprobs")],
                            compute_precision=ct.precision.FLOAT16 if precision == "fp16" else ct.precision.FLOAT32,
                            minimum_deployment_target=ct.target.iOS17, convert_to="mlprogram")
            convert_s = time.time() - t0
            variants = [(precision, ml)]
            if args.int8 and precision == "fp16":
                from coremltools.optimize.coreml import (OpLinearQuantizerConfig, OptimizationConfig,
                                                         linear_quantize_weights)
                cfg = OptimizationConfig(global_config=OpLinearQuantizerConfig(mode="linear_symmetric",
                                                                               weight_threshold=2048))
                variants.append(("fp16-int8w", linear_quantize_weights(ml, cfg)))
            for name, m in variants:
                path = args.out / f"cadence-{name}-{sec:g}s.mlpackage"
                m.save(str(path))
                entry = {"seconds": sec, "variant": name, "size_mb": round(dir_size(path) / 2**20, 1),
                         "convert_s": round(convert_s, 1)}
                np.save(args.out / "probe.npy", x.numpy())
                np.save(args.out / f"probe-ref-{sec:g}.npy", ref)
                for unit_name in args.units.split(","):
                    # Each compute unit runs in its own process: an MPSGraph compile failure aborts.
                    try:
                        proc = subprocess.run([sys.executable, "-m", "cadence_model.coreml_export", "--bench",
                                               str(path), unit_name, str(args.out / "probe.npy"),
                                               str(args.out / f"probe-ref-{sec:g}.npy")],
                                              capture_output=True, text=True, timeout=600)
                    except subprocess.TimeoutExpired:
                        entry[unit_name] = {"error": "timeout (600 s) compiling/predicting"}
                        continue
                    line = [l for l in proc.stdout.splitlines() if l.startswith("{")]
                    entry[unit_name] = json.loads(line[-1]) if line else {
                        "error": (proc.stderr.strip().splitlines() or ["?"])[-1][:300], "returncode": proc.returncode}
                print(json.dumps(entry), flush=True)
                report["variants"].append(entry)
    (args.out / "coreml-report.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
