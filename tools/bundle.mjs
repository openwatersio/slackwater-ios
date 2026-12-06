/** Shared scaffolding for the Resources/*.json generators. Side-effect-free at
 *  import so gen-tides.test.mjs can pull constants without running a generator. */
import { writeFileSync } from "node:fs";
import { dirname } from "node:path";
import { fileURLToPath } from "node:url";
import { attributionWithCredit, loadStations, PROJECT_CREDIT } from "@slackwater/database";

/** tools/ — every generator resolves its paths from here. */
export const here = dirname(fileURLToPath(import.meta.url));

/**
 * Each source's credit line by `source.name`, null where the source needs none:
 * what `buildDatabase` writes every station's notice from. The package
 * publishes each station's finished notice (`attribution`) but not the credit
 * it was assembled from, so this recovers the credit from the notice and
 * throws unless rebuilding the notice from it gives back the same string, for
 * every station of every source.
 */
export async function sourceCredits(stations) {
  const credits = new Map();
  for (const s of stations) {
    if (!s.source) continue;
    const bare = attributionWithCredit(null, s.license);
    let credit = null;
    if (s.attribution !== bare) {
      // The credit sits between the project credit and the licence clauses.
      const tail = bare.slice(PROJECT_CREDIT.length);
      const head = `${PROJECT_CREDIT}. `;
      if (s.attribution.startsWith(head) && s.attribution.endsWith(tail)) {
        credit = s.attribution.slice(head.length, s.attribution.length - tail.length);
      }
      if (credit === null || attributionWithCredit(credit, s.license) !== s.attribution) {
        throw new Error(`${s.id}: no credit rebuilds its attribution`);
      }
    }
    const seen = credits.get(s.source.name);
    if (seen !== undefined && seen !== credit) {
      throw new Error(`${s.source.name}: stations disagree on its credit`);
    }
    credits.set(s.source.name, credit);
  }
  return credits;
}

const CHS = "Canadian Hydrographic Service";
export const isChsKey = (id) =>
  id.startsWith("chs-") || id.startsWith("chs/") || id === "slackwater/1-malibu";
export const stationItemId = (kind, id) =>
  (kind === "current" && !isChsKey(id)) ? `current:${id}` : id;

/** The verified database rename keeps the station and its datum. */
export function chsKeySuccessor(old, station, live) {
  if (station?.legacy_id !== old) return undefined;
  const id = stationItemId(station.kind, station.id);
  return live.has(id) ? { id, datumShiftM: 0 } : undefined;
}

/** Curated records and CHS identities, in the field names the catalog generators read. */
export async function curatedRecords() {
  const db = await loadStations();
  return Object.fromEntries(db.all.filter((s) => s.source?.name === CHS || !s.id.includes("/")).map((s) => {
    const c = s.current ?? {};
    return [s.id, {
      name: s.name,
      context: s.context,
      // The database lists the lowercased name as the first alias; the artifacts never carry it.
      aliases: (s.aliases ?? []).filter((a) => a !== s.name.toLowerCase()),
      position: [s.latitude, s.longitude],
      timezone: s.timezone,
      // "CA-BC" -> "BC"
      province: s.region_code?.split("-")[1],
      provider: s.source?.name === NOAA ? "noaa" : "chs",
      kind: s.kind,
      legacyID: s.legacy_id,
      stationCode: s.chs_station_code,
      live: s.chs_live,
      tideReference: c.tide_reference,
      magnitudeNote: c.magnitude_note,
      chsFit: c.chs_fit,
      ...(c.derived && { derived: {
        reference: c.derived.reference,
        hwLagMinutes: c.derived.high_water_lag_minutes,
        lwLagMinutes: c.derived.low_water_lag_minutes,
      } }),
    }];
  }));
}

/** Codepoint compare with an id tiebreak, not localeCompare: the sort must be
 *  the same on every machine that regenerates these files. */
export const byNameThenId = (a, b) =>
  a.name < b.name ? -1 : a.name > b.name ? 1 : a.id < b.id ? -1 : 1;

/** NOAA publishes its decimals to three places at most; the database stores
 *  them float32, so this rounds off the representation error
 *  (0.79 arrives as 0.7900000214576721). */
export const round3 = (v) => Number(v.toFixed(3));

/**
 * A current record's minor axis, in SlackwaterKit's CurrentStation field
 * names: the cross-flow constituents, the cross-flow mean and the major-axis
 * azimuth the cross-flow is measured from (positive is 90 degrees clockwise of
 * it). Empty unless the record publishes cross-flow, so a one-axis station
 * ships exactly as before. A mean cross-flow with no constituents of its own
 * still ships, with an empty list.
 */
