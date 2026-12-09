// Slackwater — GPL v3. The matching-station chooser: one place, every station
// that answers for it.
import CoreLocation
import SwiftUI

/// One place and every station that answers for it.
struct StationMatches: Identifiable, Hashable {
    let place: String
    /// Nearest first; always includes the entry that opened the chooser.
    let matches: [StationItem]
    /// The station on screen for this place, selected when the chooser opens.
    var shown: String? = nil
    /// The removed station whose location anchors alternatives; its id is replaced if still favorited.
    struct Removed: Hashable {
        let id: String
        let lat: Double
        let lon: Double
    }
    var replacing: Removed? = nil
    var id: String { place }
}

/// The chooser's entry point on a station page, beside its tide or current
/// link (`StationLinksRow`). A pick is remembered for the list and widgets,
/// and opens on top of this page when it is a different station.
struct MatchingStationsLink: View {
    let item: StationItem
    @State private var place: StationMatches?
    @Environment(\.openStationItem) private var open

    var body: some View {
        if let namesakes = StationItem.byPlace[item.placeKey], namesakes.count > 1 {
            BranchLink(text: String(localized: "Other locations (\(namesakes.count - 1))", comment: "Link to same-named stations. The integer is the number of other locations; vary by plural."),
                       id: "matching-stations", chevron: false) {
                let from = LocationService.shared.rankingAnchor
                place = StationMatches(place: item.name,
                                       matches: StationItem.rankedByDistance(namesakes, lat: from.lat, lon: from.lon),
                                       shown: item.id)
            }
            .sheet(item: $place) { place in
                let loc = LocationService.shared
                StationChooserSheet(place: place, anchor: loc.rankingAnchor,
                                    anchorName: loc.authorized && loc.location != nil
                                        ? String(localized: "you", comment: "Distance origin meaning the person's location.")
                                        : nil) { picked in
                    ChosenStationsStore.shared.choose(picked)
                    if picked.id != item.id { open(picked) }
                }
            }
        }
    }
}

/// The matching-station chooser (web `StationChooser.tsx`, list-side): where
/// several stations of one series share a name, the list shows the nearest
/// and this offers the rest. Alternatives are optional, so it opens on the
/// shown station and explains the default instead of asking for a pick. A
/// map places every candidate; a pin selects its row, a row opens its station.
struct StationChooserSheet: View {
    let place: StationMatches
    let anchor: (lat: Double, lon: Double)
    /// Who or what `anchor` is, for "2.1 nm from you". Nil hides distances:
    /// measured from a last-opened station, they would read as from the user.
    let anchorName: String?
    let onPick: (StationItem) -> Void
    @State private var selected: String?
    /// Where each match lands on the map, in `place.matches` order.
    @State private var pinPoints: [CGPoint] = []
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(place: StationMatches, anchor: (lat: Double, lon: Double), anchorName: String?,
         onPick: @escaping (StationItem) -> Void) {
        self.place = place
        self.anchor = anchor
        self.anchorName = anchorName
        self.onPick = onPick
        _selected = State(initialValue: place.shown)
    }

