import tempfile
import unittest
from pathlib import Path

import numpy as np
import torch

from .data import Batch, Clip, check_disjoint, inner_children, load_samples, load_split, make_batches
from .evaluate import bootstrap, count_edits
from .features import extract
from .inference import read_wav
from .perturb import DEV_VIEWS, TRAIN_VIEW, alternate, perturb
from .ranking import MARGIN, WEIGHT, deleted_targets, ranked_ctc
from .train import Head, collapse, ctc_targets


def fake_clip(identifier, frames, phones=("S", "T")):
    return Clip(identifier, identifier, "blocks", Path(identifier), 0, (frames - 1) * 320 + 400,
                (frames - 1) * 320 + 400, identifier, phones)


class TransferTests(unittest.TestCase):
    def test_split_guard_and_overlap(self):
        with self.assertRaisesRegex(ValueError, "Only JIBO TRAIN and DEV"):
            load_split("test")
        with self.assertRaisesRegex(ValueError, "overlap"):
            check_disjoint([fake_clip("x", 3)], [fake_clip("x", 6)])

    def test_batches_length_budget_tail_and_repeatability(self):
        clips = [fake_clip(str(i), frames) for i, frames in enumerate([1, 33, 32, 65, 1400, 63, 32])]
        batches = make_batches(clips, max_rows=2, frame_budget=128, seed=17)
        self.assertEqual(batches, make_batches(clips[::-1], max_rows=2, frame_budget=128, seed=17))
        self.assertCountEqual([clip.id for batch in batches for clip in batch.clips],
                              [clip.id for clip in clips])
        for batch in batches:
            self.assertEqual(batch.frames % 32, 0)
            self.assertTrue((len(batch.clips) * batch.frames <= 128) or len(batch.clips) == 1)
            self.assertTrue(all(batch.samples >= clip.samples for clip in batch.clips))

    def test_children_selection_groups_complete_speakers(self):
        clips = [fake_clip(str(i), 4) for i in range(22)]
        self.assertEqual(len(inner_children(clips)), 12)
        self.assertEqual(inner_children(clips), inner_children(clips[::-1] + clips))

    def test_ctc_feasibility_counts_adjacent_repeats(self):
        with self.assertRaisesRegex(ValueError, "exceeds available"):
            ctc_targets(Batch((fake_clip("short", 2, ("T", "T")),), 32))
        targets, lengths = ctc_targets(Batch((fake_clip("ok", 3, ("T", "T")),), 32))
        self.assertEqual(len(targets), 2)
        self.assertEqual(lengths.tolist(), [2])
        token = targets[0].item()
        self.assertEqual(collapse([0, token, token, 0, token]), ["T", "T"])

    def test_ranked_ctc_preserves_base_and_adds_margin_on_a_deleted_consonant(self):
        clips = (fake_clip("pair", 4, ("AH", "T")), fake_clip("one", 3, ("K",)),
                 fake_clip("vowels", 4, ("AH", "AO")))
        batch = Batch(clips, 32)
        self.assertEqual(deleted_targets(batch, 903), ([0], [clips[0].targets[0]], [1]))
        targets, target_lengths = ctc_targets(batch)
        lengths = torch.tensor([clip.frames for clip in clips])
        torch.manual_seed(23)
        scores = torch.randn(4, 3, 40, requires_grad=True)
        log_probs = scores.log_softmax(-1)
        result = ranked_ctc(log_probs, targets, lengths, target_lengths, batch, 903)
        ctc = torch.nn.functional.ctc_loss
        ordinary = ctc(log_probs, targets, lengths, target_lengths)
        full = ctc(log_probs[:, :1], targets[:2], lengths[:1], target_lengths[:1], reduction="none")
        alternative = ctc(log_probs[:, :1], targets[:1], lengths[:1],
                          torch.tensor([1]), reduction="none")
        expected = ordinary + WEIGHT * torch.nn.functional.softplus(MARGIN + full - alternative).mean()
        torch.testing.assert_close(result, expected)
        result.backward()
        self.assertTrue(torch.isfinite(scores.grad).all())
        self.assertEqual(scores.grad[3, 1].count_nonzero().item(), 0)

    def test_temporal_valid_output_is_invariant_to_padding(self):
        torch.manual_seed(19)
        model = Head("temporal").eval()
        # Test trained-path behavior, since the initialized residual is zero.
        torch.nn.init.normal_(model.output.weight, std=.02)
        clip = torch.randn(1, 3, 17, 1024)
        padded = torch.cat([clip, torch.randn(1, 3, 15, 1024)], dim=2)
        with torch.inference_mode():
            expected = model(clip, torch.tensor([17]))
            actual = model(padded, torch.tensor([17]))[:, :17]
        torch.testing.assert_close(expected, actual, atol=2e-6, rtol=2e-6)

    def test_dev_extraction_requires_completed_lock(self):
        with self.assertRaisesRegex(ValueError, "Freeze all training"):
            extract("dev", Path("should-never-be-written"), "cpu")
        with self.assertRaisesRegex(ValueError, "view does not match"):
            extract("dev", Path("should-never-be-written"), "cpu", TRAIN_VIEW)

    def test_noise_level_length_reproducibility_and_distinct_views(self):
        samples = np.linspace(-.25, .25, 1024, dtype=np.float32)
        white = perturb(samples, "a" * 64, DEV_VIEWS[0])
        self.assertEqual(white.shape, samples.shape)
        self.assertEqual(white.dtype, samples.dtype)
        np.testing.assert_array_equal(white, perturb(samples, "a" * 64, DEV_VIEWS[0]))
        self.assertFalse(np.array_equal(white, perturb(samples, "b" * 64, DEV_VIEWS[0])))
        self.assertFalse(np.array_equal(white, perturb(samples, "a" * 64, DEV_VIEWS[1])))
        self.assertAlmostEqual(10 * np.log10(np.mean(samples ** 2) / np.mean((white - samples) ** 2)),
                               15., places=5)

    def test_training_views_alternate_without_changing_roster(self):
        clips = [fake_clip(name, 4) for name in ("a", "b")]
        clean = dict(a=1, b=2)
        noisy = dict(a=11, b=12)
        self.assertEqual(alternate(clean, noisy, clips, 1), {"a": 11, "b": 2})
        self.assertEqual(alternate(clean, noisy, clips, 2), {"a": 1, "b": 12})

    def test_waveform_hash_and_interval_guard(self):
        from scipy.io.wavfile import write

        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / "sample.wav"
            write(path, 16000, np.zeros(800, dtype=np.int16))
            clip = Clip("x", "x", "blocks", path, 0, 400, 400, "invalid", ("S",))
            with self.assertRaisesRegex(ValueError, "frozen TRAIN/DEV identity"):
                load_samples(clip)

    def test_research_inference_wav_gate(self):
        from scipy.io.wavfile import write

        with tempfile.TemporaryDirectory() as root:
            path = Path(root) / "sample.wav"
            write(path, 16000, np.ones(400, dtype=np.int16) * 8192)
            np.testing.assert_array_equal(read_wav(path), np.full(400, .25, dtype=np.float32))
            write(path, 16000, np.zeros(400, dtype=np.float32))
            with self.assertRaisesRegex(ValueError, "finite, nonzero"):
                read_wav(path)
            write(path, 48000, np.ones(400, dtype=np.int16))
            with self.assertRaisesRegex(ValueError, "mono 16 kHz"):
                read_wav(path)

    def test_edit_decomposition_includes_unknown_and_repeated_phones(self):
        whole, phones, _ = count_edits(["S", "T", "T", "AH"], ["S", "T", "AH", "AE", "<unk>"])
        self.assertEqual(whole["edits"], 3)
        self.assertEqual(whole["consonant_reference"], 3)
        self.assertEqual(whole["consonant_substitutions"] + whole["consonant_deletions"], 1)
        self.assertEqual(phones["T"]["reference"], 2)

    def test_paired_bootstrap_keeps_all_child_occurrences(self):
        row_a, _, _ = count_edits(["T", "T", "S"], ["D"])
        row_b, _, _ = count_edits(["T", "T", "S"], ["T", "T", "S"])
        result = bootstrap({"a": row_a}, {"a": row_b})
        self.assertEqual(result["phones_delta"], -1)
        self.assertEqual(result["phones_95"], [-1., -1.])
        self.assertEqual(result["consonants_delta"], -1)
        self.assertEqual(result["child_wins"], 1)


if __name__ == "__main__":
    unittest.main()
