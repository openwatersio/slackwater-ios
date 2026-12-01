/**
 * Report each bundled harmonic current's rotary ratio (current-charts §10):
 * the strongest cross-axis speed its model produces over a calendar year,
 * over the strongest along-axis speed, with that year's nodal corrections,
 * averaged over NODAL_YEARS. slackwater-database publishes the class from the
 * same rule (openwatersio/slackwater-database#463) as `current.rotary`,
 * gen-noaa-currents.mjs carries it into the bundle as `rotary`, and the app
 * reads it there (CurrentStationRecord.isRotary). This report is the evidence
 * behind the cutoff, never the app's class: it predicts from the bundle's
 * three-place values where the database predicts from its stored float32
 * constants, so a record very near the cutoff could class differently here
 * than in the database. rotary-ratio.test.mjs holds the two to agree on the
 * stations §10 names.
 *
 * Reads the shipped records from Resources/currents.json, as
 * gen-noaa-currents.mjs writes them, and each record's constituent
 * definitions and nodal formulas from @slackwater/database, which the app
 * predicts with (CurrentStation.swift). Every station the app lists with
 * minor-axis constants is reported. Left out: a record without them, whose
 * ratio is zero; a subordinate, which reduces from its reference's major-axis
 * events; and a reference-only bin, which the app never lists.
 *
 * Peaks are read from the engine's 10-minute timeline over each UTC year.
 *
 * Run: cd tools && node rotary-ratio.mjs > ratios.tsv (a few minutes)
 */
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { createCurrentPredictor } from "@slackwater/engine";
import { loadStations } from "@slackwater/database";
import { here } from "./bundle.mjs";

/**
 * The ratio of a year's strongest cross-axis speed to its strongest along-axis
 * speed. `model` carries the database record's `constituent_definitions`,
 * `node_corrections` and `node_corrections_latitude`; without it the engine's
 * IHO defaults apply.
 */
export function rotaryRatio(station, year, model = {}) {
  const predictor = createCurrentPredictor(station.constituents, {
    floodDirection: station.floodDirection,
    ebbDirection: station.ebbDirection,
    meanFlow: station.meanFlow,
    minorConstituents: station.minorConstituents,
    minorMeanFlow: station.minorMeanFlow,
    azimuth: station.azimuth,
    nodeCorrections: model.node_corrections,
    latitude: model.node_corrections_latitude,
    definitions: model.constituent_definitions,
  });
  const timeline = predictor.getTimelinePrediction({
    start: new Date(Date.UTC(year, 0, 1)),
    end: new Date(Date.UTC(year + 1, 0, 1)),
  });
  let along = 0;
  let cross = 0;
  for (const point of timeline) {
    along = Math.max(along, Math.abs(point.speed));
    const magnitude = point.magnitude ?? Math.abs(point.speed);
    cross = Math.max(cross, Math.sqrt(Math.max(0, magnitude ** 2 - point.speed ** 2)));
  }
  return { along, cross, ratio: along > 0 ? cross / along : Infinity };
}

/**
 * The rotary ratio's years (current-charts §10): six years apart, close to a
 * third of the 18.6-year nodal cycle, so their mean nearly cancels the
 * cycle's first harmonic. On the 2026 bundle it lands within 0.017 of a
 * seven-year mean over 2026-2044, with no station changing class.
 */
export const NODAL_YEARS = [2026, 2032, 2038];

/** The mean of `rotaryRatio` over NODAL_YEARS, with each year's ratio. */
export function cycleRatio(station, model) {
  const years = NODAL_YEARS.map((year) => rotaryRatio(station, year, model).ratio);
  return { ratio: years.reduce((a, b) => a + b, 0) / years.length, years };
}

/** The shipped stations with minor-axis constants, each with its database model. */
export async function reportedStations() {
  const db = await loadStations();
  const stations = JSON.parse(
    readFileSync(join(here, "..", "Slackwater", "Resources", "currents.json"), "utf8"));
  return stations
    .filter((s) => !s.reference && !s.referenceOnly && s.minorConstituents)
    .map((s) => {
      // A missing record would fall back to the engine's IHO defaults and
      // print a plausible ratio the app would never compute.
      const model = db.byId(s.id);
      if (!model) throw new Error(`${s.id} is not in @slackwater/database; rerun gen-noaa-currents.mjs`);
      return { station: s, model };
    });
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const rows = (await reportedStations())
    .map(({ station, model }) => ({ station, ...cycleRatio(station, model) }))
    .sort((a, b) => b.ratio - a.ratio);
  if (rows.length === 0) throw new Error("no station with minor-axis constants in currents.json");
  console.log(["ratio", ...NODAL_YEARS, "id", "name"].join("\t"));
  for (const { station, ratio, years } of rows) {
    console.log([ratio, ...years].map((r) => r.toFixed(4)).concat(station.id, station.name).join("\t"));
  }
}
