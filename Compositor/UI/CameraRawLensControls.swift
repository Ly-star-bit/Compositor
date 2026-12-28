import SwiftUI

/// The lens in Optics' profile corrections: which one, what it was set to, and what to know before trusting it.
struct CameraRawLensControls: View {
    @Bindable var session: EditorSession
    @State private var profiles: LensProfiles?
    @State private var match: LensProfiles.Match?
    @State private var picks = false

    init(session: EditorSession, profiles: LensProfiles? = nil) {
        self.session = session
        _profiles = State(initialValue: profiles)
        _match = State(initialValue: profiles.flatMap { profiles in session.lensPhoto.map { profiles.match($0) } })
    }

    private var lens: CameraRawLensProfile? { session.filterEdit?.panelOptics.lens }
    /// The picked lens in the database, which one from another version's needn't be.
    private var measured: LensProfiles.Lens? { lens.flatMap { profiles?.lens(maker: $0.maker, model: $0.model) } }
    /// The photo's own lens, when it isn't what is set.
    private var offered: CameraRawLensProfile? {
        guard let photo = session.lensPhoto, let match, let own = profiles?.profile(of: photo, match), own != lens else { return nil }
        return own
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 0) {
                Text("Lens").rawName()
                Button { picks = true } label: {
                    HStack(spacing: 4) {
                        Text(lens?.name ?? String(localized: "Generic")).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .disabled(profiles == nil)
                .help(lens?.name ?? String(localized: "Choose the lens the photo was taken with."))
                .popover(isPresented: $picks, arrowEdge: .leading) {
                    if let profiles {
                        LensProfilePicker(profiles: profiles, suggestions: match.map { ($0.lens.map { [$0] } ?? []) + $0.suggestions } ?? [], picked: lens) { choose($0) }
                    }
                }
            }
            .frame(height: CameraRawControls.rowHeight)
            if let lens { fields(lens) }
            status.noteStyle()
            if let offered {
                HStack(alignment: .firstTextBaseline) {
                    Text("The document’s photo: \(offered.name), \(Self.settings(offered))").noteStyle()
                    Spacer(minLength: 4)
                    Button("Use") { session.setLensProfile(offered) }.controlSize(.small)
                        .help("Corrects by the lens and settings the metadata of the document’s first photo names.")
                }
            }
            cautions.font(PanelText.note).foregroundStyle(CompositorAppearance.warning).fixedSize(horizontal: false, vertical: true)
        }
        .task(id: session.lensPhoto) {
            guard let loaded = await LensProfiles.load(), !Task.isCancelled else { return }
            profiles = loaded
            match = session.lensPhoto.map { loaded.match($0) }
        }
    }

    /// "24 mm, f/4".
    static func settings(_ lens: CameraRawLensProfile) -> String {
        let focal = lens.focal.formatted(.number.precision(.fractionLength(0...1))) + " mm"
        return lens.aperture > 0 ? focal + ", f/" + lens.aperture.formatted(.number.precision(.fractionLength(0...1))) : focal
    }