    var body: some View {
        ZStack {
            CanvasBackground()
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(place.place)
                            .font(.title.weight(.semibold))
                            .foregroundStyle(SN.paper)
                        Text(explanation)
                            .font(.footnote)
                            .foregroundStyle(SN.foam.opacity(0.62))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(SN.foam.opacity(0.8))
                            .frame(width: 32, height: 32)
                            .background(Color.white.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                }
                .padding(.horizontal, 22)
                .padding(.top, 24)
                .padding(.bottom, 16)

                if !place.matches.isEmpty {
                    map
                        .frame(height: 180)
                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .strokeBorder(SN.cardStroke, lineWidth: 0.5))
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                }

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 10) {
                            ForEach(place.matches) { row($0).id($0.id) }
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 24)
                    }
                    // A nil anchor scrolls only as far as the row needs.
                    .onChange(of: selected) { _, id in
                        withAnimation(reduceMotion ? nil : .default) { proxy.scrollTo(id) }
                    }
                }
            }
        }
        // Full height: the map and the rows under it need the room.
        .presentationDetents([.large])
        .accessibilityIdentifier("station-chooser")
    }

    private var explanation: String {
        if place.replacing != nil {
            return String(localized: "Choose a replacement near the removed station.", comment: "Station chooser explanation.")
        }
        guard let shown = place.matches.first(where: { $0.id == place.shown }) else {
            return String(localized: "Choose another station for a different part of the water.", comment: "Station chooser explanation.")
        }
        // "Closest" only holds when the distances are measured from a named point.
        if anchorName != nil && shown.id == place.matches.first?.id {
            return String(localized: "Showing the closest station. Choose another station for a different part of the water.", comment: "Station chooser explanation.")
        }
        return String(localized: "Showing \(shown.placeLabel). Choose another station for a different part of the water.", comment: "Station chooser explanation. The value is a station place name.")
    }

    /// Pins are SwiftUI views over the map rather than map layers, so one
    /// view carries the tap, the selection ring, and the VoiceOver element.
    private var map: some View {
        let lats = place.matches.map(\.latitude)
        let lons = place.matches.map(\.longitude)
        // Centred on the matches' bounds, so framing them fits exactly those bounds.
        let center = CLLocationCoordinate2D(latitude: (lats.min()! + lats.max()!) / 2,
                                            longitude: (lons.min()! + lons.max()!) / 2)
        return MapViewRepresentable(center: center,
                                    framing: place.matches.map {
                                        CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                                    },
                                    onSelect: { _ in },
                                    onProject: { pinPoints = $0 })
            .overlay(alignment: .topLeading) {
                ForEach(pinPoints.indices, id: \.self) { i in
                    pin(place.matches[i]).position(pinPoints[i])
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("chooser-map")
    }

    private func pin(_ item: StationItem) -> some View {
        let isSelected = item.id == selected
        let shape = item.series == .tide ? AnyShape(Rectangle()) : AnyShape(Circle())
        return Button { selected = item.id } label: {
            ZStack {
                if isSelected {
                    Circle().strokeBorder(SN.leaf, lineWidth: 2.5).frame(width: 26, height: 26)
                }
                shape.fill(SN.paper)
                    .overlay(shape.stroke(SN.canvas, lineWidth: 1.5))
                    .frame(width: 10, height: 10)
            }
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spoken(item))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("chooser-pin")
    }

    private func row(_ item: StationItem) -> some View {
        Button {
            onPick(item)
            dismiss()
        } label: {
            StationChoiceCard(item: item, distance: distance(item),
                             note: item.id == place.shown
                                ? String(localized: "Shown", comment: "Marks the station currently displayed.")
                                : nil,
                             selected: item.id == selected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(item.id == selected ? .isSelected : [])
        .accessibilityIdentifier("chooser-station")
    }

    /// "2.1 nm from you", or empty without an `anchorName`.
    private func distance(_ item: StationItem) -> String {
        guard let anchorName else { return "" }
        return String(localized: "\(formatNm(item.km(fromLat: anchor.lat, lon: anchor.lon))) from \(anchorName)", comment: "Station distance. Values are a localized nautical-mile distance and its origin.")
    }

    private func spoken(_ item: StationItem) -> String {
        [item.placeLabel, distance(item), item.id == place.shown
            ? String(localized: "currently shown", comment: "VoiceOver station-selection state.") : ""]
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }
}

struct StationChoiceCard: View {
    let item: StationItem
    let distance: String
    /// A leaf mark after the caption, such as the chooser's "Shown".
    var note: String? = nil
    var selected = false
    /// The chooser names the provider, which tells same-named stations apart; Nearby leaves it off (#1006).
    var showsProvider = true
    @AppStorage(unitsKey, store: AppGroup.defaults) private var units = heightUnits()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            StationItemCard(item: item, imperial: units == "imperial")
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(selected ? SN.leaf : .clear, lineWidth: 1.5))
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    MonoLabel(text: kind, color: SN.foam.opacity(0.55), tracking: 1.1)
                    if let note { MonoLabel(text: note, tracking: 1.1) }
                    Spacer(minLength: 8)
                    distanceLabel
                }
                VStack(alignment: .leading, spacing: 3) {
                    MonoLabel(text: kind, color: SN.foam.opacity(0.55), tracking: 1.1)
                    if let note { MonoLabel(text: note, tracking: 1.1) }
                    distanceLabel
                }
            }
            .padding(.horizontal, 16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var kind: String { showsProvider ? item.kindLabel : item.kindName }

    @ViewBuilder private var distanceLabel: some View {
        if !distance.isEmpty {
            Text(distance)
                .font(.caption.monospaced().weight(.medium))
                .foregroundStyle(SN.foam.opacity(0.85))
        }
    }
}