export function minorAxis(current) {
  const minor = current.minor_constituents ?? [];
  const flow = current.minor_mean_flow ?? 0;
  if (minor.length === 0 && flow === 0) return {};
  return {
    minorConstituents: minor.map((k) =>
      ({ name: k.name, amplitude: round3(k.amplitude), phase: round3(k.phase) })),
    minorMeanFlow: round3(flow),
    azimuth: round3(current.azimuth),
  };
}

/** "6.6 nm SSE of" -> "6.6 nm SSE". */
export const undangle = (s) => (s ?? "").replace(/\s+of$/i, "").trim();

/**
 * The word TICON trails a name with, where it is not the code itself:
 * "Brockville Ontario · ON". Only the regions that actually occur in the
 * bundle, because an entry here is only ever a way to DELETE text — a code
 * missing from this map costs a redundant word, not a wrong station.
 * Alternates exist because upstream's spelling is upstream's ("Massachussets").
 */
export const REGION_WORD = {
  AK: "Alaska", HI: "Hawaii", MA: "Massachusetts|Massachussets", ME: "Maine",
  MI: "Michigan", NU: "Nunavut", NY: "New York", ON: "Ontario",
  QC: "Quebec|Québec", BC: "British Columbia",
};

/**
 * Identity for every station that HAS shipped and no longer does — the list
 * `gen-chs-stations.mjs` writes to Resources/chs-tombstones.json. A favourite
 * persists a bare id and nothing else, so this is the only way the app can
 * still name what someone starred three releases ago, or offer them something
 * near it instead of silently dropping the row (issue #91).
 *
 * Cumulative, and unioned from two places because neither is enough:
 *
 * - `previous` — the artifact as it stood before this run. A station the
 *   database drops (it stopped serving `wlp`, or IWLS withdrew it) just stops
 *   appearing, and this is the only place its identity survives. It wins the
 *   id because it is the fresher identity.
 * - `existing` — the tombstone file, holding everything older than one
 *   generation. Without it the list would only ever remember one release back.
 *
 * A tombstoned station that starts serving again drops out, so the result only
 * ever describes the gap between what a device stored and what ships today.
 *
 * Lives here rather than in the generator so it can be tested on fixtures —
 * the same reason this module is side-effect-free at import.
 */
export function tombstones({ shipping, previous = [], existing = [] }) {
  const live = new Set(shipping.flatMap((s) => [s.id, ...(s.legacyID ? [s.legacyID] : [])]));
  const gone = new Map();
  for (const s of [...previous, ...existing]) {
    if (live.has(s.id) || gone.has(s.id)) continue;
    gone.set(s.id, {
      id: s.id, name: s.name.trim(), region: s.region,
      latitude: s.latitude, longitude: s.longitude,
    });
  }
  return [...gone.values()].sort(byNameThenId);
}

/**
 * Where a saved station id goes when its station leaves the bundle, for
 * Resources/station-successors.json and station-tombstones.json. Favorites,
 * recents, alert rules and widget configurations store a bare `StationItem`
 * id, so an id that stops shipping strands everything saved under it.
 *
 * - `successors` — departed id → `{ id, datumShiftM? }`: the bundled id the
 *   database publishes as the same gauge (`successorOf`: the other bundled id
 *   on its route, else the bundled record the database pairs it with as a
 *   duplicate), and the metres to add to a height measured from the old
 *   record's chart datum to measure it from the new one's. The shift is absent
 *   when it cannot be established, and the app then asks the user to set a
 *   tide-height alert again rather than keep a threshold on the wrong datum.
 * - `tombstones` — a departed id with no successor, with the identity it last
 *   shipped with (`identityOf`), so the removed-station card can name it and
 *   offer replacements near where it was.
 *
 * Both are cumulative: a device can skip any number of releases, so an entry
 * stays until its station ships again. Every carried tombstone is offered to
 * `successorOf` again, so a gauge that comes back under another record revives
 * the id. A successor that later leaves too is followed to wherever it went,
 * adding the shifts along the way; a chain that ends in neither a bundled
 * station nor a tombstone is dropped. `covered` holds ids another tombstone
 * file already names (chs-tombstones.json), which never get a second one.
 */
