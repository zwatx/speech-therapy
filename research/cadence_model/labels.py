"""Truth verdicts and request normalization for TalkBank rows, with phase-2 label-audit fixes.

Source: ``work/cadence-rebuild-20261204/phase2/LABEL-AUDIT.md`` (Gemini audit, 2026-12-04).
Applied (precision-first policy, decided before any v3 threshold was chosen):

* F1 coda /t/ glottal: expected T, actual glottal stop, word-final or before a consonant -> correct.
* F2 word-final obstruent devoicing (Z->S, D->T, V->F, B->P, G->K, JH->CH, DH->TH, ZH->SH) -> correct.
* F3 voice-quality marks are not distortions: weak articulation (U+0349), creaky voice (U+0330),
  more-rounded (U+0339) and the unverified PrestonCASR15 dot marks (U+0323, U+0307) -> correct
  when they are the only marks on the expected base phone.
* F4 intervocalic T heard as D/flap -> correct (American flapping).
* Rows with multiword targets (``%phoaln`` word-boundary parsing bug drops boundary segments)
  are excluded from evaluation (``usable``).
* Requests use CMUdict-like pronunciations: flap DX -> T/D, split diphthongs merged
  (AA IH->AY, AA UH->AW, EY IH->EY, OW UH->OW, AO IH->OY), and fake offglide W/Y targets
  (W after OW/AW/UW/UH, Y after AY/EY/OY/IY/IH/AO) are dropped as targets and from the request.
"""
import unicodedata

from .phones import VOWELS

AUDIT_FIXES = ("F1_coda_t_glottal", "F2_final_devoicing", "F3_voice_quality_marks", "F4_intervocalic_t",
               "exclude_multiword", "merge_split_diphthongs", "drop_offglide_WY", "flap_to_T_or_D")
DEVOICE = {("Z", "S"), ("D", "T"), ("V", "F"), ("B", "P"), ("G", "K"), ("JH", "CH"), ("DH", "TH"), ("ZH", "SH")}
VOICE_QUALITY = {"͉", "̰", "̹", "̣", "̇"}
NEUTRAL = set("̩̯̥̬͈̊̚") | set("ʰːˑˈˌ˖˗")
MERGE = {("AA", "IH"): "AY", ("AA", "UH"): "AW", ("EY", "IH"): "EY", ("OW", "UH"): "OW", ("AO", "IH"): "OY",
         ("AA", "IY"): "AY", ("AO", "IY"): "OY", ("EH", "IH"): "EY", ("OW", "UW"): "OW", ("AA", "UW"): "AW"}
OFFGLIDE = {"W": {"OW", "AW", "UW", "UH"}, "Y": {"AY", "EY", "OY", "IY", "IH", "AO"}}


def _marks(seg):
    return {ch for ch in unicodedata.normalize("NFD", seg or "") if unicodedata.combining(ch) and ch != "͡"}


def usable(row):
    """Evaluation/calibration rows. Manifest v2 (has split_group) fixed multiword parsing; it also
    flags nonword repetition and noisy transcriber comments, which are excluded (brief update 1)."""
    if "split_group" in row:
        return row.get("task") != "nonword_repetition" and not row.get("noisy_comment")
    return " " not in (row.get("target_ipa") or "").strip()


def truth(row, t):
    """(verdict, heard) for target ``t`` of ``row`` after the audit fixes (original pronunciation)."""
    v, heard = t["verdict"], t.get("heard")
    e, i, pron = t["expected"], t["index"], row["pronunciation"]
    last = i == len(pron) - 1
    nxt = pron[i + 1] if i + 1 < len(pron) else None
    prv = pron[i - 1] if i > 0 else None
    actual = t.get("actual_ipa") or ""
    if v == "substitution" and e == "T" and "ʔ" in actual and heard is None and (last or (nxt and nxt not in VOWELS)):
        return "correct", "T"
    if v == "substitution" and last and (e, heard) in DEVOICE:
        return "correct", e
    m = _marks(actual) - NEUTRAL
    if v == "distortion" and m and m <= VOICE_QUALITY:
        return "correct", e
    if v == "substitution" and e == "T" and heard in ("D", "DX") and prv in VOWELS and nxt in VOWELS:
        return "correct", "T"
    return v, heard


def normalize(row):
    """Return (pronunciation, {old_index: new_index}) as the app would request the word."""
    w = row["word"].lower()
    flap = "D" if ("d" in w and "t" not in w) else "T"
    pron = [flap if p == "DX" else p for p in row["pronunciation"]]
    out, index = [], {}
    k = 0
    while k < len(pron):
        p = pron[k]
        if k + 1 < len(pron) and (p, pron[k + 1]) in MERGE:
            index[k] = index[k + 1] = len(out)
            out.append(MERGE[(p, pron[k + 1])])
            k += 2
            continue
        if p in OFFGLIDE and out and out[-1] in OFFGLIDE[p]:
            index[k] = None  # offglide written as a consonant: not a CMUdict phone
            k += 1
            continue
        index[k] = len(out)
        out.append(p)
        k += 1
    return out, index
