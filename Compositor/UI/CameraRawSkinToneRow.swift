import SwiftUI

/// Skin Tone in the Camera Raw panel's Color section: a button that evens out the skin by itself, and then how much, and
/// toward which color; of several people for all of them, or for the one whose head is chosen.
struct CameraRawSkinToneRow: View {
    let session: EditorSession

    private var edit: FilterEdit? { session.filterEdit }

    var body: some View {
        if let edit, !session.editsCameraRawLayer || edit.cameraRawMask != nil {
            VStack(alignment: .leading, spacing: 4) {
                RawChoiceRow(title: "Skin Tone") {
                    if let tone = edit.settings.cameraRaw.skinTone { target(tone, edit) } else { start(edit) }
                    if edit.findsSkinTone { ProgressView().controlSize(.small) }
                }
                if let tone = edit.settings.cameraRaw.skinTone {
                    if let group = tone.group {
                        HStack(alignment: .top, spacing: 8) {
                            people(group, edit).frame(maxWidth: .infinity, alignment: .leading)
                            if let person = edit.chosenInSkinTone?.person { leaveOut(person, edit).fixedSize().frame(height: 30) }
                        }
                        .padding(.vertical, 4)
                    }
                    if edit.samplesSkinTone {
                        note(tone.group != nil && edit.chosenInSkinTone == nil ? "Click evenly lit skin. Whoever it is on goes by that color."
                             : "Click evenly lit skin of the color all of it should have.")
                    }
                    amount(tone, edit)
                    if session.goesByOneOfSeveral {
                        HStack(spacing: 8) {
                            note(edit.cameraRawMask?.recipe.shape?.person == nil ? "Evens everyone’s skin toward one color." : "Evens one person’s skin.")
                            Spacer(minLength: 0)
                            Button("Everyone") { Task { await session.evenEveryone() } }
                                .controlSize(.small)
                                .disabled(edit.findsSkinTone || edit.committing)
                                .help("Even out everyone’s skin in this layer, each toward their own color")
                        }
                    }
                }
                if let message = edit.skinToneMessage {
                    Label(message, systemImage: "exclamationmark.triangle").font(PanelText.note).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func start(_ edit: FilterEdit) -> some View {
        let problem = session.skinToneProblem
        return Button("Even Skin Tone") { Task { await session.evenSkinTone() } }
            .controlSize(.small)
            .disabled(edit.findsSkinTone || edit.cameraRawMask?.finding != nil || problem != nil)
            .help(problem.flatMap { $0.isEmpty ? nil : $0 } ?? (session.editsCameraRawLayer
                  ? String(localized: "Finds the skin and its own color, and draws reddish, yellowish and pale skin together to it, face and body. In a group everyone goes by a color of their own. A layer that already changes more than that stays as it is, and the skin gets one above it.")
                  : String(localized: "Finds the skin and its own color, and draws reddish, yellowish and pale skin together to it, face and body. In a group everyone goes by a color of their own. This closes the filter and does it in a Camera Raw layer. What is set here is kept, in a Camera Raw layer of its own under that one.")))
    }

    /// The slider, for everyone or for the one chosen.
    private func amount(_ tone: CameraRawSkinTone, _ edit: FilterEdit) -> some View {
        let chosen = edit.chosenInSkinTone
        return RawSliderRow(title: "Uniformity", value: chosen?.person.uniformity ?? tone.uniformity, range: 0...100,
                            defaultValue: chosen == nil ? CameraRawSkinTone.usual : tone.uniformity,
                            help: "How far the skin is drawn to one color. Light and shade stay; toward 100, freckles and flushed cheeks fade too.",
                            set: { session.setSkinToneUniformity($0) }, reset: { session.setSkinToneUniformity(nil) },
                            target: [AnyHashable("Skin Tone"), AnyHashable(chosen?.index)])
            .disabled(chosen?.person.isLeftOut == true)
    }

    // MARK: Several people

    /// Those with a color to go by. Anyone else joins them once the eyedropper picks one on them.
    private func people(_ group: SkinToneGroup, _ edit: FilterEdit) -> some View {
        let found = edit.cameraRawMask?.people
        return PeopleChoice(heads: Self.heads(of: group, in: found), chosen: edit.chosenInSkinTone?.index, isEveryones: edit.chosenInSkinTone == nil,
                            everyoneHelp: "Uniformity goes for everyone who has none of their own", help: "Set this person’s own Uniformity and color, or leave them out",
                            choose: { session.chooseInSkinTone($0) },
                            point: { person, leaving in
                                guard let masks = edit.cameraRawMask else { return }
                                point(person.flatMap { Self.number(of: $0, group, in: found) }, leaving: leaving.flatMap { Self.number(of: $0, group, in: found) }, masks)
                            })
            .disabled(edit.findsSkinTone || edit.committing)
            .onDisappear { if let masks = edit.cameraRawMask { point(nil, leaving: nil, masks) } }
    }

    private func leaveOut(_ person: SkinToneGroup.Person, _ edit: FilterEdit) -> some View {
        Button(person.isLeftOut ? "Put Back" : "Leave Out") { session.leaveOutOfSkinTone(!person.isLeftOut) }
            .controlSize(.small)
            .disabled(edit.findsSkinTone || edit.committing)
            .help(person.isLeftOut ? "Even out this person’s skin again" : "Leave this person’s skin as it is")
    }

    /// From left to right as they are now, which a flipped canvas turns round, by their numbers there.
    static func heads(of group: SkinToneGroup, in found: PeopleInPicture?) -> [PeopleChoice.Head] {
        let order = group.people.indices.sorted { group.point(of: $0).x < group.point(of: $1).x }
        return order.enumerated().compactMap { place, index -> PeopleChoice.Head? in
            let person = group.people[index], now = number(of: index, group, in: found)
            guard let color = person.color else { return nil }
            return PeopleChoice.Head(id: index, number: now ?? place, portrait: now.flatMap { found?.people[$0].portrait }, color: Color(color), isOut: person.isLeftOut)
        }.sorted { $0.number < $1.number }
    }

    /// Which of those in the picture now is number `index` of the group.
    private static func number(of index: Int, _ group: SkinToneGroup, in found: PeopleInPicture?) -> Int? {
        group.people.indices.contains(index) ? found?.person(at: group.point(of: index)) : nil
    }

    /// The canvas marks who the pointer is on. Going from one head to the next, the one left may be told of last.
    private func point(_ person: Int?, leaving: Int?, _ masks: CameraRawMaskEdit) {
        guard masks.pointedInSkinTone != person, person != nil || leaving == nil || masks.pointedInSkinTone == leaving else { return }
        masks.pointedInSkinTone = person
        session.brushRevision += 1
    }

    // MARK: Its color

    private func target(_ tone: CameraRawSkinTone, _ edit: FilterEdit) -> some View {
        let chosen = edit.chosenInSkinTone?.person, isAutomatic = chosen?.isAutomatic ?? tone.group?.people.allSatisfy(\.isAutomatic) ?? tone.isAutomatic
        return HStack(spacing: 8) {
            // Everyone has a color of their own.
            if let color = tone.group == nil ? tone.color : chosen?.color {
                ColorSwatch(color: Color(color), size: 18)
                    .help("The color the skin is drawn to, as it is in the picture before this panel’s sliders")
                    .accessibilityLabel("Color")
            }
            Button {
                edit.samplesSkinTone.toggle()
                session.brushRevision += 1
            } label: { Image(systemName: "eyedropper") }
                .buttonStyle(.borderless)
                .tint(edit.samplesSkinTone ? Color.accentColor : Color.secondary)
                .help(tone.group != nil && chosen == nil ? "Click someone’s skin of the color all of theirs should have." : "Click the skin all of it should look like.")
                .accessibilityLabel("Eyedropper")
            Button("Auto") { Task { await session.findSkinToneAgain() } }
                .controlSize(.small)
                .disabled(isAutomatic || edit.findsSkinTone)
                .help("Go by the color found in the face again")
            Button("Remove") { session.removeSkinTone() }
                .controlSize(.small)
                .help("Leave the skin as it is. The layer’s mask stays.")
        }
        .disabled(edit.committing)
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text).noteStyle()
    }
}

private extension Color {
    init(_ color: AdjustmentColor) { self.init(.sRGB, red: color.red, green: color.green, blue: color.blue) }
}