export function stationSuccessors({
  departed, live, successorOf, identityOf,
  previousSuccessors = {}, previousTombstones = [], covered = new Set(),
}) {
  const next = { ...previousSuccessors };
  const stones = new Map(previousTombstones.map((t) => [t.id, t]));
  const reconsider = [...new Set([...departed, ...stones.keys()])];
  for (const id of reconsider) {
    if (live.has(id)) continue;
    const successor = successorOf(id);
    if (successor) {
      next[id] = successor;
      continue;
    }
    const last = identityOf(id);
    if (last && !covered.has(id) && !stones.has(id)) {
      stones.set(id, {
        id, name: last.name.trim(), region: last.region,
        latitude: last.latitude, longitude: last.longitude,
      });
    }
  }
  const landed = (id) => live.has(id) || stones.has(id) || covered.has(id);
  const successors = {};
  for (const old of Object.keys(next).sort()) {
    if (live.has(old)) continue;
    let { id: target, datumShiftM: shift } = next[old];
    const seen = new Set([old]);
    while (!live.has(target) && next[target] && !seen.has(target)) {
      seen.add(target);
      const step = next[target];
      shift = shift === undefined || step.datumShiftM === undefined ? undefined : round3(shift + step.datumShiftM);
      target = step.id;
    }
    if (landed(target)) successors[old] = shift === undefined ? { id: target } : { id: target, datumShiftM: shift };
  }
  const tombstones = [...stones.values()]
    .filter((t) => !live.has(t.id) && !successors[t.id])
    .sort(byNameThenId);
  return { successors, tombstones };
}

/**
 * station-tombstones.json with the CHS gates that stopped shipping added: the
 * `previous` gate catalogs as they stood before gen-chs-gates.mjs rewrote them,
 * against the `shipping` ones it wrote. Gates are not in station-index.json, so
 * this is the only point where a departing gate's name and position survive.
 * gen-slugs.mjs then treats the entry like any other carried tombstone.
 */
export function gateTombstones({ previous, shipping, existing = [] }) {
  const gone = tombstones({ shipping, previous });
  const byId = new Map(existing.map((t) => [t.id, t]));
  for (const t of gone) if (!byId.has(t.id)) byId.set(t.id, t);
  return [...byId.values()].sort(byNameThenId);
}

/** Write the bundle as compact JSON; returns its size for the census line. */
export function writeBundle(path, data) {
  const json = JSON.stringify(data);
  writeFileSync(path, json);
  return `${(json.length / 1024 / 1024).toFixed(2)} MB`;
}

/** The @slackwater/database `source.name` NOAA CO-OPS rows carry — mirrors the
 *  same-named constant in gen-tides.mjs, which also uses it outside network
 *  classification (licence sort, CHS cede rule) so isn't itself moved here. */
const NOAA = "US National Oceanic and Atmospheric Administration";

/**
 * INVERTED at world coverage. This was an allowlist of eight operator codes,
 * which was the right shape while the bundle was one continent and the only
 * thing to exclude was US freshwater instrumentation. Worldwide it excluded 29
 * national hydrographic networks — BODC, REFMAR, RWS, WSV, JODC, BoM — for no
 * reason anyone had stated.
 *
 * So it is a denylist now, and it names exactly what the allowlist was written
 * to keep out: river and marsh gauges upstream of anywhere with water under a
 * keel. Measured — it drops 1,137 of the 5,416-station eligible pool and
 * admits 1,133 across the remaining 28 networks.
 *
 * The six US codes are the brief's original list, ported verbatim; `mi_r` was
 * added after review caught it leaking through unaudited — see its own
 * comment below. Every other network the inversion admits was checked by name
 * and amplitude before being left out of this list.
 *
 * ponytail: still a proxy. The honest filter is "is there navigable water
 * here", which no field in this database answers, and this is the cheapest
 * thing that behaves like it.
 */
export const FRESHWATER_NETWORKS = new Set([
  "crms",    // 328  Louisiana marsh platforms, each named for the nearest town
  "usgs",    // 591  river and creek stage gauges
  "cdwr",    // 131  California Delta
  "sfwmd",   //  43  Florida canals
  "nwfwmd",  //   9  Florida canals
  "ncdem",   //  26  North Carolina emergency-management gauges
  // Ireland's Marine Institute publishes two codes: mi_c is coastal harbours
  // (Dublin Port, Galway, Killybegs — legitimate, stays admitted) and mi_r is
  // its Burrishoole salmonid-research catchment in Co. Mayo plus one Dublin
  // urban river — the non-US analogue of usgs/crms above. 9 stations, all
  // river names ("Newport Black River", "River Tolka"), amplitude 0.04-0.76 m.
  "mi_r",    //   9  Irish river gauges (Burrishoole catchment + River Tolka)
]);

