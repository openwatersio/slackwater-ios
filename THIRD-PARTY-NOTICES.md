# Third-party notices

Slackwater is © Open Water Software, LLC and licensed under [GPL-3.0](LICENSE.md). It builds on the following third-party code and data. A subset of this attribution appears in the app under Settings → About → Data & attribution.

## Code

- [Slackwater](https://github.com/openwatersio/slackwater) — harmonic prediction and native least-squares fitting (`SlackwaterKit`), and on-device CHS IWLS fetching (`SlackwaterIWLS`). MIT. The fitter is ported from [chs-constituents](https://github.com/openwatersio/chs-constituents) (MIT, © 2026 Bryan Clark).
- [MapLibre Native](https://github.com/maplibre/maplibre-native) — map rendering. BSD-2-Clause.
- [Almanac](https://github.com/openwatersio/almanac) supplies sun, moon, star and planet calculations. MIT, with algorithms translated from [Astronomy Engine](https://github.com/cosinekitty/astronomy) (MIT, © Don Cross).
- [@slackwater/database](https://github.com/openwatersio/slackwater-database) and [@slackwater/engine](https://github.com/openwatersio/slackwater) — build-time inputs for the bundled stations. Their code and the database registry and CHS station identities are MIT; other station data carries the source licenses below.
- `@slackwater/datums` checks tidal datums at build time. The package contains MIT-licensed code and a port of the NOAA CO-OPS Tidal Analysis Datum Calculator under the NOAA notice. [Package license](https://github.com/openwatersio/slackwater/blob/main/packages/datums/LICENSE).

## Data

- **Station regions and countries**, derived and adapted from: [GeoNames](https://www.geonames.org/) cities500 data, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/); **OpenStreetMap contributors**, water bodies under [ODbL 1.0](https://opendatacommons.org/licenses/odbl/1-0/); [Marine Regions](https://www.marineregions.org/), Flanders Marine Institute maritime boundaries under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/); and [Wikidata](https://www.wikidata.org/wiki/Wikidata:Licensing) country and continent metadata under CC0 1.0.
- **NOAA CO-OPS** harmonic constituents and current predictions — United States government work, public domain.
- **Live gauge readings** from NOAA National Ocean Service, CO-OPS and the Norwegian Mapping Authority, Hydrographic Service, via [Stillwell](https://github.com/openwatersio/stillwell#license) (© Open Waters, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)). My Location and Favorites show the latest measurement. Station details and Home Screen widgets smooth these readings.
- **TICON-4** harmonic constants, [SEANOE](https://www.seanoe.org/data/00980/109129/) — CC BY 4.0.
- **Kartverket** harmonic constants for Norwegian stations — © Kartverket / Norwegian Mapping Authority, Hydrographic Service, [kartverket.no](https://www.kartverket.no/en/api-and-data/tides-and-water-level-data). [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), under [Kartverket's terms of use](https://www.kartverket.no/en/api-and-data/terms-of-use).
- **Toitū Te Whenua Land Information New Zealand** harmonic constants for New Zealand stations — this work is based on Toitū Te Whenua Land Information New Zealand data which are licensed by Toitū Te Whenua Land Information New Zealand for re-use under the [Creative Commons Attribution 4.0 International](https://creativecommons.org/licenses/by/4.0/) licence, [linz.govt.nz](https://www.linz.govt.nz/products-services/data/types-linz-data/sea-level-data/tide-constituents).
- **Danish Meteorological Institute (DMI)** predictions — harmonic constants fitted by Open Waters from DMI predictions under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), [dmi.dk](https://www.dmi.dk/).
- **Japan Coast Guard, Hydrographic and Oceanographic Department** data — [Government Standard Terms of Use 2.0](https://www1.kaiho.mlit.go.jp/copyright.html). Edited by Open Waters: constituent names, units and phases converted; tidal datums derived.
- **Japan Meteorological Agency** harmonic constants — [JMA website](https://www.data.jma.go.jp/gmd/kaiyou/db/tide/suisan/station2026.php), under [Public Data License 1.0](https://www.digital.go.jp/resources/open_data/public_data_license_v1.0), using its CC BY 4.0 option. Edited by Open Waters: constituent names, units and phases converted; tidal datums derived. Curated gauge positions use TICON-4 (Hart-Davis, Dettmering, Seitz, 2025; [doi:10.17882/109129](https://doi.org/10.17882/109129)), CC BY 4.0.
- **OpenFreeMap** basemap tiles, [openfreemap.org](https://openfreemap.org) — © [OpenMapTiles](https://openmaptiles.org), data © [OpenStreetMap](https://www.openstreetmap.org/copyright) contributors under [ODbL](https://opendatacommons.org/licenses/odbl/). Cached on the device for offline use.
- **GSC Canada West Coast Topo-Bathymetric DEM** — Canadian channel bathymetry. Contains information licensed under the [Open Government Licence – Canada](https://open.canada.ca/en/open-government-licence-canada).
- **NOAA National Bathymetric Source** — United States channel bathymetry, public domain.

Channel cross-sections for grown current patches are derived from the bathymetry above; raw survey data is not included.

## Canadian Hydrographic Service

The app bundles no CHS-published data. Canadian station names, positions, and aliases are original authored metadata. The app fetches predictions directly from the [CHS IWLS API](https://www.tides.gc.ca/en/web-services-offered-canadian-hydrographic-service) and fits them on the user's device. Fitted models stay on the user's devices. Eligible station details, Favorites, My Location cards and Home Screen widgets request observations directly from CHS and use the latest measurement to estimate current levels in detail and widgets. List cards show the measured height. Station details also show the measurement time and credit CHS. Settings lists CHS as a source.
