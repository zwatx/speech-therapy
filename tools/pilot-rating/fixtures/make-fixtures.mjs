// Rebuild synthetic rehearsal visits and their blind listening folder. No voices.
import { mkdirSync, readFileSync, existsSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

import { execFileSync } from "node:child_process";
const here = dirname(fileURLToPath(import.meta.url));
const RATE = 16000;

// Small deterministic PRNG so the fixture is identical on every run.
function mulberry32(seed) {
  return () => {
    seed |= 0;
    seed = (seed + 0x6d2b79f5) | 0;
    let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

function wav(samples) {
  const data = Buffer.alloc(samples.length * 2);
  samples.forEach((v, i) => data.writeInt16LE(Math.max(-32768, Math.min(32767, Math.round(v * 32767))), i * 2));
  const head = Buffer.alloc(44);
  head.write("RIFF", 0);
  head.writeUInt32LE(36 + data.length, 4);
  head.write("WAVE", 8);
  head.write("fmt ", 12);
  head.writeUInt32LE(16, 16);
  head.writeUInt16LE(1, 20); // PCM
  head.writeUInt16LE(1, 22); // mono
  head.writeUInt32LE(RATE, 24);
  head.writeUInt32LE(RATE * 2, 28);
  head.writeUInt16LE(2, 32);
  head.writeUInt16LE(16, 34);
  head.write("data", 36);
  head.writeUInt32LE(data.length, 40);
  return Buffer.concat([head, data]);
}

// A tone followed by a shaped noise burst: a "word-like" synthetic sound, not speech.
function synth(rand, seconds, { tone = 220, noise = 0.3, level = 0.5 } = {}) {
  const n = Math.round(seconds * RATE);
  const out = new Float32Array(n);
  for (let i = 0; i < n; i++) {
    const t = i / RATE;
    const env = Math.sin(Math.PI * Math.min(1, i / n)) ** 0.6;
    const toneHalf = i < n * 0.55 ? Math.sin(2 * Math.PI * tone * t) * 0.6 : 0;
    const hiss = i >= n * 0.45 ? (rand() * 2 - 1) * noise : 0;
    out[i] = (toneHalf + hiss) * env * level;
  }
  return out;
}

const repo = join(here, "../../..");
const vocabulary = JSON.parse(readFileSync(join(repo, "work/cadence-rebuild-20261204/pilot/wordlist.json")));
const WORDS = Object.fromEntries([...vocabulary.words, ...vocabulary.guard_words, ...vocabulary.anchor_words].map(w => [w.word,w]));
function bundle(root, code, visit, plan, rand) {
  const name = `cadence-pilot-${code}-v${visit}-20261210`;
  const dir = join(root, name);
  mkdirSync(join(dir, "audio"), { recursive: true });
  const write = (id, seconds, opts) => {
    const file = `audio/${id}.wav`;
    writeFileSync(join(dir, file), wav(synth(rand, seconds, opts)));
    return file;
  };
  const blocks = plan.blocks.map((word, b) => {
    const block_id = `B${b + 1}`;
    const attempts = [];
    if (b === 2) return {block_id, kind:"practice", ...WORDS[word], status:"refused", attempts};
    for (let n = 1; n <= 4 + (b === 0 ? 1 : 0); n++) {
      const attempt_id = `${code}-v${visit}-${block_id}-a${n}`;
      // Block 1: attempt 2 was too quiet on device and re-asked (so it has 5 tries).
      // Block 2: attempt 4 skipped (no file).
      if (b === 1 && n === 4) {
        attempts.push({ attempt_id, n, file: null, duration_s: null, status: "skipped" });
        continue;
      }
      const seconds = 0.5 + rand() * 0.2;
      const status = b === 0 && n === 2 ? "retry_unusable" : "recorded";
      const file = write(attempt_id, seconds, { tone: 160 + rand() * 120, noise: 0.2 + rand() * 0.4, level: status === "retry_unusable" ? 0.04 : 0.5 });
      attempts.push({ attempt_id, n, file, duration_s: Number(seconds.toFixed(2)), status });
    }
    return { block_id, kind: "practice", word, ...WORDS[word], status: b === 1 ? "incomplete" : "complete", attempts };
  });
  const g = (i) => `${code}-v${visit}-G${i}`;
  const guards = ["wrong_word", "wrong_word", "quiet_room", "clap"].map((type,i) => {
    const w = vocabulary.guard_words[i % 2];
    return {guard_id:g(i+1), type, prompted_word:w.word, ...pick(w), spoken_word:["moon","bed",null,null][i],
      file:write(g(i+1), 0.55, {tone: i < 2 ? 200 : 0, noise: i === 2 ? 0.01 : 0.5}), status:"recorded"};
  });
  const anchors = [];
  const manifest = {
    schema: "cadence-pilot-export/1",
    study_id: "cadence-sz-pilot-1",
    participant_code: code,
    visit,
    stratum: plan.stratum,
    age_years: plan.age,
    age_band: plan.age <= 8 ? "6-8" : "9-12",
    session_date: "2026-12-10",
    app_build: "synthetic",
    device_model: "iPhone17,1",
    wordlist_id: "sz-pilot-v1",
    visit_plan_id: plan.visitPlan,
    consent: { parent_consent_version: "pc-1", child_assent: true, administered_by: "SLP" },
    blocks,
    guards,
    anchors,
    notes: "Synthetic fixture. Tones and noise only, no voices.",
  };
  writeFileSync(join(dir, "manifest.json"), JSON.stringify(manifest, null, 2));
  return { dir, manifest };
}

function pick(w) {
  return { pronunciation: w.pronunciation, target_index: w.target_index, target_phone: w.target_phone };
}

const rand = mulberry32(1234);
const bundles = join(here, "bundles");
rmSync(bundles, {recursive:true, force:true});
for (const [code, visit, age, stratum] of [["P-7F3K",1,8,"natural"], ["P-7F3K",2,8,"natural"], ["P-M2QX",1,10,"enriched"]]) {
  let hash = 0xcbf29ce484222325n;
  for (const byte of Buffer.from(code)) hash = BigInt.asUintN(64, (hash ^ BigInt(byte)) * 0x100000001b3n);
  const pair = "ABC"[Number(hash % 3n)];
  const blocks = vocabulary.visit_plans.find(p => p.plan_id === pair && p.visit === visit).words;
  bundle(bundles, code, visit, {blocks, visitPlan:pair, age, stratum}, rand);
}

const privatePlan = join(here, "plan-primary.json");
if (existsSync(privatePlan)) {
  const old = JSON.parse(readFileSync(privatePlan));
  if (/^primary-[0-9]+-[0-9a-f]{64}-[0-9a-f]{64}$/.test(old.plan_id))
    rmSync(join(here, "listening-" + old.plan_id), {recursive:true, force:true});
  rmSync(privatePlan);
}
execFileSync("python", ["-m","research.cadence_model.pilot_plan", bundles, privatePlan, "--rehearsal"], {cwd:repo, stdio:"inherit"});
const plan = JSON.parse(readFileSync(privatePlan));
console.log("Built " + plan.items.length + " synthetic rehearsal items.");
