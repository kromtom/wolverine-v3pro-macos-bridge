import SwiftUI

/// Settings window: the ordered controller list. A bordered list with a +/− bar below it, as in
/// macOS settings panes. Drag rows to reorder; double-click a user entry to edit it. Built-in
/// entries show a lock and can be moved but not edited or removed.
struct SettingsView: View {
    let store: DeviceListStore
    @State private var selection = Set<String>()
    @State private var editor: Editor?

    /// Sheet state: nil `original` adds an entry, otherwise it edits the entry with that id.
    struct Editor: Identifiable {
        var original: String?
        var vendor = "1532", product = "", name = ""
        var id: String { original ?? "new" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Controllers")
                .font(.headline)
            Text("WolverineBridge tries these USB IDs from top to bottom and uses the first controller it finds. Drag entries to change the order.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 0) {
                header
                Divider()
                List(selection: $selection) {
                    ForEach(store.devices) { row($0) }
                        .onMove { store.move(fromOffsets: $0, toOffset: $1) }
                }
                .listStyle(.plain)
                .alternatingRowBackgrounds()
                .contextMenu(forSelectionType: String.self) { ids in
                    if let e = editable(ids) { Button("Edit…") { edit(e) } }
                    if removable(ids) { Button("Remove") { store.remove(ids: ids) } }
                } primaryAction: { ids in
                    if let e = editable(ids) { edit(e) }
                }
                Divider()
                toolbar
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))

            Text("Only controllers that use the Xbox GIP protocol (USB interface class FF/47/D0) work. Changes apply the next time the bridge connects; a connected controller stays connected.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(minWidth: 520, minHeight: 340)
        .sheet(item: $editor) { EditorSheet(store: store, editor: $0) { editor = nil } }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text("Vendor ID").frame(width: Self.idWidth, alignment: .leading)
            Text("Product ID").frame(width: Self.idWidth, alignment: .leading)
            Text("Description")
            Spacer()
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
    }

    private static let idWidth: CGFloat = 90

    private func row(_ e: USBDeviceID) -> some View {
        HStack(spacing: 0) {
            Text(String(format: "0x%04X", e.vendorID)).frame(width: Self.idWidth, alignment: .leading)
            Text(String(format: "0x%04X", e.productID)).frame(width: Self.idWidth, alignment: .leading)
            Text(e.name.isEmpty ? "—" : e.name)
                .foregroundStyle(e.name.isEmpty ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            if e.builtIn {
                Image(systemName: "lock.fill")
                    .foregroundStyle(.secondary)
                    .help("Built-in entry: it can be moved but not edited or removed.")
            }
        }
        .monospacedDigit()
        .tag(e.id)
    }

    /// The +/− (and edit) bar under the list.
    private var toolbar: some View {
        HStack(spacing: 0) {
            barButton("plus", help: "Add a controller") { editor = Editor() }
            Divider().frame(height: 16)
            barButton("minus", help: "Remove the selected controllers") {
                store.remove(ids: selection)
                selection.removeAll()
            }
            .disabled(!removable(selection))
            Divider().frame(height: 16)
            barButton("pencil", help: "Edit the selected controller") {
                if let e = editable(selection) { edit(e) }
            }
            .disabled(editable(selection) == nil)
            Spacer()
        }
        .padding(.horizontal, 4)
        .frame(height: 24)
    }

    private func barButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 24, height: 20).contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(help)
    }

    /// The one selected user entry, or nil.
    private func editable(_ ids: Set<String>) -> USBDeviceID? {
        guard ids.count == 1, let e = store.devices.first(where: { $0.id == ids.first }), !e.builtIn else { return nil }
        return e
    }

    /// True when the selection holds at least one user entry and no built-in entry.
    private func removable(_ ids: Set<String>) -> Bool {
        let picked = store.devices.filter { ids.contains($0.id) }
        return !picked.isEmpty && picked.allSatisfy { !$0.builtIn }
    }

    private func edit(_ e: USBDeviceID) {
        editor = Editor(original: e.id, vendor: String(format: "%04X", e.vendorID),
                        product: String(format: "%04X", e.productID), name: e.name)
    }
}

/// Add/Edit sheet: hex vendor and product ID, optional description.
private struct EditorSheet: View {
    let store: DeviceListStore
    @State var editor: SettingsView.Editor
    let dismiss: () -> Void
    @State private var error: String?

    init(store: DeviceListStore, editor: SettingsView.Editor, dismiss: @escaping () -> Void) {
        self.store = store
        _editor = State(initialValue: editor)
        self.dismiss = dismiss
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(editor.original == nil ? "Add Controller" : "Edit Controller")
                .font(.headline)
            Form {
                TextField("Vendor ID:", text: $editor.vendor, prompt: Text("1532"))
                TextField("Product ID:", text: $editor.product, prompt: Text("0A3F"))
                TextField("Description:", text: $editor.name, prompt: Text("Optional"))
            }
            .monospacedDigit()
            Text(error ?? "Hexadecimal, as shown in System Information → USB (for example 0x1532).")
                .font(.callout)
                .foregroundStyle(error == nil ? Color.secondary : Color.red)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: dismiss)
                    .keyboardShortcut(.cancelAction)
                Button(editor.original == nil ? "Add" : "Save") {
                    error = store.save(vendor: editor.vendor, product: editor.product,
                                       name: editor.name, replacing: editor.original)
                    if error == nil { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(editor.product.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}