export const networkOf = (s) =>
  s.source?.name === NOAA ? "coops" : (s.id.split("-").pop() ?? "");

/**
 * Where gen-tides.mjs puts a derived context on the region line: the United
 * States, Canada and the US territories. Everywhere else the upstream region
 * field is used instead (see upstreamRegion in gen-tides.mjs), the
 * presentation the source authority itself uses.
 *
 * Shared with gen-tides.test.mjs so the region-line tests can classify a
 * station the same way the generator does, without importing gen-tides.mjs
 * itself (that module writes the bundle and prints at top level). By ISO
 * code, because the database's country names follow its registry and change.
 */
export const NORTH_AMERICA = new Set(["US", "CA", "PR", "VI", "GU", "MP", "AS"]);

/**
 * Upstream reads a station's OPERATING AGENCY as its country, so the 17 gauges
 * NOAA runs outside US waters arrive as "United States" — Dakar, Lagos, Suva,
 * Easter Island. Every one carries a `-usa-noaa` id suffix, which is the tell.
 *
 * Corrected, not deny-listed, because the correction is what is actually true
 * and it is the form the world bundle needs: these are keepers, they just have
 * to be labelled honestly — so worldwide they ship under the country this map
 * corrects them to, not as a seventh US territory.
 */
export const COUNTRY_FIX = new Map([
  ["ticon/barbuda-9761115-usa-noaa", ["Antigua and Barbuda", "AG"]],
  ["ticon/bermuda-2695540-usa-noaa", ["Bermuda", "BM"]],
  ["ticon/bermuda_biological_station-2695535-usa-noaa", ["Bermuda", "BM"]],
  ["ticon/chuuk-1840000-usa-noaa", ["Federated States of Micronesia", "FM"]],
  ["ticon/cochino_pequeno-9653601-usa-noaa", ["Honduras", "HN"]],
  ["ticon/dakar-7691360-usa-noaa", ["Senegal", "SN"]],
  ["ticon/diego_garcia-2431000-usa-noaa", ["British Indian Ocean Territory", "IO"]],
  ["ticon/diego_ramirez_island-9952000-usa-noaa", ["Chile", "CL"]],
  ["ticon/easter_island-9962420-usa-noaa", ["Chile", "CL"]],
  ["ticon/esperanza-1495000-usa-noaa", ["Antarctica", "AQ"]],
  ["ticon/fare_ute_point-1732417-usa-noaa", ["French Polynesia", "PF"]],
  ["ticon/kwajalein-1820000-usa-noaa", ["Marshall Islands", "MH"]],
  ["ticon/lagos-7641400-usa-noaa", ["Nigeria", "NG"]],
  ["ticon/madero-9500966-usa-noaa", ["Mexico", "MX"]],
  ["ticon/settlement_point-9710441-usa-noaa", ["The Bahamas", "BS"]],
  ["ticon/suva-1910000-usa-noaa", ["Fiji", "FJ"]],
  ["ticon/valparaiso-9963950-usa-noaa", ["Chile", "CL"]],
]);

/** A database row's country name, with COUNTRY_FIX applied; shared so tests classify stations as gen-tides.mjs does. */
export const countryOf = (s) => COUNTRY_FIX.get(s.id)?.[0] ?? s.country;
/** The same country's ISO code, which rules compare instead of the name. */
export const countryCodeOf = (s) => COUNTRY_FIX.get(s.id)?.[1] ?? s.country_code;

/**
 * Two rules, because they answer different questions.
 *
 * DUPLICATE_KM (in gen-tides.mjs, 1 km) asks "is this the same gauge,
 * published twice" and is name-blind — two genuinely different stations can
 * sit 800 m apart in a busy harbour and both deserve a pin.
 *
 * SAME_PLACE_KM (10 km) asks "is this the same PLACE, gauged twice" and only
 * applies when the names already match. Four UK publishers cover the same
 * harbours (bodc, cco, noc, da_idh) and upstream names them all after the
 * harbour, so "Lerwick" arrives three times from three networks. Ten km is
 * the CHS_COVERAGE_KM radius, and for the same reason: it asks whether this
 * water is already served, not whether this is the same instrument.
 *
 * Lives here, not in gen-tides.mjs, so gen-tides.test.mjs can import it
 * without importing the generator itself (that module writes the bundle and
 * prints at top level — no test may import it).
 */
export const SAME_PLACE_KM = 10.0;
