import CmuxFoundation
import CmuxSettings
import SwiftUI

/// Settings > App > Markdown Viewer Theme: picks `markdown.theme` from the
/// built-in and user themes, shows why a selected theme cannot load, and opens
/// the user themes folder.
struct MarkdownThemeSettingsRow: View {
    let model: DefaultsValueModel<String>
    let hostActions: SettingsHostActions

    var body: some View {
        // Read during body so the host's observable theme list re-renders the
        // row when theme files change.
        let entries = hostActions.markdownThemeEntries()
        let usable = entries.filter { $0.theme != nil }
        let selected = model.current
        let selectedEntry = entries.first { $0.id == selected }
        let problem: String? = if let selectedEntry, selectedEntry.theme == nil {
            String(
                format: String(
                    localized: "settings.app.markdownTheme.invalid",
                    defaultValue: "\"%@.json\" has errors, so the default theme is shown. %@"
                ),
                selected,
                selectedEntry.issues.first { $0.severity == .error }.map { issue in
                    issue.path.isEmpty ? issue.message : "\(issue.path): \(issue.message)"
                } ?? ""
            )
        } else if selectedEntry == nil, !entries.isEmpty {
            String(
                format: String(
                    localized: "settings.app.markdownTheme.missing",
                    defaultValue: "No theme file named \"%@.json\". The default theme is shown."
                ),
                selected
            )
        } else {
            nil
        }

        SettingsCardRow(
            configurationReview: .json("markdown.theme"),
            String(localized: "settings.app.markdownTheme", defaultValue: "Markdown Viewer Theme"),
            subtitle: problem ?? String(
                localized: "settings.app.markdownTheme.subtitle",
                defaultValue: "Colours for newly opened markdown viewers. Add themes to the themes folder; an agent can make one with `cmux skills show markdown-themes`."
            )
        ) {
            HStack(spacing: 8) {
                Picker(selection: Binding(get: { model.current }, set: { model.set($0) })) {
                    ForEach(usable, id: \.id) { entry in
                        Text(entry.localizedDisplayName).tag(entry.id)
                    }
                    if !usable.contains(where: { $0.id == selected }) {
                        Text(verbatim: selected).tag(selected)
                    }
                } label: { EmptyView() }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(width: 160)
                .accessibilityIdentifier("SettingsMarkdownThemePicker")

                Button(String(localized: "settings.app.markdownTheme.openFolder", defaultValue: "Open Themes Folder")) {
                    hostActions.openMarkdownThemesFolder()
                }
                .controlSize(.small)
                .accessibilityIdentifier("SettingsMarkdownThemeOpenFolderButton")
            }
        }
    }
}
