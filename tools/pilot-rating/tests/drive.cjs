// End-to-end check for the rating page. Needs the `playwright` package; nothing is installed
// into the repo. From a scratch folder:
//   npm i playwright@1.57.0
//   NODE_PATH=<scratch>/node_modules node tools/pilot-rating/tests/drive.cjs [chrome|chromium|firefox|webkit]
// "chrome" (default) uses the installed Google Chrome, so no browser download is needed.
// Screenshots go to work/cadence-rebuild-20261204/pilot/screens/ (only for the chrome run).
"use strict";
const fs = require("node:fs");
const path = require("node:path");
const assert = require("node:assert/strict");
const { chromium, firefox, webkit } = require("playwright");

const ROOT = path.resolve(__dirname, "..");
const REPO = path.resolve(ROOT, "../..");
const PAGE = "file://" + path.join(ROOT, "index.html");
const FIX = path.join(ROOT, "fixtures");
const SHOTS = path.join(REPO, "work/cadence-rebuild-20261204/pilot/screens");
const which = process.argv[2] || "chrome";
const shoot = which === "chrome";
const OUT = fs.mkdtempSync(path.join(require("node:os").tmpdir(), "pilot-rating-"));

const privatePlan = JSON.parse(fs.readFileSync(path.join(FIX, "plan-primary.json")));
const listening = path.join(FIX, "listening-" + privatePlan.plan_id);
const plan = JSON.parse(fs.readFileSync(path.join(listening, "listening.json")));
const hash = bytes => require("node:crypto").createHash("sha256").update(bytes).digest("hex");
function variant(name, mutate, rebind = false) {
  const dir = path.join(OUT, name);
  fs.cpSync(listening, dir, {recursive:true});
  const manifest = structuredClone(plan);
  mutate(dir, manifest);
  if (rebind) manifest.plan_id = manifest.rater_role + "-123-" + "0".repeat(64) + "-" + hash(JSON.stringify([manifest.rater_role, manifest.items.map(i =>
    [i.item_id,i.word,i.pronunciation,i.target_index,i.target_phone,i.sha256])]));
  fs.writeFileSync(path.join(dir,"listening.json"), JSON.stringify(manifest));
  return dir;
}
const RATER = "SLP-TEST";
const SECRET_STRINGS = ["P-7F3K", "P-M2QX", "natural", "enriched", "stratum", "-v1-", "sampling"];

// What the test presses for item i, and what the export must then contain.
function planFor(i) {
  switch (i % 6) {
    case 0: return { keys: ["1"], expect: { usable: true, verdict: "correct", word_said: "as_prompted", confidence: "sure", heard_ipa: null } };
    case 1: return { keys: ["2", "i", { type: "ɬ" }], enterFromField: true, expect: { usable: true, verdict: "distortion", word_said: "as_prompted", confidence: "sure", heard_ipa: "ɬ" } };
    case 2: return { keys: ["3", "u", "i", { type: "θ" }, "Escape"], expect: { usable: true, verdict: "substitution", word_said: "as_prompted", confidence: "unsure", heard_ipa: "θ" } };
    case 3: return { keys: ["4"], expect: { usable: true, verdict: "omission", word_said: "as_prompted", confidence: "sure", heard_ipa: null } };
    case 4: return { keys: ["0"], expect: { usable: false, verdict: null, word_said: "unclear", confidence: "sure", heard_ipa: null } };
    default: return { keys: ["5", "d", "n", { type: "said a different word, \"moon\"" }], enterFromField: true, expect: { usable: true, verdict: null, word_said: "different_word", confidence: "sure", heard_ipa: null, notes: "said a different word, \"moon\"" } };
  }
}

