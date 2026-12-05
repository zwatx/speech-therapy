# Cadence pilot rating

Open [`index.html`](index.html) from disk in a desktop browser. It plays local recordings, saves answers in browser storage, and exports ratings with no network requests.

## Set up a session

1. Use your own protected computer account or browser profile and enter the rater ID from the study lead. Your first session binds the profile to that ID (it is a label, not a password).
2. Choose your assignment's listening folder (`listening.json` plus one WAV per opaque item ID) and keep it intact. The page verifies prompt metadata, item order, inventory, and every WAV's SHA-256. Any failure blocks the session; send the displayed error to the lead.
3. Verify the full plan ID on screen matches the one sent separately by the lead, then wear headphones. An optional five-item practice round uses synthesized tones and noise and saves nothing.

The lead keeps the private recording IDs, sampling weights, and source manifests. Use a separate profile for each rater, and keep raters away from other ratings, the recording sessions, and the word list. Someone who knows the prompts may recognize guard words or infer the visit from an anchor word.

## Rate an item

Listen from start to finish. Then choose what word you heard, how confident you are, and the target judgment. Each item starts blank. For a usable different or unclear word, choose **No target verdict**. For no speech, cut-off speech, or noise, choose **Not usable** after listening; you may stop an unusable recording early. A file or player failure needs the lead's help.

| Keys | Action |
| --- | --- |
| Space / R | Play or stop / replay from the start |
| 1 / 2 / 3 / 4 | Correct / distortion / substitution / omission for the prompted target |
| 5 / 0 | Usable without a target verdict / not usable |
| A / D / C | As prompted / different word / unclear |
| S / U | Sure / unsure |
| I / N | Go to the optional IPA field (distortion or substitution) / go to the note field |
| Esc | Leave the text field |
| Enter | Advance after completing the item |
| ← / → / J | Previous / next / next unrated |
| Ctrl+S or ⌘S | Export current ratings as JSON |

Click the waveform to play from a point. Only uninterrupted start-to-end plays increment the play count. Partial answers autosave in browser storage (answers only, no audio); reopen in the same profile and select the same folder to resume. Private browsing or clearing site data can erase saved work.

**Export ratings** downloads a `cadence-pilot-ratings/1.1` JSON file in plan order for return through the lead's approved channel. CSV export is available for your records. Reload the listening folder anytime to edit or export again.

## Synthetic verification

Fixtures include two fictitious participants (two visits for one), synthetic tones and noise, retries, skipped tries, and refused blocks. `fixtures/bundles` and `fixtures/plan-primary.json` are lead-side examples; only `fixtures/listening-…` belongs at a rating station.

From the repository root, regenerate them with `node tools/pilot-rating/fixtures/make-fixtures.mjs`. It uses the frozen vocabulary and the production planner's rehearsal configuration. The browser tests build malformed copies in a temporary directory. They cover keyboard rating, reload, failed and interrupted plays, plan switching, invalid packages, JSON and CSV downloads, a separate second-rater profile, and the production rating joins.

Install Playwright in a scratch directory and run headlessly with media muted (including WebKit):

```sh
scratch=$(mktemp -d)
npm install --prefix "$scratch" playwright@1.57.0
export NODE_PATH="$scratch/node_modules"
export PLAYWRIGHT_BROWSERS_PATH="$scratch/browsers"
"$scratch/node_modules/.bin/playwright" install webkit
node tools/pilot-rating/tests/drive.cjs chrome
node tools/pilot-rating/tests/drive.cjs webkit
```

The `chrome` run uses installed Google Chrome and writes light, dark, and narrow-window screenshots to `work/cadence-rebuild-20261204/pilot/screens/`.
