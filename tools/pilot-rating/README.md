# Cadence pilot rating

Open `index.html` from disk in a desktop browser. The page plays local recordings, saves answers in browser storage, and exports ratings. It makes no network requests.

## Set up a session

1. Use your own protected computer account or browser profile. Enter the rater ID assigned by the study lead. Starting your first session binds this profile to that ID. A rater ID is a label, not a password.
2. Choose the listening folder supplied for your assignment. It contains `listening.json` and one WAV per opaque item ID. Keep the folder intact. The page checks the prompt metadata, item order, inventory and SHA-256 of each WAV. A failed check blocks the entire session. Tell the lead the error displayed.
3. Compare the full plan ID on screen with the ID the lead supplied separately. Start only after they match. Use headphones. The optional five-item practice round uses synthesized tones and noise and saves nothing.

The lead retains the private recording IDs, sampling weights and source manifests. Use separate profiles and keep raters apart from other ratings, recording administration and the word list. Someone familiar with the prompts may recognize guard words or infer a visit from an anchor word.

## Rate an item

Listen from start to finish. Choose what word you heard, how confident you are, and the applicable target judgment. Each item starts blank. For a usable different or unclear word choose **No target verdict**. For no speech, cut-off speech or noise, choose **Not usable** after listening. You may stop an unusable recording early. A file or player failure requires help from the lead.

| Keys | Action |
| --- | --- |
| Space / R | Play or stop / replay from the start |
| 1 / 2 / 3 / 4 | Correct / distortion / substitution / omission for the prompted target |
| 5 / 0 | Usable without a target verdict / not usable |
| A / D / C | As prompted / different word / unclear |
| S / U | Sure / unsure |
| I / N | Enter optional IPA for distortion or substitution / write a note |
| Esc | Leave the text field |
| Enter | Advance after completing the item |
| ← / → / J | Previous / next / next unrated |
| Ctrl+S or ⌘S | Export current ratings as JSON |

Click the waveform to listen from a particular point. Only uninterrupted plays from the start through the end increment the play count. Partial answers autosave. To resume, reopen the page in the same profile and select the same folder. Private browsing or clearing site data can erase saved work.

**Export ratings** downloads a `cadence-pilot-ratings/1.1` JSON file containing completed items in plan order. Return it through the lead’s approved transfer channel. CSV is available for your records. To edit a completed session or export again, load its listening folder. Browser storage contains answers, not audio.

## Synthetic verification

The fixture contains two fictitious participants, two visits for one participant, synthetic tones and noise, retries, skipped attempts and refused blocks. `fixtures/bundles` and `fixtures/plan-primary.json` are lead-side examples. Only the generated `fixtures/listening-…` directory belongs at the rating station.

From the repository root, regenerate with `node tools/pilot-rating/fixtures/make-fixtures.mjs`. It uses the frozen vocabulary and the production planner’s rehearsal configuration. Browser tests construct malformed copies in a temporary directory. They exercise keyboard ratings, reload, failed and interrupted plays, plan switching, invalid packages, JSON/CSV downloads, a separate second-rater profile and the production rating joins.

Install Playwright in a scratch directory. Run the tests headlessly with media muted, including for WebKit.

```sh
scratch=$(mktemp -d)
npm install --prefix "$scratch" playwright@1.57.0
export NODE_PATH="$scratch/node_modules"
export PLAYWRIGHT_BROWSERS_PATH="$scratch/browsers"
"$scratch/node_modules/.bin/playwright" install webkit
node tools/pilot-rating/tests/drive.cjs chrome
node tools/pilot-rating/tests/drive.cjs webkit
```

Chrome uses the installed Google Chrome and writes the light, dark and narrow-window screenshots under `work/cadence-rebuild-20261204/pilot/screens/`.
