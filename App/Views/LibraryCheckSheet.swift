import FCKit
import SwiftUI

/// Result of File ▸ Check Library.
struct LibraryCheckSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Check Library", systemImage: "checkmark.shield").font(.title2.weight(.semibold))
            switch model.libraryCheck {
            case .running(let progress)?:
                Text("Checking every snapshot's files and firmware SHA-256…").foregroundStyle(.secondary)
                ProgressView(value: progress)
            case .done(let report)?:
                if report.isHealthy {
                    InlineBanner(systemImage: "checkmark.seal.fill", title: "All good",
                                 message: "\(report.checked) snapshot(s) checked. Every file is present and every firmware image matches its SHA-256.",
                                 tint: Color.themeAccent)
                } else {
                    Text("\(report.checked) snapshot(s) checked, \(report.issues.count) problem(s) found.")
                        .foregroundStyle(.secondary)
                    List(report.issues) { issue in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: issue.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(issue.severity == .error ? .red : Color.themeAccent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(issue.name).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                                Text(issue.message).font(.callout).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([issue.location]) }
                                .controlSize(.small)
                        }
                        .padding(.vertical, 3)
                    }
                    .frame(minHeight: 220)
                    Text("Damaged backups often come from interrupted cloud syncs. If you have another copy (e.g. on another Mac), copy it back in.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            case .failed(let error)?:
                ErrorDetailView(error: error)
            case nil:
                EmptyView()
            }
            HStack {
                Spacer()
                Button("Done") { model.libraryCheck = nil; dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.glassProminent)
                    .disabled({ if case .running? = model.libraryCheck { return true } else { return false } }())
            }
        }
        .padding(24)
        .frame(width: 620)
        .interactiveDismissDisabled()
    }
}