function validateRatings(doc) {
  const iso = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z$/;
  assert.equal(doc.schema, "cadence-pilot-ratings/1.1");
  assert.equal(doc.plan_id, plan.plan_id);
  assert.equal(doc.rater_id, RATER);
  assert.equal(doc.rater_role, plan.rater_role);
  assert.equal(doc.blinded, true);
  assert.match(doc.started_at, iso);
  const keys = ["item_id", "play_attempted", "usable", "word_said", "verdict", "heard_ipa", "confidence", "notes", "rated_at", "plays"];
  assert.deepEqual(Object.keys(doc).sort(), ["blinded", "items", "plan_id", "rater_id", "rater_role", "schema", "started_at"]);
  assert.ok(Array.isArray(doc.items));
  const byId = new Map(plan.items.map((it) => [it.item_id, it]));
  const seen = new Set();
  for (const it of doc.items) {
    assert.deepEqual(Object.keys(it).sort(), [...keys].sort(), `fields of ${it.item_id}`);
    const p = byId.get(it.item_id);
    assert.ok(p, `${it.item_id} is in the plan`);
    assert.ok(!seen.has(it.item_id), `${it.item_id} unique`); seen.add(it.item_id);
    assert.equal(it.play_attempted, true);
    assert.equal(typeof it.usable, "boolean");
    assert.ok(["as_prompted", "different_word", "unclear"].includes(it.word_said));
    assert.ok([null, "correct", "distortion", "substitution", "omission"].includes(it.verdict));
    if (!it.usable) assert.equal(it.verdict, null, "unusable means verdict null");
    else if (it.word_said === "as_prompted") assert.notEqual(it.verdict, null);
    assert.ok(it.heard_ipa === null || (typeof it.heard_ipa === "string" && it.heard_ipa.length > 0));
    assert.ok(["sure", "unsure"].includes(it.confidence));
    assert.equal(typeof it.notes, "string");
    assert.match(it.rated_at, iso);
    assert.ok(Number.isInteger(it.plays) && it.plays >= 0);
  }
  // Plan order is preserved.
  const order = plan.items.map((x) => x.item_id).filter((id) => seen.has(id));
  assert.deepEqual(doc.items.map((x) => x.item_id), order);
}

async function loadFixture(page, dir, bad = false) {
  await page.setInputFiles("#folderInput", dir);
  await page.waitForFunction(bad => {
    const text = document.getElementById("folderStatus").textContent;
    return bad ? text === "Folder check failed" : text.includes("verified");
  }, bad);
}
async function listen(page) {
  await page.locator("#audio").evaluate(a => { a.playbackRate = 3; });
  const plays = Number(await page.locator("#playInfo b").innerText());
  await page.keyboard.press("r");
  await page.waitForFunction(n => Number(document.querySelector("#playInfo b").textContent) > n, plays);
}
async function rateCurrent(page, i) {
  const step = planFor(i);
  await listen(page);
  await page.keyboard.press(i % 6 === 4 ? "c" : "a");
  await page.keyboard.press("s");
  for (const k of step.keys) {
    if (typeof k === "string") await page.keyboard.press(k);
    else await page.keyboard.insertText(k.type);
  }
  await page.keyboard.press("Enter");
}

async function blindCheck(page) {
  const text = await page.evaluate(() => document.body.innerText);
  for (const s of SECRET_STRINGS) assert.ok(!text.includes(s), `rating screen must not show "${s}"`);
}

async function mutedContext(browser) {
  const context = await browser.newContext({viewport: {width:1440, height:900}, acceptDownloads:true, colorScheme:"light"});
  await context.addInitScript(() => {
    const play = HTMLMediaElement.prototype.play;
    HTMLMediaElement.prototype.play = function() {
      this.muted = true;
      this.volume = 0;
      if (!this.muted || this.volume !== 0) throw Error("Test player mute failed");
      return play.call(this);
    };
    // The page decodes waves with OfflineAudioContext. Never allow live Web Audio output.
    window.AudioContext = window.webkitAudioContext = class { constructor() { throw Error("Live audio disabled in tests"); } };
  });
  return context;
}

