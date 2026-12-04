"""Broad ARPAbet inventory, Pasketti IPA mapping, and error-pattern naming.

The Cadence model predicts 39 stressless CMUdict ARPAbet phones plus DX (flap).
DX is a realization of canonical T or D and is accepted as correct for either.
Broad PER comparisons collapse DX to T, matching the earlier JIBO evaluation.
"""
import re
import unicodedata

PHONES = ("AA AE AH AO AW AY B CH D DH EH ER EY F G HH IH IY JH K L M N NG OW OY P R S SH "
          "T TH UH UW V W Y Z ZH DX").split()
BLANK = 0
TOKENS = ("<blank>", *PHONES)
PHONE_TO_ID = {p: i + 1 for i, p in enumerate(PHONES)}
ID_TO_PHONE = {i: p for p, i in PHONE_TO_ID.items()}
VOWELS = frozenset("AA AE AH AO AW AY EH ER EY IH IY OW OY UH UW".split())
CONSONANTS = tuple(p for p in PHONES if p not in VOWELS and p != "DX")  # 24 consonants

# Primary Pasketti vocabulary character for each phone (used to initialise the new head).
PASKETTI_SEED = {
    "AA": "ɑ", "AE": "æ", "AH": "ʌ", "AO": "ɔ", "AW": "ɑ", "AY": "ɑ", "B": "b", "CH": "ʧ",
    "D": "d", "DH": "ð", "EH": "ɛ", "ER": "ɚ", "EY": "e", "F": "f", "G": "g", "HH": "h",
    "IH": "ɪ", "IY": "i", "JH": "ʤ", "K": "k", "L": "l", "M": "m", "N": "n", "NG": "ŋ",
    "OW": "o", "OY": "ɔ", "P": "p", "R": "ɹ", "S": "s", "SH": "ʃ", "T": "t", "TH": "θ",
    "UH": "ʊ", "UW": "u", "V": "v", "W": "w", "Y": "j", "Z": "z", "ZH": "ʒ", "DX": "ɾ",
}

# IPA (JIBO transcripts and Pasketti output) -> broad phones. Longest match wins.
_BASE_IPA = dict(zip(
    "AA AE AH AO AW AY B CH D DH EH ER EY F G HH IH IY JH K L M N NG OW OY P R S SH T TH UH UW V W Y Z ZH".split(),
    "ɑ æ ə ɔ aʊ aɪ b tʃ d ð ɛ ɝ eɪ f ɡ h ɪ i dʒ k l m n ŋ oʊ ɔɪ p ɹ s ʃ t θ ʊ u v w j z ʒ".split()))
IPA_TO_PHONES = {ipa: [p] for p, ipa in _BASE_IPA.items()}
IPA_TO_PHONES.update({
    "e": ["EY"], "o": ["OW"], "g": ["G"], "ʌ": ["AH"], "ɐ": ["AH"], "ɚ": ["ER"], "ɜ": ["ER"],
    "ɫ": ["L"], "ɾ": ["DX"], "ʧ": ["CH"], "ʤ": ["JH"],
    "ɑ͡ɪ": ["AY"], "a͡ɪ": ["AY"], "e͡ɪ": ["EY"], "o͡ʊ": ["OW"], "ɑ͡ʊ": ["AW"], "a͡ʊ": ["AW"],
    "ɔ͡ɪ": ["OY"], "t͡ʃ": ["CH"], "d͡ʒ": ["JH"], "ɑɪ": ["AY"], "ɑʊ": ["AW"],
    # Pasketti-only symbols, broad projections (documented in README).
    "a": ["AA"], "r": ["R"], "ʁ": ["R"], "x": ["HH"], "χ": ["HH"], "ç": ["HH"], "c": ["K"],
    "ɟ": ["G"], "ʝ": ["Y"], "ɬ": ["L"], "ʔ": [],
})
_TIE = "͡"
_IGNORED_AFTER = ("ː", "̃")
_KEYS = sorted(IPA_TO_PHONES, key=len, reverse=True)


def ipa_to_phones(text, strict=False):
    """Tokenize IPA into broad phones. Returns (phones, unknown_symbols)."""
    text = unicodedata.normalize("NFD", text).replace("͜", _TIE).replace("|", " ")
    phones, unknown, i = [], [], 0
    while i < len(text):
        if text[i].isspace():
            i += 1
            continue
        key = next((k for k in _KEYS if text.startswith(k, i)), None)
        if key and text[i + len(key):].startswith(_TIE):
            key = None
        if key is None:
            end = i + (3 if text[i + 1:i + 2] == _TIE else 1)
            while end < len(text) and unicodedata.combining(text[end]) and text[end] != _TIE:
                end += 1
            unknown.append(unicodedata.normalize("NFC", text[i:end]))
            i = end
            continue
        phones.extend(IPA_TO_PHONES[key])
        i += len(key)
        while i < len(text) and text[i] in _IGNORED_AFTER:
            i += 1
    if strict and unknown:
        raise ValueError(f"Unknown IPA symbols {unknown}")
    return phones, unknown


def normalize_arpabet(raw):
    phone = re.sub(r"[012]$", "", raw.strip().upper())
    if phone == "AX":
        phone = "AH"
    if phone not in PHONE_TO_ID:
        raise ValueError(f"Unmapped ARPAbet phone {raw!r}")
    return phone


def broad(phone):
    """Collapse DX to T for PER comparability with earlier JIBO results."""
    return "T" if phone == "DX" else phone


def same_phone(expected, heard):
    """Accept flap for canonical T/D and a rhotic vowel for canonical R."""
    return (heard == expected or (heard == "DX" and expected in ("T", "D"))
            or (heard == "ER" and expected == "R"))


STOPS = frozenset("P B T D K G".split())
FRICATIVES = frozenset("F V TH DH S Z SH ZH HH".split())
AFFRICATES = frozenset("CH JH".split())
VOICE_PAIRS = {frozenset(p) for p in (("P", "B"), ("T", "D"), ("K", "G"), ("F", "V"), ("S", "Z"),
                                       ("SH", "ZH"), ("CH", "JH"), ("TH", "DH"))}


def pattern(expected, heard):
    """Name a common developmental error pattern for an expected->heard pair, or None."""
    if heard is None:
        return "deletion"
    if same_phone(expected, heard):
        return None
    if expected in ("R", "L") and heard in ("W", "Y"):
        return "gliding"
    if expected in ("R", "ER") and heard in ("AH", "UH", "OW", "ER") and expected == "R":
        return "vocalization"
    if expected == "L" and heard in ("UH", "OW", "UW"):
        return "vocalization"
    if (expected, heard) in (("K", "T"), ("G", "D"), ("NG", "N"), ("K", "DX"), ("G", "DX"),
                             ("K", "D"), ("G", "T")):
        return "fronting"
    if (expected, heard) in (("SH", "S"), ("ZH", "Z"), ("CH", "TS"), ("SH", "TH")):
        return "fronting" if heard != "TH" else "lisp_interdental"
    if (expected, heard) in (("S", "TH"), ("Z", "DH")):
        return "lisp_interdental"
    if (expected, heard) in (("TH", "F"), ("DH", "V")):
        return "th_fronting"
    if (expected, heard) in (("T", "K"), ("D", "G")):
        return "backing"
    if (expected in FRICATIVES - {"HH"} or expected in AFFRICATES) and heard in STOPS | {"DX"}:
        return "stopping"
    if expected in AFFRICATES and heard in ("SH", "ZH", "S", "Z"):
        return "deaffrication"
    if frozenset((expected, heard)) in VOICE_PAIRS or (expected == "D" and heard == "T"):
        return "voicing"
    return None
