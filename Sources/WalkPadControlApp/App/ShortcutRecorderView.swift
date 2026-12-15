import AppKit
import CoreGraphics
import SwiftUI
import WalkPadControlCore

/// Press-to-record shortcut box with an inline text-field fallback.
struct ShortcutRecorderView: View {
    @Binding var shortcutString: String
    @State private var isRecording = false
    @State private var isEditingText = false
    @State private var draftText = ""
    @State private var validationError: String?
    @State private var eventMonitor: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                if isEditingText {
                    TextField("e.g. rightopt+space", text: $draftText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.caption, design: .monospaced))
                        .onSubmit { commitDraftText() }
                    Button("Save") { commitDraftText() }
                        .controlSize(.small)
                } else {
                    Button {
                        isRecording ? stopRecording() : startRecording()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: isRecording ? "record.circle.fill" : "keyboard")
                                .foregroundStyle(isRecording ? .red : .secondary)
                                .font(.caption)
                            Text(isRecording ? "Press shortcut… (Esc cancels)" : displayLabel(for: shortcutString))
                                .font(.system(.caption, design: .monospaced))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(isRecording ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.12))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(isRecording ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    if isEditingText {
                        isEditingText = false
                        validationError = nil
                    } else {
                        stopRecording()
                        draftText = shortcutString
                        isEditingText = true
                    }
                } label: {
                    Image(systemName: isEditingText ? "xmark.circle" : "pencil")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(isEditingText ? "Cancel text edit" : "Edit shortcut as text")
            }

            if let validationError {
                Text(validationError)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
        .onDisappear { stopRecording() }
    }

    private func commitDraftText() {
        let trimmed = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try ShortcutParser.parse(trimmed)
            shortcutString = trimmed
            validationError = nil
            isEditingText = false
        } catch {
            validationError = error.localizedDescription
        }
    }

    private func startRecording() {
        stopRecording()
        isRecording = true
        validationError = nil
        var pendingModifierOnly: String?
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            if event.type == .flagsChanged {
                // Modifier-only shortcuts (e.g. "rightopt" for push-to-talk): commit on release
                // if no regular key was pressed while the modifiers were held.
                let parts = Self.modifierParts(from: event)
                if parts.isEmpty {
                    if let pending = pendingModifierOnly {
                        shortcutString = pending
                        validationError = nil
                        stopRecording()
                    }
                } else if parts.count >= (pendingModifierOnly?.split(separator: "+").count ?? 0) {
                    pendingModifierOnly = parts.joined(separator: "+")
                }
                return nil
            }
            pendingModifierOnly = nil
            // Plain Escape cancels recording without changing the shortcut.
            let cleanMods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if event.keyCode == 53 && cleanMods.isEmpty {
                stopRecording()
                return nil
            }
            if let formatted = Self.formatShortcut(from: event) {
                shortcutString = formatted
                validationError = nil
                stopRecording()
            }
            return nil
        }
    }

    private func stopRecording() {
        isRecording = false
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
    }

    private func displayLabel(for raw: String) -> String {
        raw.isEmpty ? "Click to record" : raw
    }

    /// Converts a live NSEvent keyDown into a ShortcutParser-compatible string,
    /// preserving right-side modifiers (e.g. Right Option -> "rightopt").
    private static func formatShortcut(from event: NSEvent) -> String? {
        guard let keyName = keyName(for: event.keyCode) else { return nil }
        return (modifierParts(from: event) + [keyName]).joined(separator: "+")
    }

    /// Held modifiers as parser tokens, using device-dependent flag bits to tell right from left.
    private static func modifierParts(from event: NSEvent) -> [String] {
        let rawFlags = event.cgEvent?.flags.rawValue ?? 0
        let mods = event.modifierFlags
        var parts: [String] = []
        if mods.contains(.control) {
            parts.append((rawFlags & 0x00002000) != 0 ? "rightctrl" : "ctrl")
        }
        if mods.contains(.option) {
            parts.append((rawFlags & 0x00000040) != 0 ? "rightopt" : "opt")
        }
        if mods.contains(.shift) {
            parts.append((rawFlags & 0x00000004) != 0 ? "rightshift" : "shift")
        }
        if mods.contains(.command) {
            parts.append((rawFlags & 0x00000010) != 0 ? "rightcmd" : "cmd")
        }
        return parts
    }

    private static let reverseKeyNames: [CGKeyCode: String] = {
        // Prefer short canonical names for common keys.
        var map: [CGKeyCode: String] = [
            36: "return", 48: "tab", 49: "space", 51: "delete", 53: "escape",
            117: "forwarddelete", 115: "home", 119: "end", 116: "pageup", 121: "pagedown",
            123: "left", 124: "right", 125: "down", 126: "up",
        ]
        for (name, code) in ShortcutParser.keyCodes where map[code] == nil {
            map[code] = name
        }
        return map
    }()

    private static func keyName(for keyCode: CGKeyCode) -> String? {
        reverseKeyNames[keyCode]
    }
}
