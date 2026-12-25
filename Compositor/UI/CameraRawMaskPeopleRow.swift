import SwiftUI

/// Whose a mask of people, or of a part of them, is: everyone's, or that of the one whose head is chosen, from left to right
/// as they are in the picture. There once two people or more have been found.
struct CameraRawMaskPeopleRow: View {
    let session: EditorSession

    var body: some View {
        if let masks = session.cameraRawMaskEdit, !masks.peopleToChoose.isEmpty {
            let people = masks.peopleToChoose, person = masks.chosenPerson, isEveryones = masks.recipe.shape?.person == nil
            HStack(alignment: .top, spacing: 8) {
                button(chosen: isEveryones, label: "Everyone".localized, help: "The mask is of all the people in the picture") {
                    await session.keepCameraRawMask(to: nil)
                } content: {
                    Text("Everyone").font(.system(size: 10)).lineLimit(1).fixedSize()
                        .foregroundStyle(isEveryones ? Color.accentColor : Color.primary)
                        .padding(.horizontal, 8).frame(height: 30)
                        .background(isEveryones ? Color.accentColor.opacity(0.16) : CompositorAppearance.ink.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 30, maximum: 30), spacing: 4)], alignment: .leading, spacing: 4) {
                    ForEach(people.indices, id: \.self) { index in
                        button(chosen: index == person, label: String(localized: "Person \(index + 1) from the left"), help: "Keep the mask to this person") {
                            await session.keepCameraRawMask(to: index)
                        } content: { head(people[index].portrait, chosen: index == person) }
                            .onHover { point($0 ? index : nil, leaving: index, masks) }
                    }
                }
            }
            .disabled(masks.finding != nil)
            .onDisappear { point(nil, leaving: nil, masks) }
        }
    }

    private func button(chosen: Bool, label: String, help: LocalizedStringResource, action: @escaping () async -> Void,
                        @ViewBuilder content: () -> some View) -> some View {
        Button { Task { await action() } } label: { content().contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .help(help)
            .accessibilityLabel(label)
            .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func head(_ portrait: CGImage?, chosen: Bool) -> some View {
        Group {
            if let portrait {
                Image(decorative: portrait, scale: 1).resizable().interpolation(.medium).aspectRatio(contentMode: .fill)
                    .frame(width: 26, height: 26).clipShape(Circle())
            } else {
                Image(systemName: "person.crop.circle").frame(width: 26, height: 26)
            }
        }
        .frame(width: 30, height: 30)
        .overlay { Circle().strokeBorder(chosen ? Color.accentColor : .clear, lineWidth: 2) }
    }

    /// The canvas marks who the pointer is on. Going from one head to the next, the one left may be told of last.
    private func point(_ person: Int?, leaving: Int?, _ masks: CameraRawMaskEdit) {
        guard masks.pointedPerson != person, person != nil || leaving == nil || masks.pointedPerson == leaving else { return }
        masks.pointedPerson = person
        session.brushRevision += 1
    }
}
