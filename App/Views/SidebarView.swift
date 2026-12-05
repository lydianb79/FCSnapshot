import FCKit
import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List {
            Section("Connected") {
                DeviceCard()
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
                    .listRowSeparator(.hidden)
            }

            Section("Library") {
                filterRow("All Snapshots", systemImage: "tray.full", count: model.snapshots.count, isOn: !model.filter.isActive) {
                    model.filter = LibraryFilter()
                }
                filterRow("Firmware + Settings", systemImage: "memorychip", count: model.snapshots.filter(\.isFull).count,
                          isOn: model.filter.kind == .full) { toggle(\.kind, .full) }
                filterRow("Settings", systemImage: "slider.horizontal.3", count: model.snapshots.filter { !$0.isFull }.count,
                          isOn: model.filter.kind == .settingsOnly) { toggle(\.kind, .settingsOnly) }
            }

            Section("Firmware") {
                ForEach(FirmwareVariant.allCases.filter { $0 != .unknown || model.snapshots.contains { s in s.sidecar.variant == .unknown } }, id: \.self) { variant in
                    filterRow(variant.displayName, systemImage: variant.symbol, tint: variant.accent,
                              count: model.snapshots.filter { $0.sidecar.variant == variant }.count,
                              isOn: model.filter.variant == variant) { toggle(\.variant, variant) }
                }
            }

            facet("Board", values: model.distinct(\.board), keyPath: \.board, systemImage: "cpu")
            facet("MCU", values: model.distinct { $0.mcu ?? "Unknown" }, keyPath: \.mcu, systemImage: "memorychip")
            facet("Version", values: model.distinct(\.version), keyPath: \.version, systemImage: "number")
        }
        .listStyle(.sidebar)
    }

    private func toggle<T: Equatable>(_ keyPath: WritableKeyPath<LibraryFilter, T?>, _ value: T) {
        withAnimation(.snappy) {
            model.filter[keyPath: keyPath] = model.filter[keyPath: keyPath] == value ? nil : value
        }
    }

    @ViewBuilder
    private func facet(_ title: String, values: [String], keyPath: WritableKeyPath<LibraryFilter, String?>, systemImage: String) -> some View {
        if values.count > 1 {
            Section(title) {
                ForEach(values, id: \.self) { value in
                    filterRow(value, systemImage: systemImage, count: nil, isOn: model.filter[keyPath: keyPath] == value) {
                        toggle(keyPath, value)
                    }
                }
            }
        }
    }

    private func filterRow(_ title: String, systemImage: String, tint: Color? = nil, count: Int?, isOn: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label {
                    Text(title).lineLimit(1)
                } icon: {
                    Image(systemName: systemImage).foregroundStyle(tint ?? .secondary)
                }
                Spacer()
                if let count {
                    Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if isOn {
                    Image(systemName: "checkmark").font(.caption.weight(.bold)).foregroundStyle(.tint)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
