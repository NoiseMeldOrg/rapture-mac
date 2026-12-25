import AppKit
import Contacts
import ContactsUI
import SwiftUI

/// Shows macOS's contact picker next to the view it sits behind. The picker is
/// drawn by a separate Apple process that has the Contacts permission itself:
/// Rapture asks for nothing, sees nothing but the one number or address the
/// person clicks and the name that goes with it, and never opens
/// `CNContactStore`.
struct ContactPickerAnchor: NSViewRepresentable {
    struct Picked: Equatable {
        var handle: String
        var name: String?
    }

    @Binding var isPresented: Bool
    let onPick: (Picked) -> Void

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.parent = self
        guard isPresented, !context.coordinator.isShowing else { return }
        context.coordinator.show(from: view)
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, CNContactPickerDelegate {
        var parent: ContactPickerAnchor
        private var picker: CNContactPicker?
        var isShowing: Bool { picker != nil }

        init(parent: ContactPickerAnchor) { self.parent = parent }

        func show(from view: NSView) {
            let picker = CNContactPicker()
            picker.delegate = self
            // Only what a text can come from; clicking one picks it.
            picker.displayedKeys = [CNContactPhoneNumbersKey, CNContactEmailAddressesKey]
            self.picker = picker
            picker.showRelative(to: view.bounds, of: view, preferredEdge: .maxY)
        }

        func contactPicker(_ picker: CNContactPicker, didSelect contactProperty: CNContactProperty) {
            guard let handle = Self.handle(of: contactProperty.value) else { return }
            parent.onPick(Picked(handle: handle, name: Self.name(of: contactProperty.contact)))
            picker.close()
        }

        func contactPickerDidClose(_ picker: CNContactPicker) {
            self.picker = nil
            parent.isPresented = false
        }

        nonisolated static func handle(of value: Any?) -> String? {
            if let phone = value as? CNPhoneNumber { return phone.stringValue }
            return value as? String
        }

        /// Reading a name the picker did not send would raise an exception.
        nonisolated static func name(of contact: CNContact) -> String? {
            let needed = CNContactFormatter.descriptorForRequiredKeys(for: .fullName)
            guard contact.areKeysAvailable([needed]) else { return nil }
            let name = CNContactFormatter.string(from: contact, style: .fullName)?.trimmingCharacters(in: .whitespaces)
            return name?.isEmpty == false ? name : nil
        }
    }
}
