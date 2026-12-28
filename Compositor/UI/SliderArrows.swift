import AppKit
import SwiftUI

/// The arrow keys on the slider last used: a press on a slider gives them to it, a step each, and the next click or any other
/// key takes them away again. The keyboard itself stays where it was: after a slider a tool's letter, the brackets and Space
/// are the canvas's as before, and digits go to the field that was being typed in.
@MainActor @Observable final class SliderArrows {
    /// This slider has them, which its knob shows.
    private(set) var isOn = false
    @ObservationIgnored fileprivate var adjust: ((AccessibilityAdjustmentDirection) -> Void)?
    @ObservationIgnored private weak var window: NSWindow?
    /// A run of keys under way, to be ended as a drag is.
    @ObservationIgnored private var editing: ((Bool) -> Void)?
    @ObservationIgnored private var ending: Task<Void, Never>?

    /// The slider that has them.
    private(set) static weak var current: SliderArrows?
    /// The slider whose run of keys is under way: one moved with the keyboard's focus or by VoiceOver has it without the arrows.
    private static weak var running: SliderArrows?
    /// Where the mouse was last pressed: a slider hears of the press only after that, when it may no longer be the app's event.
    private static weak var pressed: NSWindow?
    private static var monitor: Any?

    /// Called with a press on the slider.
    func take() {
        endEdit()
        guard let pressed = Self.pressed else { return }
        if Self.current !== self { Self.current?.giveUp() }
        window = pressed
        isOn = true
        Self.current = self
    }

    func giveUp() {
        endEdit()
        if isOn { isOn = false }
        if Self.current === self { Self.current = nil }
    }

    /// Makes one edit, one undo step, of the keys that follow one another: a held arrow left a step for each, and no room
    /// for those before.
    func edit(_ changed: @escaping (Bool) -> Void) {
        if editing == nil { changed(true) }
        editing = changed
        Self.running = self
        ending?.cancel()
        ending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { self?.endEdit() }
        }
    }

    private func endEdit() {
        ending?.cancel()
        guard let editing else { return }
        self.editing = nil
        editing(false)
    }

    /// Whether `event` was an arrow for the slider that has them. Anything else says that something else is meant from here on.
    static func handles(_ event: NSEvent) -> Bool {
        // With Command, ahead of its key: Undo is off in the menu while an edit is open.
        if event.type == .flagsChanged { running?.endEdit(); return false }
        if event.type != .keyDown { pressed = event.window }
        if running !== current, event.type != .keyDown || !(123...126).contains(event.keyCode) { running?.endEdit() }
        guard let slider = current else { return false }
        let direction: AccessibilityAdjustmentDirection? = switch event.type == .keyDown ? event.keyCode : 0 {
        case 124, 126: .increment
        case 123, 125: .decrement
        default: nil
        }
        guard let direction, event.window === slider.window, event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
              let adjust = slider.adjust else { slider.giveUp(); return false }
        adjust(direction)
        return true
    }

    /// From the first slider on.
    fileprivate static func watch() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown]) { event in
            MainActor.assumeIsolated { handles(event) } ? nil : event
        }
    }
}

/// What a slider does with keys, and with VoiceOver.
struct SliderKeys: ViewModifier {
    let arrows: SliderArrows
    let adjust: (AccessibilityAdjustmentDirection) -> Void
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        // The closure of this value of the slider, for the next key.
        arrows.adjust = isEnabled ? adjust : nil
        return content
            // Tab stops here only with the system's Keyboard Navigation on; else it goes from field to field.
            .focusable(interactions: .activate)
            .onKeyPress(phases: [.down, .repeat]) { press in
                switch press.key {
                case .leftArrow, .downArrow: adjust(.decrement)
                case .rightArrow, .upArrow: adjust(.increment)
                default: return .ignored
                }
                return .handled
            }
            .accessibilityAdjustableAction { direction in adjust(direction) }
            .onAppear {
                arrows.adjust = isEnabled ? adjust : nil
                SliderArrows.watch()
            }
            // What a slider changes, a project even, isn't kept by a slider that is gone.
            .onDisappear {
                arrows.giveUp()
                arrows.adjust = nil
            }
    }
}
