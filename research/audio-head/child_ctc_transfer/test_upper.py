"""Synthetic regression checks for the isolated cached-block transfer."""
from contextlib import redirect_stdout
from io import StringIO
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import numpy as np
import torch
from transformers import Wav2Vec2Config

from . import train, upper
from .data import Batch, Clip


def tiny_model():
    config = Wav2Vec2Config(hidden_size=16, num_attention_heads=2, intermediate_size=32,
                            do_stable_layer_norm=True)
    config._attn_implementation = "eager"
    torch.manual_seed(17)
    return upper.UpperCTC(config)


def make_clip(index, frames, phones=("P", "P")):
    samples = (frames - 1) * 320 + 400
    return Clip(str(index), f"synthetic-{index}", "synthetic", Path("unused.wav"),
                0, samples, samples, "", phones)


class UpperTests(unittest.TestCase):
    def test_valid_logits_ignore_padding_and_other_cache_layers(self):
        model = tiny_model().eval()
        frames = torch.randn(2, 3, 12, 16)
        lengths = torch.tensor([5, 12])
        changed = frames.clone()
        changed[0, upper.UPPER_INDEX, 5:] = torch.nan
        changed[:, 0] = torch.nan
        changed[:, upper.FINAL_INDEX] = torch.nan
        with torch.inference_mode():
            baseline = model(frames, lengths)
            mixed = model(changed, lengths)
            solo = model(frames[:1, :, :5], lengths[:1])
        torch.testing.assert_close(mixed, baseline, rtol=0, atol=0)
        torch.testing.assert_close(mixed[0, :5], solo[0], rtol=0, atol=1e-6)
        torch.testing.assert_close(mixed[0, 5:], model.base.bias.expand(7, -1))

    def test_ctc_autograd_reaches_each_trainable_part_and_copies_initialization(self):
        initial = tiny_model()
        model, optimizer = upper.make_model(initial, 17, "cpu")
        first, second = make_clip(0, 7), make_clip(1, 3)
        batch = Batch((first, second), 8)
        rng = np.random.default_rng(17)
        frames = {clip.id: rng.normal(size=(3, clip.frames, 16)).astype(np.float16)
                  for clip in batch.clips}
        with patch.object(train, "DIM", 16):
            loss, norm = upper.update(model, optimizer, batch, frames, "cpu")
        self.assertGreater(loss, 0.)
        self.assertGreater(norm.item(), 0.)
        for name, param in model.named_parameters():
            self.assertIsNotNone(param.grad, name)
            self.assertTrue(torch.isfinite(param.grad).all(), name)
        for trained, source in zip([*model.blocks, model.norm, model.base],
                                   [*initial.blocks, initial.norm, initial.base], strict=True):
            self.assertTrue(any(not torch.equal(a, b)
                                for a, b in zip(trained.parameters(), source.parameters(), strict=True)))
        refit, fresh_optimizer = upper.make_model(initial, 17, "cpu")
        self.assertFalse(fresh_optimizer.state)
        for copy, source in zip(refit.parameters(), initial.parameters(), strict=True):
            torch.testing.assert_close(copy, source, rtol=0, atol=0)
            self.assertNotEqual(copy.data_ptr(), source.data_ptr())

    def test_repeated_labels_require_blank_frame(self):
        model, optimizer = upper.make_model(tiny_model(), 17, "cpu")
        clip = make_clip(0, 2)
        with patch.object(train, "DIM", 16):
            with self.assertRaisesRegex(ValueError, "exceeds available frames"):
                upper.update(model, optimizer, Batch((clip,), 2),
                             {clip.id: np.zeros((3, 2, 16), np.float16)}, "cpu")
        self.assertFalse(optimizer.state)

    def test_nonfinite_gradients_stop_before_optimizer_step(self):
        initial = tiny_model()
        model, optimizer = upper.make_model(initial, 17, "cpu")
        clip = make_clip(0, 4)
        with model.base.bias.register_hook(lambda grad: torch.full_like(grad, torch.nan)):
            with patch.object(train, "DIM", 16):
                with self.assertRaisesRegex(RuntimeError, "non-finite"):
                    upper.update(model, optimizer, Batch((clip,), 4),
                                 {clip.id: np.zeros((3, 4, 16), np.float16)}, "cpu")
        self.assertFalse(optimizer.state)

    def test_earliest_tie_refits_from_source_on_all_children(self):
        clips = [make_clip(child, 8) for child in range(87)]
        initial = tiny_model()
        step_sizes = []

        def train_epoch(model, optimizer, fit_clips, frames, device, seed):
            step_sizes.append((len(fit_clips), seed, model.base.bias[0].item()))
            with torch.no_grad():
                model.base.bias[0] += 1
            return 0.

        def perfect_decodes(models, inner, frames, device):
            return {clip.id: clip.phones for clip in inner}, []

        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "upper-17"
            with patch.object(upper, "train_epoch", train_epoch), patch.object(upper, "predict", perfect_decodes):
                with redirect_stdout(StringIO()):
                    upper.fit(17, clips, {}, initial, output, "cpu")
            receipt = json.loads((output / "complete.json").read_text())
            self.assertEqual(receipt["selection"]["epoch"], 1)
            self.assertEqual(receipt["inner_clips"], 12)
            path = output / "refit.safetensors"
            self.assertEqual(receipt["checkpoint_sha256"], upper.sha256(path))
            with patch.object(upper, "source_config", return_value=initial.blocks[0].attention.config):
                restored = upper.load_weights(path, "cpu")
            self.assertFalse(restored.training)
            self.assertAlmostEqual(restored.base.bias[0].item(), initial.base.bias[0].item() + 1.)
        self.assertEqual([size for size, _, _ in step_sizes], [75] * upper.EPOCHS + [87])
        self.assertEqual(step_sizes[0][1:], step_sizes[-1][1:])


if __name__ == "__main__":
    unittest.main()