(async () => {
  const launcher = { chrome: chromium, chromium, firefox, webkit }[which];
  const opts = which === "chrome" ? { channel: "chrome", args: ["--mute-audio", "--autoplay-policy=no-user-gesture-required"] } : which === "chromium" ? { args: ["--mute-audio", "--autoplay-policy=no-user-gesture-required"] } : {};
  const browser = await launcher.launch({headless: true, ...opts});
  const context = await mutedContext(browser);
  const page = await context.newPage();
  const errors = [];
  page.on("pageerror", (e) => errors.push(String(e)));
  page.on("console", (m) => { if (m.type() === "error") errors.push(m.text()); });
  const requests = [];
  page.on("request", (r) => { if (!/^(file|blob|data):/.test(r.url())) requests.push(r.url()); });
  if (shoot) fs.mkdirSync(SHOTS, { recursive: true });
  const shot = async (name, opts = {}) => { if (shoot) await page.screenshot({ path: path.join(SHOTS, `rating-${name}.png`), ...opts }); };

  await page.goto(PAGE);

  await page.fill("#raterId", RATER);
  await page.uncheck("#autoplay");
  const invalidCases = [
    ["missing", (d,m) => fs.unlinkSync(path.join(d,m.items[0].item_id + ".wav")), /Missing recording/],
    ["modified", (d,m) => fs.copyFileSync(path.join(d,m.items[1].item_id + ".wav"),path.join(d,m.items[0].item_id + ".wav")), /Recording differs/],
    ["extra", d => fs.writeFileSync(path.join(d,"P-7F3K-v1-extra.wav"),"extra"), /outside the listening plan/],
    ["target", (_,m) => {m.items[0].word = "altered";}, /differ from the frozen plan/],
    ["index", (_,m) => {m.items[0].target_index = -1;}, /invalid or repeated/],
    ["duplicate", (_,m) => {m.items[1].item_id = m.items[0].item_id;}, /invalid or repeated/],
    ["schema", (_,m) => {m.schema = "P-7F3K";}, /unsupported schema/],
  ];
  for (const [name,mutate,expected] of invalidCases) {
    await loadFixture(page, variant(name,mutate), true);
    assert.match(await page.locator("#report").innerText(), expected);
    assert.ok(await page.locator("#startBtn").isDisabled());
    await blindCheck(page);
  }
  await shot("problems-light", {fullPage:true});
  console.log("Closed inventory, metadata and WAV hashes, schema and blind diagnostics passed");

  await loadFixture(page, listening);
  assert.equal(await page.locator("#planStatus").innerText(), plan.plan_id);
  await shot("setup-light", { fullPage: true });
  await page.click("#startBtn");
  await page.waitForSelector("#rateView:not([hidden])");
  await blindCheck(page);

  assert.equal(await page.locator('#wordOpts [aria-checked="true"], #confOpts [aria-checked="true"]').count(), 0);
  await page.keyboard.press("d");
  await page.reload();
  await loadFixture(page,listening);
  await page.click("#startBtn");
  assert.ok(await page.locator('#wordOpts [data-value="different_word"][aria-checked="true"]').count());
  await page.keyboard.press("s");
  await page.keyboard.press("1");
  await page.keyboard.press("Enter");
  assert.match(await page.locator("#itemState").innerText(), /Not rated/);
  await page.keyboard.press("0");
  assert.match(await page.locator("#itemState").innerText(), /Not rated/);
  await page.keyboard.press("r");
  await page.waitForFunction(() => document.querySelector("#audio").currentTime > 0.05);
  await page.keyboard.press("Space");
  assert.equal(await page.locator("#playInfo b").innerText(),"0");
  assert.match(await page.locator("#itemState").innerText(), /^Rated/);
  const [partialDownload] = await Promise.all([page.waitForEvent("download"), page.click("#exportJson")]);
  const partial = JSON.parse(fs.readFileSync(await partialDownload.path())).items[0];
  assert.equal(partial.play_attempted, true);
  assert.equal(partial.plays, 0);
  assert.equal(partial.usable, false);
  await page.keyboard.press("1");
  assert.match(await page.locator("#itemState").innerText(), /Not rated/);
  // Finishing playback from the middle is still a partial listen.
  await page.locator("#waveWrap").click();
  await page.waitForFunction(() => document.querySelector("#audio").ended);
  assert.equal(await page.locator("#playInfo b").innerText(), "0");
  const original = await page.locator("#audio").getAttribute("src");
  await page.keyboard.press("r");
  await page.click("#toSetup");
  const switched = variant("second", (dir,m) => {
    m.rater_role = "second";
    const [first, second] = m.items;
    fs.copyFileSync(path.join(dir,second.item_id+".wav"),path.join(dir,first.item_id+".wav"));
    m.items[0] = {...second,item_id:first.item_id};
  },true);
  await loadFixture(page,switched);
  await page.click("#startBtn");
  assert.notEqual(original, await page.locator("#audio").getAttribute("src"));
  await page.waitForFunction(() => Number.isFinite(document.querySelector("#audio").duration));
  const secondBytes = fs.readFileSync(path.join(switched,"R0001.wav"));
  assert.ok(Math.abs(await page.locator("#audio").evaluate(a => a.duration) - (secondBytes.length-44)/32000) < .002);
  await page.waitForTimeout(800);
  assert.equal(await page.locator("#playInfo b").innerText(),"0");
  await page.click("#toSetup");
  const broken = variant("broken", (dir,m) => {
    const bytes = Buffer.from("cannot decode this as audio");
    fs.writeFileSync(path.join(dir,"R0001.wav"),bytes);
    m.items[0].sha256 = hash(bytes);
  },true);
  await loadFixture(page,broken);
  await page.click("#startBtn");
  for (const key of ["r","0","c","s","Enter"]) await page.keyboard.press(key);
  await page.waitForTimeout(500);
  assert.match(await page.locator("#itemState").innerText(), /Not rated/);
  await page.click("#toSetup");
  assert.ok(await page.locator("#raterId").evaluate(e => e.readOnly));
  assert.equal(await page.locator("#setupView button").filter({hasText:"Export"}).count(),0);
  await loadFixture(page,listening);
  await page.click("#startBtn");
  console.log("Explicit choices, partial autosave, interrupted and failed playback, profile isolation and same-ID plan switching passed");

  const N = plan.items.length;
  const half = Math.floor(N / 2);
  for (let i = 0; i < half; i++) {
    await rateCurrent(page, i);
    if (i === 2) await shot("progress-light");
  }
  // Show a substitution with IPA for the screenshot, then step forward again.
  assert.match(await page.locator("#progressText").innerText(), new RegExp(`${half} of ${N}`));
  await page.keyboard.press("ArrowLeft");
  await page.keyboard.press("ArrowLeft");
  await page.keyboard.press("ArrowLeft");
  await page.keyboard.press("ArrowLeft");
  await page.waitForTimeout(150);
  await shot("item-light");
  await page.emulateMedia({ colorScheme: "dark" });
  await page.waitForTimeout(150);
  await shot("item-dark");
  await page.emulateMedia({ colorScheme: "light" });

  // 3. Reload: autosave must bring everything back.
  await page.reload();
  await loadFixture(page, listening);
  assert.match(await page.locator("#report").innerText(), new RegExp(`Resuming: ${half} items already rated`));
  assert.equal(await page.locator("#startBtn").innerText(), "Resume rating");
  await page.click("#startBtn");
  await page.waitForSelector("#rateView:not([hidden])");
  assert.match(await page.locator("#progressText").innerText(), new RegExp(`${half} of ${N} rated`));
  assert.match(await page.locator("#itemPos").innerText(), new RegExp(`Item ${half + 1} of ${N}`));
  // Previous item kept its answer.
  await page.keyboard.press("ArrowLeft");
  const prevExpect = planFor(half - 1).expect;
  const checked = await page.locator('#verdictOpts [aria-checked="true"]').getAttribute("data-value");
  assert.equal(checked, prevExpect.usable ? (prevExpect.verdict || "__no_verdict") : "__unusable");
  await page.keyboard.press("ArrowRight");
  console.log("autosave ok");

  for (let i = half; i < N; i++) await rateCurrent(page, i);
  await page.waitForSelector("#doneView:not([hidden])");
  await shot("done-light");

  // 4. Export JSON and CSV.
  const [dl] = await Promise.all([page.waitForEvent("download"), page.click("#doneExport")]);
  const jsonPath = path.join(OUT, dl.suggestedFilename());
  await dl.saveAs(jsonPath);
  const [dl2] = await Promise.all([page.waitForEvent("download"), page.click("#doneCsv")]);
  const csvPath = path.join(OUT, dl2.suggestedFilename());
  await dl2.saveAs(csvPath);
  const doc = JSON.parse(fs.readFileSync(jsonPath, "utf8"));
  validateRatings(doc);
  assert.equal(doc.items.length, N, "every item exported");
  const order = plan.items.map((x) => x.item_id);
  for (const it of doc.items) {
    const want = planFor(order.indexOf(it.item_id)).expect;
    for (const [k, v] of Object.entries(want)) assert.deepEqual(it[k], v, `${it.item_id}.${k}`);
    assert.ok(it.plays === 1, `${it.item_id} plays counted (${it.plays})`);
  }
  const csv = fs.readFileSync(csvPath, "utf8");
  const csvLines = csv.trim().split(/\r\n/);
  assert.equal(csvLines.length, N + 1, "CSV: header + one row per item");
  assert.ok(csvLines[0].replace(/^\ufeff/, "").startsWith("item_id,play_attempted,usable,word_said,verdict"));
  console.log(`export ok: ${path.basename(jsonPath)} (${doc.items.length} items), ${path.basename(csvPath)}`);

  // 5. Dark theme screenshots of setup and done.
  await page.emulateMedia({ colorScheme: "dark" });
  await page.waitForSelector("#toast.show", {state:"hidden"});
  await shot("done-dark");
  await page.click("#toSetup");
  await page.waitForSelector("#setupView:not([hidden])");
  await shot("setup-dark", { fullPage: true });
  await page.emulateMedia({ colorScheme: "light" });

  // 6. Practice round uses synthetic audio and saves nothing.
  const keysBefore = await page.evaluate(() => Object.keys(localStorage).sort().join("|"));
  await page.click("#practiceBtn");
  await page.waitForSelector("#rateView:not([hidden])");
  assert.ok(await page.locator("#practiceFlag").isVisible());
  await listen(page);
  await page.keyboard.press("a");
  await page.keyboard.press("s");
  await page.keyboard.press("3");
  await page.keyboard.press("i");
  await page.keyboard.insertText("ʃ");
  await page.keyboard.press("Escape");
  await page.waitForTimeout(150);
  await shot("practice-light");
  await page.keyboard.press("Enter");
  for (let i = 1; i < 5; i++) await rateCurrent(page, i);
  await page.waitForSelector("#doneView:not([hidden])");
  assert.match(await page.locator("#doneTitle").innerText(), /Practice finished/);
  const keysAfter = await page.evaluate(() => Object.keys(localStorage).sort().join("|"));
  assert.equal(keysAfter, keysBefore, "practice wrote nothing to storage");
  console.log("practice ok");

  // 7. Narrow window and dark problem report.
  await page.setViewportSize({ width: 960, height: 900 });
  await page.reload();
  await loadFixture(page, listening);
  await page.click("#startBtn");
  await page.waitForSelector("#rateView:not([hidden])");
  await page.keyboard.press("2");
  await shot("narrow-light", { fullPage: true });
  await page.emulateMedia({ colorScheme: "dark" });
  await page.setViewportSize({ width: 1440, height: 900 });
  await page.reload();
  await loadFixture(page,path.join(OUT,"missing"),true);
  await shot("problems-dark", { fullPage: true });

  assert.deepEqual(requests, [], "no network requests");
  assert.deepEqual(errors, [], "no page errors");
  const {execFileSync} = require("node:child_process");
  const secondPrivate = path.join(OUT, "second.json");
  const bundles = path.join(FIX,"bundles");
  execFileSync("python", ["-m","research.cadence_model.pilot_plan",bundles,secondPrivate,
    "--primary-ratings",jsonPath,"--rehearsal"], {cwd:REPO});
  const second = JSON.parse(fs.readFileSync(secondPrivate));
  const secondContext = await mutedContext(browser);
  const secondPage = await secondContext.newPage();
  await secondPage.goto(PAGE);
  assert.equal(await secondPage.inputValue("#raterId"), "");
  await secondPage.fill("#raterId","SLP-SECOND");
  await secondPage.uncheck("#autoplay");
  await loadFixture(secondPage,path.join(OUT,"listening-" + second.plan_id));
  await secondPage.click("#startBtn");
  for (let i=0; i<second.items.length; i++) await rateCurrent(secondPage,i);
  const [secondDownload] = await Promise.all([secondPage.waitForEvent("download"), secondPage.click("#doneExport")]);
  const secondPath = path.join(OUT, "second-ratings.json");
  await secondDownload.saveAs(secondPath);
  execFileSync("python", ["-c", [
    "from research.cadence_model.pilot_plan import bind",
    "from research.cadence_model.pilot_schema import load",
    "import sys",
    "bind(load(sys.argv[1]), load(sys.argv[2]))"
  ].join("\n"), secondPrivate, secondPath], {cwd:REPO});
  console.log(`Production planner and evaluation join accepted primary (${N}) and second (${second.items.length}) browser exports`);
  await browser.close();
  console.log(`PASS (${which}); downloads in ${OUT}`);
})().catch((e) => { console.error(e); process.exit(1); });