    @ViewBuilder private func fields(_ lens: CameraRawLensProfile) -> some View {
        // The first name and field start where the rows' do, the second end where they do.
        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 4) {
            GridRow {
                field("Focal Length", lens.focal, 0.5...5000, unit: "mm", help: "The focal length the photo was taken at, not its 35 mm equivalent.") { $0.focal = $1 ?? $0.focal }
                Spacer(minLength: 0).frame(height: 0)
                field("Aperture", lens.aperture, 0.5...200, unit: "f/", isEmptyAt: 0, prompt: "–", isSecond: true, help: "The f-number the photo was taken at. Vignetting depends on it, and is only corrected when it’s known.") { $0.aperture = $1 ?? 0 }
            }
            GridRow {
                field("Distance", lens.distance, 0.01...1000, unit: "m", isEmptyAt: 0, prompt: "∞", help: "How far away the subject was, in meters. Empty: far. It changes the vignetting a little.") { $0.distance = $1 ?? 0 }
                Spacer(minLength: 0).frame(height: 0)
                field("Crop Factor", lens.crop, 0.3...12, unit: "×", isSecond: true, help: "How much smaller than a full frame the camera’s sensor is: 1 for a full frame, about 1.5 for APS-C, 2 for Four Thirds.") { $0.crop = $1 ?? $0.crop }
            }
        }
        .font(PanelText.row)
        .disabled(measured == nil)
    }

    @ViewBuilder private func field(_ title: LocalizedStringResource, _ value: Double, _ range: ClosedRange<Double>, unit: String, isEmptyAt empty: Double? = nil,
                                    prompt: String = "", isSecond: Bool = false, help: LocalizedStringResource, set: @escaping (inout CameraRawLensProfile, Double?) -> Void) -> some View {
        if isSecond { Text(title).rowLabel().fixedSize().padding(.trailing, 6).help(help) } else { Text(title).rawName().help(help) }
        TextField(title, value: Binding(get: { value == empty ? nil : value }, set: { typed in
            change { set(&$0, typed.map { min(range.upperBound, max(range.lowerBound, $0)) }) }
        }), format: .number.precision(.fractionLength(0...2)), prompt: Text(verbatim: prompt))
            .textFieldStyle(.compositor).multilineTextAlignment(.trailing).monospacedDigit().labelsHidden()
            .controlSize(.small)
            // Wider than a slider's: 100.05 mm. The second is never that long.
            .frame(width: isSecond ? 58 : 72)
            .unitSuffix(unit == "f/" ? "" : unit)
            // This one goes before its number.
            .overlay(alignment: .leading) {
                if unit == "f/" { Text(verbatim: unit).foregroundStyle(.secondary).padding(.leading, 6).allowsHitTesting(false).accessibilityHidden(true) }
            }
            .help(help)
    }

    /// What the picked lens's measurements hold, or why there is none.
    @ViewBuilder private var status: some View {
        if let lens {
            let faults: [(name: String, measured: Bool)] = [(String(localized: "distortion"), !lens.distortion.isEmpty),
                (String(localized: "vignetting"), !lens.vignetting.isEmpty), (String(localized: "color fringing"), !lens.red.isEmpty)]
            let has = faults.filter(\.measured).map(\.name), lacks = faults.filter { !$0.measured }.map(\.name)
            if !has.isEmpty { Text("Corrects \(ListFormatter.localizedString(byJoining: has)).") }
            if profiles != nil, measured == nil {
                Text("This lens isn’t in this version’s database. It’s corrected by the measurements saved with it.")
            } else if has.isEmpty, let measured, !measured.calibrations.contains(where: { lens.crop / $0.crop >= LensProfiles.smallestRatio }) {
                Text("This lens was measured only on a smaller sensor than this one, which says nothing of the corners here. Nothing is corrected.")
            } else if !lacks.isEmpty {
                Text(lens.aperture == 0 && lens.vignetting.isEmpty ? "Not measured for this lens, or not without its aperture: \(ListFormatter.localizedString(byJoining: lacks))."
                     : "Not measured for this lens at these settings: \(ListFormatter.localizedString(byJoining: lacks)).")
            }
            if measured?.isFisheye == true { Text("A fisheye keeps its own projection; only its deviation from it is corrected.") }
        } else if let photo = session.lensPhoto {
            if match?.lens != nil {
                Text("A generic correction, not measured for any lens.")
            } else if match?.isUnmeasured == true {
                Text("A generic correction. This photo’s lens (\(photo.lens)) isn’t in the database; those listed first are the nearest to it, and bend lines differently.")
            } else if match?.suggestions.isEmpty == false {
                Text("A generic correction. The photo’s metadata doesn’t tell which of several lenses it was taken with; choose it from the list.")
            } else if match != nil {
                Text("A generic correction. No measured lens matches this photo’s (\(photo.lens.isEmpty ? photo.model : photo.lens)).")
            }
        } else {
            Text("No lens metadata on this layer. Profile sliders set generic correction strength.")
        }
    }

    @ViewBuilder private var cautions: some View {
        if lens != nil {
            let corrected = session.document?.photo?.rawLensCorrected
            if corrected == true {
                Text("This photo’s RAW was imported with Lens Correction on. A profile would correct it a second time.")
            } else if corrected == nil {
                Text("Many cameras correct their own JPEGs. If straight lines now bend the other way, this one was corrected already.")
            }
            if !session.isWholePhoto(crop: lens?.crop) {
                Text("This layer doesn’t have the whole frame’s proportions. A profile is measured from the frame’s center, so on a crop it’s only right when nothing was cut off.")
            }
        }
    }

    private func choose(_ lens: LensProfiles.Lens?) {
        picks = false
        guard let lens else { session.setLensProfile(nil); return }
        session.setLensProfile(profiles?.profile(lens, for: session.lensPhoto, crop: match?.crop, set: self.lens))
    }

    private func change(_ edit: (inout CameraRawLensProfile) -> Void) {
        guard var changed = lens, let measured, let profiles else { return }
        edit(&changed)
        session.setLensProfile(profiles.resolve(measured, crop: changed.crop, focal: changed.focal, aperture: changed.aperture, distance: changed.distance))
    }
}

/// Every measured lens, by maker, with a search.
struct LensProfilePicker: View {
    let profiles: LensProfiles
    let suggestions: [LensProfiles.Lens]
    let picked: CameraRawLensProfile?
    let choose: (LensProfiles.Lens?) -> Void
    @State private var search = ""
    @State private var maker: String?

    var body: some View {
        let found = profiles.search(search, maker: maker)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Search lenses", text: $search).textFieldStyle(.compositor)
                Picker("Maker", selection: $maker) {
                    Text("All Makers").tag(String?.none)
                    Divider()
                    ForEach(profiles.makers, id: \.self) { Text(verbatim: $0).tag(String?.some($0)) }
                }
                .labelsHidden().frame(width: 130)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if search.isEmpty, maker == nil {
                        row(String(localized: "Generic (No Lens)"), isPicked: picked == nil) { choose(nil) }
                        if !suggestions.isEmpty {
                            heading(Text("Likely"))
                            ForEach(suggestions) { row($0) }
                        }
                    }
                    ForEach(Array(Dictionary(grouping: found, by: \.maker)).sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }, id: \.key) { group in
                        heading(Text(verbatim: group.key))
                        ForEach(group.value) { row($0) }
                    }
                    if found.isEmpty { Text("No lens found").foregroundStyle(.secondary).padding(8) }
                }
            }
            .frame(height: 340)
            Text("\(profiles.lenses.count) lenses, measured by the Lensfun project").font(.caption).foregroundStyle(.secondary)
        }
        .padding(12).frame(width: 400)
    }

    private func heading(_ title: Text) -> some View {
        title.font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 6).padding(.top, 8).padding(.bottom, 2)
    }
    private func row(_ lens: LensProfiles.Lens) -> some View {
        row(lens.name, isPicked: picked?.maker == lens.maker && picked?.model == lens.model) { choose(lens) }
    }
    private func row(_ title: String, isPicked: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark").font(.caption).opacity(isPicked ? 1 : 0)
                Text(verbatim: title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 3).padding(.horizontal, 6).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(title)
    }
}
