"""CMUdict canonical pronunciations and canonical-vs-actual phone alignment."""
from functools import lru_cache
import itertools
from pathlib import Path

from .phones import CONSONANTS, VOWELS, normalize_arpabet, same_phone

REPO = Path(__file__).resolve().parents[2]
CMUDICT = REPO / "work/consumer-app-20261002/library/cmudict.dict"

# Function words: CMUdict citation forms differ a lot from connected speech, so
# the primary MDD benchmark excludes their consonants (reported separately).
FUNCTION_WORDS = frozenset("""a an the and or but if of to in on at by for from with as is am are was were be
been it its it's i i'm you your he she we they them their his her my me us our this that that's these those
there then than so do does did don't not no yes can can't will would could should just like because what
when where who how all some any have has had got get gonna wanna um uh oh okay ok""".split())

LETTER_WORDS = {chr(c) for c in range(ord("a"), ord("z") + 1)}


@lru_cache(maxsize=1)
def cmudict():
    entries = {}
    for line in CMUDICT.read_text(encoding="latin-1").splitlines():
        if not line or line.startswith(";;;"):
            continue
        parts = line.split("#")[0].split()
        word = parts[0].lower()
        if "(" in word:
            word = word[:word.index("(")]
        try:
            phones = tuple(normalize_arpabet(p) for p in parts[1:])
        except ValueError:
            continue
        entries.setdefault(word, [])
        if phones not in entries[word]:
            entries[word].append(phones)
    return entries


def pronunciations(word):
    return cmudict().get(word.lower())


def sub_cost(a, b):
    if same_phone(a, b):
        return 0.0
    a_vowel, b_vowel = a in VOWELS, b in VOWELS
    if a_vowel != b_vowel:
        return 1.6  # discourage consonant<->vowel pairing
    return 1.0


def align(canonical, actual, ins_cost=1.0, del_cost=1.0):
    """Weighted Levenshtein alignment. Returns list of (canon_index|None, actual_index|None)."""
    n, m = len(canonical), len(actual)
    cost = [[0.0] * (m + 1) for _ in range(n + 1)]
    back = [[None] * (m + 1) for _ in range(n + 1)]
    for i in range(1, n + 1):
        cost[i][0], back[i][0] = i * del_cost, "D"
    for j in range(1, m + 1):
        cost[0][j], back[0][j] = j * ins_cost, "I"
    for i in range(1, n + 1):
        for j in range(1, m + 1):
            options = (
                (cost[i - 1][j - 1] + sub_cost(canonical[i - 1], actual[j - 1]), "S"),
                (cost[i - 1][j] + del_cost, "D"),
                (cost[i][j - 1] + ins_cost, "I"),
            )
            cost[i][j], back[i][j] = min(options, key=lambda o: o[0])
    pairs, i, j = [], n, m
    while i > 0 or j > 0:
        step = back[i][j]
        if step == "S":
            pairs.append((i - 1, j - 1)); i -= 1; j -= 1
        elif step == "D":
            pairs.append((i - 1, None)); i -= 1
        else:
            pairs.append((None, j - 1)); j -= 1
    return pairs[::-1], cost[n][m]


def edit_distance(a, b):
    return align(a, b)[1]


def target_labels(canonical, actual):
    """Per canonical position: ('correct'|'substitution'|'deletion', heard phone or None)."""
    pairs, _ = align(canonical, actual)
    labels = [None] * len(canonical)
    for ci, ai in pairs:
        if ci is None:
            continue
        if ai is None:
            labels[ci] = ("deletion", None)
        elif same_phone(canonical[ci], actual[ai]):
            labels[ci] = ("correct", actual[ai])
        else:
            labels[ci] = ("substitution", actual[ai])
    return labels


def canonical_for(words, actual_words):
    """Choose CMUdict variants. Returns (phones, word_index_per_phone) or None if OOV.

    If the actual transcript has the same number of words, choose per-word variants
    closest to each produced word; otherwise choose closest to the whole utterance.
    """
    options = []
    for word in words:
        prons = pronunciations(word)
        if not prons:
            return None
        options.append(prons)
    if actual_words is not None and len(actual_words) == len(words):
        chosen = [min(opts, key=lambda p: edit_distance(p, aw)) for opts, aw in zip(options, actual_words)]
    else:
        flat_actual = [p for w in (actual_words or []) for p in w]
        chosen = [opts[0] for opts in options]
        if len(options) <= 6 and all(len(o) <= 4 for o in options):
            best = min(itertools.product(*options),
                       key=lambda combo: edit_distance([p for w in combo for p in w], flat_actual))
            chosen = list(best)
        else:
            for k, opts in enumerate(options):
                def score(p):
                    trial = chosen[:k] + [p] + chosen[k + 1:]
                    return edit_distance([x for w in trial for x in w], flat_actual)
                chosen[k] = min(opts, key=score)
    phones, owners = [], []
    for k, pron in enumerate(chosen):
        phones.extend(pron)
        owners.extend([k] * len(pron))
    return phones, owners


def is_consonant(phone):
    return phone in CONSONANTS
