/**
 * Generate Resources/currents.json and currents.tcdb — every bundled NOAA
 * tidal-current station, as the reviewable JSON and the database the app reads.
 *
 * Source: the NOAA current records in @slackwater/database, the same release
 * gen-tides.mjs reads. The database's own source workspace extracts them from
 * NOAA CO-OPS (public domain) and keeps the reviewed bundle. Every station
 * ships its flood axis; where a harmonic station publishes cross-flow, the
 * database carries its minor-axis constants and the bundle ships them
 * (bundle.mjs minorAxis), so SlackwaterKit reads its set as a vector. A
 * record the database classes rotary (current-charts §10) ships `rotary: true`.
 *
 * Filters, all inherited from slackwater-web's build-currents.mjs, all still
 * load-bearing:
 *   1. Harmonic and subordinate stations (#268). A subordinate has no
 *      constituents: it ships with `reference` and NOAA's six offsets, in the
 *      engine's own field names, for SlackwaterKit's SubordinateStation —
 *      and only if its reference ships too (the 147 whose reference is a
 *      non-primary bin are #269).
 *   2. Primary bin only (id without "@") — one station, one prediction — except
 *      a bin that a shipped subordinate reduces from (#269). That bin ships as
 *      a reference-only record: `referenceOnly: true`, harmonic shape, named
 *      for its surface station, no slug. The app never lists it.
 *   3. At least one non-zero constituent; zero-amplitude ones are dropped.
 * The web's fourth filter — a Salish bounding box — is gone: national IS the
 * scope now, and the extract is US waters throughout.
 *
 * TIMEZONE. The extract carries none. The web hardcoded America/Los_Angeles
 * with a note saying "the bbox is single-zone; add a per-station field only if
 * it widens" — it just widened, from one zone to ten. Resolved by position with
 * `tz-lookup` (build-time devDependency, never shipped): a longitude rule would
 * be wrong at every zone boundary, and a displayed slack time an hour out is
 * the worst kind of quietly wrong.
 *
 * PAIRING (`tideReference`) — was tools/enrich-currents.mjs, folded in here so
 * the file that writes a record also writes its pairing. Two rungs, in order:
 *   1. The database's curated pairing (`current.tide_reference`). Today only
 *      curated CHS gates carry one, so this is the wire-through that picks
 *      curation up the moment it lands for a NOAA gate.
 *   2. Proximity fallback, bounded at the web's own "standing at the station"
 *      threshold: a bundled tide station within 2 km (slackwater-web
 *      src/tides.ts matchQuality — distance wins outright under 2 km). The
 *      current-detail spec §2 requires the association be a data-layer field,
 *      honestly nearby; recording it at build time, at a threshold the web
 *      already codified, keeps it out of UI-guess territory.
 *      ponytail: proximity fallback at 2 km; delete it when the database
 *      curates NOAA pairings.
 *
 * NAMING is the database's: its name, and its context (the provider's own
 * qualifier, else the place it derives) with the dangling preposition
 * stripped ("0.9 nm east of" -> "0.9 nm east"). A station with no context
 * borrows the nearest tide station's region.
 *
 * Run: cd tools && npm install && node gen-tides.mjs && node gen-noaa-currents.mjs
 */
import { readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import tzLookup from "tz-lookup";
import { buildDatabase, loadStations } from "@slackwater/database";
import { here, byNameThenId, undangle, round3, minorAxis, sourceCredits, writeBundle } from "./bundle.mjs";
import { km } from "./geo.mjs";

const db = await loadStations();

const res = join(here, "..", "Slackwater", "Resources");
const NOAA = "noaa/";
const MINUTE = 60;

/**
 * A database record in the extract's own shape, so the filters below read as
 * NOAA describes a station. Its offsets are minutes; the engine's
 * SubordinateStation takes seconds.
 */
function fromDatabase(s) {
  const c = s.current ?? {};
  const o = c.offsets;
  return {
    id: s.id.slice(NOAA.length),
    name: s.name,
    type: o ? "subordinate" : "harmonic",
    latitude: s.latitude,
    longitude: s.longitude,
    floodDirection: c.flood_direction == null ? null : round3(c.flood_direction),
    ebbDirection: c.ebb_direction == null ? null : round3(c.ebb_direction),
    offset: c.mean_flow == null ? undefined : round3(c.mean_flow),
    constituents: (s.harmonic_constituents ?? [])
      .map((k) => ({ name: k.name, amplitude: round3(k.amplitude), phase: round3(k.phase) })),
    // A subordinate is its reference's events, offset; it has no axes of its own.
    ...(!o && minorAxis(c)),
    // The database's rotary class (current-charts §10), true or absent like
    // its own field; the database writes it only on a harmonic record.
    ...(c.rotary && { rotary: true }),
    ...(o && {
      reference: o.reference.slice(NOAA.length),
      slackBeforeFloodOffset: o.slack_before_flood * MINUTE,
      slackBeforeEbbOffset: o.slack_before_ebb * MINUTE,
      floodTimeOffset: o.flood_time * MINUTE,
      ebbTimeOffset: o.ebb_time * MINUTE,
      floodSpeedRatio: round3(o.flood_speed_ratio),
      ebbSpeedRatio: round3(o.ebb_speed_ratio),
    }),
  };
}
const bundle = {
  stations: db.all.filter((s) => s.kind === "current" && s.id.startsWith(NOAA)).map(fromDatabase),
};
const tides = JSON.parse(readFileSync(join(res, "stations.json"), "utf8"));

/** Distance wins outright under this (slackwater-web tides.ts matchQuality). */
const PAIR_KM = 2.0;
/** A current station further than this from any tide gauge is somewhere the
 *  tide network does not reach, and its region line would be a guess. */
const REGION_SANITY_KM = 250;

// Harmonic stations first (#229): a subordinate tide station is a lower
// accuracy class and 302 of them carry a bare state code for a region, so it
// never names a current station's region and only pairs where no harmonic
// gauge is within PAIR_KM — otherwise adding subordinates would have moved 30
// regions and 16 existing pairings.
const harmonic = tides.filter((t) => !t.reference);
const subordinates = tides.filter((t) => t.reference);
const nearestIn = (list, s) =>
  list.reduce((best, t) => {
    const d = km(s, t);
    return best && best.d <= d ? best : { t, d };
  }, null);
const nearestTide = (s) => nearestIn(harmonic, s);

let curated = 0, paired = 0, worstNeighbour = 0, orphaned = 0, undirected = 0;
const isSubordinate = (s) => s.type === "subordinate";
const OFFSETS = ["slackBeforeFloodOffset", "slackBeforeEbbOffset", "floodTimeOffset",
  "ebbTimeOffset", "floodSpeedRatio", "ebbSpeedRatio"];
const directed = (s) => Number.isFinite(s.floodDirection) && Number.isFinite(s.ebbDirection);
// #269: a non-primary bin ships only as the reference of a subordinate that
// itself ships. Reference-only: in the file for the reduction, never a station.
const referencedBins = new Set(
  bundle.stations
    .filter((s) => isSubordinate(s) && directed(s) && s.reference.includes("@"))
    .map((s) => s.reference));
const isReferenceOnly = (s) => s.id.includes("@");
const kept = bundle.stations
  .filter((s) => s.type === "harmonic" || isSubordinate(s))
  .filter((s) => !s.id.includes("@") || referencedBins.has(s.id))
  .filter((s) => isSubordinate(s) || s.constituents.some((c) => c.amplitude > 0))
  // Nine subordinates publish one direction and null for the other; the app
  // draws a set arrow from both, and guessing the reciprocal is a claim about
  // the water nobody made.
  .filter((s) => directed(s) || (undirected++, false))
  .map((s) => {
    const id = `noaa/${s.id}`;
    const near = nearestTide(s);
    // A bin is named for its surface station: same water, same name.
    const named = db.byId(`noaa/${s.id.split("@")[0]}`) ?? db.byId(id);
    const context = undangle(named.context);
    // The neighbour only matters when it names the region. Three subordinates
    // (Rat Islands, Meyers Passage) sit 250-350 km from any harmonic gauge and
    // carry their own context, so their distance is nobody's business.
    if (!context) worstNeighbour = Math.max(worstNeighbour, near.d);
    const out = {
      id,
      name: named.name,
      // Even a derived context outranks the borrowed one: it is closer to this
      // station than its neighbouring gauge, and more specific than that
      // gauge's own label.
      region: context || near.t.region,
      aliases: named.aliases ?? [],
      latitude: s.latitude,
      longitude: s.longitude,
      timezone: tzLookup(s.latitude, s.longitude),
      floodDirection: s.floodDirection,
      ebbDirection: s.ebbDirection,
      meanFlow: s.offset ?? 0,
      constituents: isSubordinate(s) ? [] : s.constituents.filter((c) => c.amplitude > 0),
      ...(s.minorConstituents && {
        minorConstituents: s.minorConstituents,
        minorMeanFlow: s.minorMeanFlow,
        azimuth: s.azimuth,
      }),
      ...(s.rotary && { rotary: true }),
      // Seconds and ratios, exactly as the bundle (and the engine) spell them.
      ...(isSubordinate(s) && {
        reference: `noaa/${s.reference}`,
        ...Object.fromEntries(OFFSETS.map((k) => [k, s[k]])),
      }),
      ...(isReferenceOnly(s) && { referenceOnly: true }),
    };
    if (!isReferenceOnly(s)) {
      const pair = named.current?.tide_reference;
      if (pair && tides.some((t) => t.id === pair)) {
        out.tideReference = pair;
        curated += 1;
      } else if (near.d <= PAIR_KM) {
        out.tideReference = near.t.id;
        paired += 1;
      } else if (nearestIn(subordinates, s)?.d <= PAIR_KM) {
        out.tideReference = nearestIn(subordinates, s).t.id;
        paired += 1;
      }
    }
    return out;
  })
  // (37 station names collide, and locale collation of punctuation varies
  // across ICU builds — hence byNameThenId's codepoint compare.)
  .sort(byNameThenId);
// A subordinate whose reference is not on the device is a dead pin.
const shipped = new Set(kept.filter((s) => !s.reference).map((s) => s.id));
const stations = kept.filter((s) =>
  !s.reference || shipped.has(s.reference) || (orphaned++, false));

const used = new Set(stations.filter((s) => s.reference).map((s) => s.reference));
const unused = stations.filter((s) => s.referenceOnly && !used.has(s.id)).map((s) => s.id);
if (unused.length) {
  throw new Error(`reference-only bins nobody references: ${unused.join(", ")} — a filter was reordered`);
}

if (stations.length < 700) {
  throw new Error(`only ${stations.length} current stations survived the filters — refusing to ship`);
}
if (worstNeighbour > REGION_SANITY_KM) {
  throw new Error(`a current station is ${worstNeighbour.toFixed(0)} km from the nearest tide ` +
    "station — its region line would be a guess; check the extract's extent");
}

const size = writeBundle(join(res, "currents.json"), stations);

/**
 * Resources/currents.tcdb — the stations of currents.json, as the
 * memory-mapped file the app, widget and watch look currents up in by id
 * (#902), as stations.tcdb does for tides (#459). currents.json stays as the
 * reviewable record and as input to gen-slugs and gen-station-index.
 *
 * Each record is the database's own row for its identity and provenance,
 * with everything this generator resolved written over it: display name,
 * region, timezone, pairing, and the constituents, axes, offsets and rotary
 * class exactly as currents.json carries them. Offsets go back to the database's whole
 * minutes. A reference-only bin needs no flag, because its id is the only
 * one with an "@". Quality stays out, as it does for tides.
 */
const rawById = new Map(db.all.map((s) => [s.id, s]));
const databaseVersion = JSON.parse(readFileSync(
  join(here, "node_modules", "@slackwater", "database", "package.json"), "utf8")).version;
const tcdb = buildDatabase(stations.map((s) => ({
  ...rawById.get(s.id),
  name: s.name,
  region: s.region,
  aliases: s.aliases,
  timezone: s.timezone,
  type: s.reference ? "subordinate" : "reference",
  quality: undefined,
  datums: undefined,
  offsets: undefined,
  harmonic_constituents: s.constituents,
  current: {
    flood_direction: s.floodDirection,
    ebb_direction: s.ebbDirection,
    mean_flow: s.meanFlow,
    tide_reference: s.tideReference,
    ...(s.minorConstituents && {
      minor_constituents: s.minorConstituents,
      minor_mean_flow: s.minorMeanFlow,
      azimuth: s.azimuth,
    }),
    ...(s.rotary && { rotary: true }),
    ...(s.reference && {
      offsets: {
        reference: s.reference,
        slack_before_flood: s.slackBeforeFloodOffset / MINUTE,
        slack_before_ebb: s.slackBeforeEbbOffset / MINUTE,
        flood_time: s.floodTimeOffset / MINUTE,
        ebb_time: s.ebbTimeOffset / MINUTE,
        flood_speed_ratio: s.floodSpeedRatio,
        ebb_speed_ratio: s.ebbSpeedRatio,
      },
    }),
  },
})), { version: databaseVersion, credits: await sourceCredits(db.all), constituents: db.constituents });
writeFileSync(join(res, "currents.tcdb"), tcdb);
const subordinateCount = stations.filter((s) => s.reference).length;
const referenceOnlyCount = stations.filter((s) => s.referenceOnly).length;
const binSubordinates = stations.filter((s) => s.reference?.includes("@")).length;
console.log(
  `${stations.length} NOAA current stations (${stations.length - subordinateCount - referenceOnlyCount} harmonic, ` +
  `${subordinateCount} subordinate, ${referenceOnlyCount} reference-only bins serving ${binSubordinates}; ` +
  `${orphaned} orphaned and ${undirected} direction-less subordinates dropped), ${size} ` +
  `(${(tcdb.length / 1024 / 1024).toFixed(2)} MB as tcdb); ` +
  `${curated} curated + ${paired} proximity-paired (<= ${PAIR_KM} km); ` +
  `farthest tide gauge for a region line: ${worstNeighbour.toFixed(0)} km`);
