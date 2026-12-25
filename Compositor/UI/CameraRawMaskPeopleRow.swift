import SwiftUI

/// Whose a mask of people, or of a part of them, is: everyone's, or that of the one whose head is chosen, from left to right
/// as they are in the picture. There once two people or more have been found.
struct CameraRawMaskPeopleRow: View {
    let session: EditorSession

    var body: some View {
        if let masks = session.cameraRawMaskEdit, !masks.peopleToChoose.isEmpty {
            let people = masks.peopleToChoose
            PeopleChoice(heads: people.indices.map { PeopleChoice.Head(id: $0, number: $0, portrait: people[$0].portrait) },
                         chosen: masks.chosenPerson, isEveryones: masks.recipe.shape?.person == nil,
                         everyoneHelp: "The mask is of all the people in the picture", help: "Keep the mask to this person",
                         choose: { person in Task { await session.keepCameraRawMask(to: person) } },
                         point: { point($0, leaving: $1, masks) })
                .disabled(masks.finding != nil)
                .onDisappear { point(nil, leaving: nil, masks) }
        }
    }

    /// The canvas marks who the pointer is on. Going from one head to the next, the one left may be told of last.
    private func point(_ person: Int?, leaving: Int?, _ masks: CameraRawMaskEdit) {
        guard masks.pointedPerson != person, person != nil || leaving == nil || masks.pointedPerson == leaving else { return }
        masks.pointedPerson = person
        session.brushRevision += 1
    }
}

/// Everyone, or one of the people in a picture by their head.
struct PeopleChoice: View {
    struct Head: Identifiable {
        let id: Int
        /// Which one they are from the left, of all there are in the picture, from 0.
        let number: Int
        /// Nil until it has been found.
        let portrait: CGImage?
        /// The color that goes for them, as a dot.
        var color: Color?
        /// What the choice is for doesn't apply to them.
        var isOut = false
    }

    let heads: [Head]
    let chosen: Int?
    /// Not so with nobody `chosen` when it's for someone who is no longer there.
    let isEveryones: Bool
    let everyoneHelp: LocalizedStringResource, help: LocalizedStringResource
    /// Nil for everyone.
    let choose: (Int?) -> Void
    /// Whose head the pointer is on, and whose it leaves.
    let point: (Int?, _ leaving: Int?) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            button(chosen: isEveryones, label: "Everyone".localized, help: everyoneHelp) { choose(nil) } content: {
                Text("Everyone").font(.system(size: 10)).lineLimit(1).fixedSize()
                    .foregroundStyle(isEveryones ? Color.accentColor : Color.primary)
                    .padding(.horizontal, 8).frame(height: 30)
                    .background(isEveryones ? Color.accentColor.opacity(0.16) : CompositorAppearance.ink.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 30, maximum: 30), spacing: 4)], alignment: .leading, spacing: 4) {
                ForEach(heads) { head in
                    button(chosen: head.id == chosen, label: String(localized: "Person \(head.number + 1) from the left"), help: help) { choose(head.id) } content: {
                        picture(head)
                    }
                    .accessibilityValue(head.isOut ? "Left Out".localized : "")
                    .onHover { point($0 ? head.id : nil, head.id) }
                }
            }
        }
    }

    private func button(chosen: Bool, label: String, help: LocalizedStringResource, action: @escaping () -> Void,
                        @ViewBuilder content: () -> some View) -> some View {
        Button(action: action) { content().contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .help(help)
            .accessibilityLabel(label)
            .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func picture(_ head: Head) -> some View {
        Group {
            if let portrait = head.portrait {
                Image(decorative: portrait, scale: 1).resizable().interpolation(.medium).aspectRatio(contentMode: .fill)
                    .frame(width: 26, height: 26).clipShape(Circle())
            } else {
                Image(systemName: "person.crop.circle").frame(width: 26, height: 26)
            }
        }
        .opacity(head.isOut ? 0.35 : 1)
        .frame(width: 30, height: 30)
        .overlay { Circle().strokeBorder(head.id == chosen ? Color.accentColor : .clear, lineWidth: 2) }
        .overlay(alignment: .bottomTrailing) {
            if head.isOut {
                Image(systemName: "minus.circle.fill").font(.system(size: 11)).symbolRenderingMode(.palette).foregroundStyle(.white, .gray)
            } else if let color = head.color {
                Circle().fill(color).strokeBorder(.white, lineWidth: 1).frame(width: 11, height: 11)
            }
        }
    }
}
