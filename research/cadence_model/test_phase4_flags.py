"""Phase-4 opt-in scoring flags: flap equivalence for intervocalic T, TH/DH voicing tolerance.

    python -m unittest cadence_model.test_phase4_flags
"""
import unittest

import numpy as np

from .phones import PHONE_TO_ID, TOKENS
from .score import equivalents, flap_context, free_decode, gop_features


def spikes(phones, frames_per=4):
    """Synthetic CTC log-posteriors: each phone a confident spike between blanks."""
    T = len(phones) * frames_per + 2
    lp = np.full((T, len(TOKENS)), np.log(1e-4), dtype=np.float32)
    lp[:, 0] = np.log(0.99)
    for k, p in enumerate(phones):
        t = 1 + k * frames_per
        lp[t] = np.log(1e-4)
        lp[t, PHONE_TO_ID[p]] = np.log(0.99)
    return lp - np.logaddexp.reduce(lp, axis=1, keepdims=True)


class FlapTest(unittest.TestCase):
    def test_context(self):
        theater = ["TH", "IY", "AH", "T", "ER"]
        self.assertTrue(flap_context(theater, 3))
        self.assertFalse(flap_context(["T", "AH", "P"], 0))       # initial
        self.assertFalse(flap_context(["K", "AE", "T"], 2))       # final
        self.assertFalse(flap_context(["S", "T", "AA", "P"], 1))  # cluster
        self.assertFalse(flap_context(["L", "EY", "D", "IY"], 2)) # not a T

    def test_equivalents(self):
        w = ["W", "AO", "T", "ER"]
        self.assertEqual(equivalents(w, 2), ("DX",))
        self.assertEqual(equivalents(w, 2, flap=True), ("DX", "D"))
        self.assertEqual(equivalents(["TH", "AH", "M"], 0, voicing=True), ("DH",))
        self.assertEqual(equivalents(["TH", "AH", "M"], 0), ())

    def test_flap_heard_as_d(self):
        canon = ["W", "AO", "T", "ER"]
        lp = spikes(["W", "AO", "D", "ER"])
        off, _ = free_decode(lp, canon)
        on, _ = free_decode(lp, canon, flap=True)
        self.assertEqual(off[2]["label"], "substitution")
        self.assertEqual(on[2]["label"], "correct")
        f_off = gop_features(lp, canon, [2])[0][0]
        f_on = gop_features(lp, canon, [2], flap=True)[0][0]
        self.assertGreater(f_on["log_post_correct"], f_off["log_post_correct"] + 1.0)

    def test_flags_off_unchanged_elsewhere(self):
        canon = ["S", "AH", "N"]
        lp = spikes(canon)
        a = gop_features(lp, canon, [0, 2])[0]
        b = gop_features(lp, canon, [0, 2], flap=True, voicing=True)[0]
        for x, y in zip(a, b):
            self.assertEqual(x["log_post_correct"], y["log_post_correct"])
            self.assertEqual(x["best_alt"], y["best_alt"])


if __name__ == "__main__":
    unittest.main()
