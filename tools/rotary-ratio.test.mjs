import { test } from "node:test";
import assert from "node:assert/strict";
import { cycleRatio, NODAL_YEARS, reportedStations, rotaryRatio } from "./rotary-ratio.mjs";

const station = (minorAmplitude, minorPhase) => ({
  floodDirection: 0,
  ebbDirection: 180,
  meanFlow: 0,
  azimuth: 0,
  constituents: [{ name: "M2", amplitude: 2, phase: 0 }],
  minorConstituents: [{ name: "M2", amplitude: minorAmplitude, phase: minorPhase }],
  minorMeanFlow: 0,
});

test("an M2 ellipse's ratio is its minor amplitude over its major", () => {
  const { ratio, along, cross } = rotaryRatio(station(1, 90), 2026);
  assert.ok(Math.abs(ratio - 0.5) < 0.005, `ratio ${ratio}`);
  // The year's nodal factor scales both axes alike.
  assert.ok(Math.abs(cross / along - ratio) < 1e-12);
});

test("an in-phase minor axis rotates a line, it does not open it", () => {
  // Major 2 and minor 1 in phase trace a straight line off the azimuth: the
  // ratio still reads 0.5, because it measures axes, not loops.
  assert.ok(Math.abs(rotaryRatio(station(1, 0), 2026).ratio - 0.5) < 0.005);
});

test("a station with no cross-flow has a ratio of zero", () => {
  assert.equal(rotaryRatio(station(0, 0), 2026).ratio, 0);
});

test("the cycle ratio is the mean of each nodal year's ratio", () => {
  // K1 across the axis and M2 along it take different nodal factors, so the
  // years differ and the mean is not any one year's ratio.
  const diurnal = { ...station(0, 0), minorConstituents: [{ name: "K1", amplitude: 1, phase: 90 }] };
  const { ratio, years } = cycleRatio(diurnal, {});
  // current-charts §10 names these years; the report and the database must agree.
  assert.deepEqual(NODAL_YEARS, [2026, 2032, 2038]);
  assert.ok(Math.max(...years) - Math.min(...years) > 0.01, `years ${years}`);
  assert.ok(Math.abs(ratio - years.reduce((a, b) => a + b) / years.length) < 1e-12);
});

test("the model's nodal formulas reach the predictor", () => {
  const diurnal = { ...station(0, 0), minorConstituents: [{ name: "K1", amplitude: 1, phase: 90 }] };
  const iho = rotaryRatio(diurnal, 2026).ratio;
  const schureman = rotaryRatio(diurnal, 2026, { node_corrections: "schureman" }).ratio;
  assert.notEqual(schureman.toFixed(6), iho.toFixed(6));
});

test("every reported station predicts with its database model", async () => {
  const reported = await reportedStations();
  assert.ok(reported.length > 0);
  for (const { station, model } of reported) {
    // The app predicts NOAA currents with Schureman's formulas; the engine's
    // default is IHO's, so this fails if the model stops reaching the report.
    assert.equal(model.node_corrections, "schureman", station.id);
  }
});
