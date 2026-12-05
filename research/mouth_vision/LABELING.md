# Manual visual labels: protocol

Labeller: the Cadence vision agent (Claude Opus 5.5), viewing contact sheets of 128×128 mouth
crops shown at 144 px, 48 per sheet. Definitions were written before labelling began.
Crops are single frames; the labeller sees no audio, transcript, phone or talker split while
labelling (sheets are shuffled across talkers and phone classes).

Each crop gets a code made of the letters for every label that is **clearly visible**, `-` for
none, `X` when the crop isn't a usable mouth view (blur, cut off, not a mouth). A `?` after a
letter marks that label as uncertain (masked in training and evaluation). Letters not written
are "not visible".

| Letter | Label | Visible when |
| --- | --- | --- |
| `U` | `teeth_upper_visible` | Any upper-tooth enamel is visible between the lips. |
| `L` | `teeth_lower_visible` | Any lower-tooth enamel is visible. |
| `T` | `tongue_visible` | Tongue tissue is visible anywhere in the mouth opening (pink/red surface distinct from lips and dark cavity), including protruding. |
| `B` | `tongue_between_teeth` | The tongue tip is visibly between the upper and lower teeth edges or past them (interdental / protruded), as for "th". Implies `T`. |
| `F` | `lower_lip_under_upper_teeth` | The lower lip is raised and tucked against or under the upper front teeth (labiodental, as for "f"/"v"). Upper teeth are usually visible above it. |
| `C` | `lips_closed` | Upper and lower lips are in contact along the middle; no opening or dark gap between them. |
| `R` | `lips_rounded` | Lips are pushed forward and narrowed, corners drawn in, opening small and roughly circular ("oo"/"w"). |

Notes:
- `C` excludes `U`, `L`, `T`, `B`; `F` usually excludes `C`.
- Dark cavity alone is not tongue. A tongue far back and in shadow is not "visible".
- A thin line of lip-tooth contact with no enamel visible is not `U`.
- These describe what the image shows, not what sound the person made or whether it was right.

Output files: `work/cadence-rebuild-20261204/vision/labels/sheet-NNN.txt`, one line per cell:
`<cell>\t<code>`; joined to crops via the sheet index TSV.

## Pass 2 (focused, after pass 1)

Pass 1 produced only 1 confident `F` and 6 confident `B` in 3,216 crops. A calibration look at
**train-split** F/V and TH crops (test and val crops were not inspected with their phones) showed:
- TH frames in Lombard GRID rarely show the tongue between the teeth ("with" coarticulates into
  the next word; "three" mostly shows teeth only). Few `B` positives is a property of the data.
- The labiodental posture in this frontal view looks like **upper teeth resting on a raised lower
  lip with no dark gap between them, lower teeth hidden**. Pass 1 under-called it as plain `U`.

Pass 2 re-showed, shuffled and without phone or split information:
- every crop whose pass-1 code had `U` without a confident `L`, or any `F` (1,031 crops), asking
  only `F` with the refined definition: *the lower lip is raised so its top/inner surface touches
  the edges of the upper front teeth; upper teeth visible above; no dark gap between upper teeth
  and lower lip; lower teeth hidden*;
- every crop with any `T`/`B` in pass 1 (151 crops), asking only `B`.

The pass-2 answer replaces the pass-1 `F` (resp. `B`) value for those crops; other crops keep
pass-1 `F`/`B` = absent (they showed lower teeth, closed lips, or no teeth, which excludes the
posture as defined). Rounding (`R`) was not relabelled: from one frontal frame it is genuinely
ambiguous; see RESULTS.md.
