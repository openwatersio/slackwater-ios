/**
 * How far fits made with one engine move under another: the measurement behind
 * keeping an outdated fit in use until it is replaced (docs/chs-data-model.md).
 *
 * Synthetic water at real stations' published constants stands in for CHS's
 * predictions, which can't be stored. Each series is fitted with the older
 * engine's CHS recipe, then predicted with both engines, so the difference is
 * the change a saved fit shows when the app's engine is upgraded.
 *
 * Run: node recipe-drift.mjs <older engine package dir> <newer engine package dir>
 *
 * `npm pack @slackwater/engine@<version>` gets one. Stamp 8f85912ce223 is
 * 1.0.0-beta.11 and earlier; bb3c78ac6991 is 1.0.0-beta.12 to 2.0.0-beta.0.
 */
import { readFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { pathToFileURL } from "node:url";
import { loadStations } from "@slackwater/database";

const load = async (dir) => {
  const { version } = JSON.parse(readFileSync(join(dir, "package.json"), "utf8"));
  return { version, ...(await import(pathToFileURL(resolve(dir, "dist/index.js")))) };
};
const [older, newer] = await Promise.all(process.argv.slice(2, 4).map(load));
const db = await loadStations();
const DAY = 86_400_000;
const end = Date.UTC(2026, 11, 1);
const amplitude = (s, name) => s.harmonic_constituents.find((c) => c.name === name)?.amplitude ?? 0;
const near = db.near({ lon: -123.2, lat: 48.8, maxDistance: 400, maxResults: 4000 }).map(([s]) => s);
const strongest = (stations) => {
  const names = new Set();
  return stations
    .filter((s) => (s.harmonic_constituents?.length ?? 0) > 15)
    .sort((a, b) => amplitude(b, "M2") - amplitude(a, "M2"))
    .filter((s) => !names.has(s.name) && names.add(s.name));
};
/** Closest pairs first, each event used once, so one slack can't stand in for two. */
const pairs = (was, is, limit) => {
  const all = [];
  was.forEach((a, i) => is.forEach((b, j) => {
    const gap = Math.abs(a - b);
    if (gap <= limit) all.push([gap, i, j]);
  }));
  all.sort((a, b) => a[0] - b[0]);
  const left = new Set(), right = new Set();
  return all.filter(([, i, j]) => !left.has(i) && !right.has(j) && left.add(i) && right.add(j));
};
const report = (label, values, unit) => {
  values.sort((a, b) => a - b);
  const at = (p) => values[Math.min(values.length - 1, Math.floor(values.length * p))].toFixed(2);
  console.log(`${label}: n ${values.length}, median ${at(0.5)}, p99 ${at(0.99)}, p99.9 ${at(0.999)}, max ${at(1)} ${unit}`);
};
console.log(`fits from engine ${older.version} (${older.chsCurrentFit.stamp}) under ${newer.version} (${newer.chsCurrentFit.stamp})`);

// The app reads an old fit's phases against the new arguments (translatedLegacyFitPhases), so do the same.
const noon = new Date(end);
const argument = (engine, name) => engine.constituents[name].value(engine.astro(noon));
const turned = ["M3", "S3", "M7"].filter((name) =>
  Math.round((((argument(newer, name) - argument(older, name)) % 360) + 360) % 360) === 180);
if (turned.length) console.log(`phases translated by 180°: ${turned.join(", ")}`);
const read = (engine, constituents) =>
  engine === older ? constituents : constituents.map((c) =>
    turned.includes(c.name) ? { ...c, phase: (c.phase + 180) % 360 } : c);

// Every channel strong enough to plan a passage around, not only the fastest:
// a slow or diurnal reversal turns the same speed change into a longer time.
const shifts = {};
let before = 0, after = 0;
const worst = [];
const currents = strongest(near.filter((s) => s.kind === "current")).filter((s) => amplitude(s, "M2") >= 0.5);
for (const s of currents) {
  const axis = { floodDirection: 0, ebbDirection: 180 };
  const water = newer.createCurrentPredictor(s.harmonic_constituents, { ...axis, nodeCorrections: "schureman" });
  for (const days of older.chsCurrentFit.days) {
    const samples = water
      .getTimelinePrediction({ start: new Date(end - days * DAY), end: new Date(end), timeFidelity: 900 })
      .map((p) => ({ time: p.time, value: p.speed }));
    const fit = older.fit(samples, older.chsCurrentFit.basis);
    const events = (engine) =>
      engine
        .createCurrentPredictor(read(engine, fit.constituents), { ...axis, meanFlow: fit.offset })
        .getEventsPrediction({ start: new Date(end + DAY), end: new Date(end + 270 * DAY) })
        .filter((e) => e.kind === "slack")
        .map((e) => +e.time);
    const was = events(older), is = events(newer);
    before += was.length;
    after += is.length;
    const minutes = pairs(was, is, 3 * 3_600_000).map(([gap]) => gap / 60_000);
    (shifts[days] ??= []).push(...minutes);
    worst.push([Math.max(...minutes), was.length - minutes.length, is.length - minutes.length, days, s.name]);
  }
}
console.log(`${currents.length} current stations`);
for (const [days, minutes] of Object.entries(shifts)) {
  report(`slack shift, ${days}-day fits`, minutes, "min");
  console.log(`  more than 5 min: ${minutes.filter((m) => m > 5).length}`);
}
const matched = Object.values(shifts).reduce((n, minutes) => n + minutes.length, 0);
console.log(`slacks: ${before} before, ${after} after, ${before - matched} gone, ${after - matched} new`);
worst.sort((a, b) => b[0] - a[0] || b[1] - a[1]);
for (const [max, gone, added, days, name] of worst.slice(0, 5))
  console.log(`  ${max.toFixed(1)} min, ${gone} gone, ${added} new: ${name}, ${days} days`);

const heights = [], turns = [];
let lost = 0;
for (const s of strongest(near.filter((s) => s.kind !== "current" && s.type !== "subordinate")).slice(0, 14)) {
  const water = newer.createTidePredictor(s.harmonic_constituents, { nodeCorrections: "schureman" });
  const { days, sampleMinutes, basis } = older.chsTideFit;
  const samples = water
    .getTimelinePrediction({ start: new Date(end - days * DAY), end: new Date(end), timeFidelity: sampleMinutes * 60 })
    .map((p) => ({ time: p.time, value: p.level }));
  const fit = older.fit(samples, basis);
  // A tide fit never expires, so follow it for three years.
  const span = { start: new Date(end + DAY), end: new Date(end + 1096 * DAY) };
  const predict = (engine) => engine.createTidePredictor(read(engine, fit.constituents));
  const was = predict(older).getExtremesPrediction(span), is = predict(newer).getExtremesPrediction(span);
  for (const e of was) {
    const match = is.filter((x) => x.high === e.high).reduce((best, x) =>
      Math.abs(x.time - e.time) < Math.abs(best.time - e.time) ? x : best);
    if (Math.abs(match.time - e.time) > 90 * 60_000) {
      lost++;
      continue;
    }
    heights.push(Math.abs(match.level - e.level) * 100);
    turns.push(Math.abs(match.time - e.time) / 60_000);
  }
}
report("high and low water height", heights, "cm");
report("high and low water time", turns, "min");
console.log(`highs and lows with none within 90 min: ${lost}`);
