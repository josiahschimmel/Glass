import SwiftUI
import GlassCore

/// Settings → Content Filter → Scene lists.
/// Supports phone import (.mcf and Glass JSON), on-TV manual scene marking,
/// release confirmation, timing offset adjustment, deletion, and phone export.
/// Every mutation requires TV-side PIN verification.
struct SceneFilterSettingsPage: View {
    @EnvironmentObject private var sceneFilters: SceneFilterStore
    @EnvironmentObject private var progress: ProgressStore
    @EnvironmentObject private var nav: SettingsNav

    @State private var importMode: ImportSheet?
    @State private var pendingAuthorizedAction: PendingAction?

    private enum ImportSheet: Identifiable {
        case standaloneJSON
        case forRelease(SceneList)
        case exportAll

        var id: String {
            switch self {
            case .standaloneJSON: return "standalone"
            case .forRelease(let r): return "release:\(r.storageKey)"
            case .exportAll: return "exportAll"
            }
        }
    }

    private struct PendingAction: Identifiable {
        let id = UUID()
        let title: String
        let detail: String
        let run: () -> Void
    }

    var body: some View {
        SettingsGroup(header: "Import & Create", footer: "Import a MovieContentFilter (.mcf) or Glass JSON list from your phone, or add scene timestamps directly on TV for a recent release.") {
            SettingsRow(label: "Import Glass JSON from Phone", icon: "iphone") {
                importMode = .standaloneJSON
            }
            SettingsRow(label: "Import .mcf / JSON for Recent Title", chevron: true, icon: "doc.badge.plus") {
                nav.push("Select Release") {
                    RecentReleasePickerPage(progress: progress) { target in
                        nav.pop()
                        importMode = .forRelease(target)
                    }
                }
            }
            SettingsRow(label: "Create Scene List on TV", chevron: true, icon: "plus.circle") {
                nav.push("New Scene List") {
                    ManualSceneListCreatePage(progress: progress) { created in
                        authorize(title: "Save Scene List", detail: "Enter your PIN to save this scene list.") {
                            do {
                                try sceneFilters.upsert(created)
                                nav.pop()
                                ToastCenter.shared.show("Scene list saved")
                            } catch {
                                ToastCenter.shared.show(error.localizedDescription, systemImage: "exclamationmark.triangle")
                            }
                        }
                    }
                }
            }
        }

        SettingsGroup(header: "Saved Scene Lists (\(sceneFilters.lists.count))", footer: "Scene lists match by title, release/filename, and duration so another cut is never skipped at the wrong time. Export a copy to your phone to keep a backup.") {
            if sceneFilters.lists.isEmpty {
                SettingsRow(label: "No scene lists saved", value: "None") {}
            } else {
                ForEach(sceneFilters.lists, id: \.storageKey) { list in
                    SettingsRow(
                        label: list.title ?? list.titleID,
                        detail: releaseDetail(list),
                        value: "\(list.scenes.filter(\.visual).count) scenes",
                        chevron: true
                    ) {
                        nav.push(list.title ?? list.titleID) {
                            SceneListDetailPage(initialList: list)
                        }
                    }
                }
                SettingsRow(label: "Export All Lists to Phone", icon: "square.and.arrow.up") {
                    importMode = .exportAll
                }
            }
        }
        .fullScreenCover(item: $importMode) { mode in
            switch mode {
            case .standaloneJSON:
                PhoneInputSheet(
                    title: "Import Scene List",
                    prompt: "Paste a Glass scene list JSON file and send it to your Apple TV.",
                    multiline: true
                ) { text in
                    importMode = nil
                    do {
                        let parsed = try SceneList.parseStandaloneJSON(text)
                        authorize(
                            title: "Confirm Scene Import",
                            detail: "Enter your PIN to save \(parsed.scenes.filter(\.visual).count) scenes for \(parsed.title ?? parsed.titleID)."
                        ) {
                            do {
                                try sceneFilters.upsert(parsed)
                                ToastCenter.shared.show("Imported \(parsed.scenes.filter(\.visual).count) scenes")
                            } catch {
                                ToastCenter.shared.show(error.localizedDescription, systemImage: "exclamationmark.triangle")
                            }
                        }
                    } catch {
                        ToastCenter.shared.show(error.localizedDescription, systemImage: "exclamationmark.triangle")
                    }
                } onDone: { importMode = nil }

            case .forRelease(let target):
                PhoneInputSheet(
                    title: "Import .mcf or JSON",
                    prompt: "Paste a MovieContentFilter (.mcf) or Glass JSON scene list for \(target.title ?? target.titleID) (\(target.release)).",
                    multiline: true
                ) { text in
                    importMode = nil
                    do {
                        let parsed = try SceneList.parse(text, for: target)
                        authorize(
                            title: "Confirm Scene Import",
                            detail: "Enter your PIN to save \(parsed.scenes.filter(\.visual).count) scenes for \(parsed.title ?? parsed.titleID)."
                        ) {
                            do {
                                try sceneFilters.upsert(parsed)
                                ToastCenter.shared.show("Imported \(parsed.scenes.filter(\.visual).count) scenes")
                            } catch {
                                ToastCenter.shared.show(error.localizedDescription, systemImage: "exclamationmark.triangle")
                            }
                        }
                    } catch {
                        ToastCenter.shared.show(error.localizedDescription, systemImage: "exclamationmark.triangle")
                    }
                } onDone: { importMode = nil }

            case .exportAll:
                PhoneInputSheet(
                    title: "Export Scene Lists",
                    prompt: "Download your saved Glass scene lists.",
                    exportFilename: "glass-scene-lists.json",
                    exportText: sceneFilters.exportAllJSON()
                ) { importMode = nil }
            }
        }
        .fullScreenCover(item: $pendingAuthorizedAction) { action in
            ContentFilterPINPad(
                mode: .verify(
                    title: action.title,
                    detail: action.detail,
                    onVerified: { _ in
                        pendingAuthorizedAction = nil
                        action.run()
                    },
                    onForgot: nil
                ),
                onCancel: { pendingAuthorizedAction = nil }
            )
        }
    }

    private func authorize(title: String, detail: String, run: @escaping () -> Void) {
        pendingAuthorizedAction = PendingAction(title: title, detail: detail, run: run)
    }

    private func releaseDetail(_ list: SceneList) -> String {
        var bits: [String] = []
        if let s = list.season, let e = list.episode { bits.append("S\(s):E\(e)") }
        if !list.release.isEmpty { bits.append(list.release) }
        bits.append(SceneList.formatTime(list.duration))
        return bits.joined(separator: " · ")
    }
}

/// Lets the user pick a recently watched title/release to bind an `.mcf` import or manual list.
private struct RecentReleasePickerPage: View {
    @ObservedObject var progress: ProgressStore
    let onSelect: (SceneList) -> Void

    private var candidates: [SceneList] {
        let rows = progress.allEntries.values
            .filter { $0.duration > 60 }
            .sorted { $0.updatedAt > $1.updatedAt }
        var seen = Set<String>()
        var out: [SceneList] = []
        for row in rows {
            let hints = row.lastLink?.stream.behaviorHints
            let filename = hints?.filename
            let hash = hints?.videoHash
            let size = hints?.videoSize
            let fallbackRelease = row.lastLink?.stream.title ?? row.lastLink?.addonName ?? "Confirmed release"
            let titleID = row.metaID.hasPrefix("tt") ? String(row.metaID.split(separator: ":").first ?? Substring(row.metaID)) : row.metaID
            let list = SceneList(
                titleID: titleID,
                title: row.name.isEmpty ? row.metaID : row.name,
                duration: row.duration,
                filename: filename,
                videoHash: hash,
                videoSize: size,
                season: row.season,
                episode: row.episode,
                episodeID: row.videoID,
                release: filename ?? fallbackRelease
            )
            if seen.insert(list.storageKey).inserted {
                out.append(list)
            }
        }
        return out
    }

    var body: some View {
        SettingsGroup(header: "Recent Releases", footer: "Play a title once so Glass knows its exact filename, hash, and runtime before binding a MovieContentFilter file.") {
            if candidates.isEmpty {
                SettingsRow(label: "No recent releases found", value: "Play a title first") {}
            } else {
                ForEach(candidates, id: \.storageKey) { item in
                    SettingsRow(
                        label: item.title ?? item.titleID,
                        detail: item.release,
                        value: SceneList.formatTime(item.duration)
                    ) {
                        onSelect(item)
                    }
                }
            }
        }
    }
}

/// Manual TV-side scene list creation (all inside Settings → Content Filter → Scene lists).
private struct ManualSceneListCreatePage: View {
    @ObservedObject var progress: ProgressStore
    @EnvironmentObject private var nav: SettingsNav
    let onCommit: (SceneList) -> Void

    @State private var title = ""
    @State private var titleID = ""
    @State private var releaseName = ""
    @State private var durationText = "1:30:00"
    @State private var startText = ""
    @State private var endText = ""
    @State private var selectedTemplate: SceneList?

    var body: some View {
        SettingsGroup(header: "Title & Release", footer: "Pick a recent release so duration and filename match exactly, or enter them manually.") {
            SettingsRow(label: "Fill from Recent Title", value: selectedTemplate?.title ?? "Choose", chevron: true) {
                nav.push("Select Release") {
                    RecentReleasePickerPage(progress: progress) { chosen in
                        selectedTemplate = chosen
                        title = chosen.title ?? chosen.titleID
                        titleID = chosen.titleID
                        releaseName = chosen.release
                        durationText = SceneList.formatTime(chosen.duration)
                        nav.pop()
                    }
                }
            }
            TextEntryRow(label: "Title ID (IMDb)", text: $titleID, placeholder: "tt1234567")
            TextEntryRow(label: "Title Name", text: $title, placeholder: "Movie or Show")
            TextEntryRow(label: "Release / Filename", text: $releaseName, placeholder: "Example.Release.mkv")
            TextEntryRow(label: "Duration (H:MM:SS)", text: $durationText, placeholder: "1:45:00")
        }

        SettingsGroup(header: "First Nudity Scene", footer: "Enter timestamps as H:MM:SS, MM:SS, or seconds. You can add more scenes after saving.") {
            TextEntryRow(label: "Start time", text: $startText, placeholder: "18:20")
            TextEntryRow(label: "End time", text: $endText, placeholder: "18:55")
            SettingsRow(label: "Save Scene List", icon: "checkmark.circle") {
                save()
            }
        }
    }

    private func save() {
        guard let dur = SceneList.parseFlexibleTime(durationText), dur > 0 else {
            ToastCenter.shared.show("Enter a valid duration", systemImage: "exclamationmark.triangle")
            return
        }
        guard let start = SceneList.parseFlexibleTime(startText),
              let end = SceneList.parseFlexibleTime(endText),
              end > start, end <= dur else {
            ToastCenter.shared.show("Enter a valid start and end time", systemImage: "exclamationmark.triangle")
            return
        }
        let cleanID = titleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRelease = releaseName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty, !cleanRelease.isEmpty else {
            ToastCenter.shared.show("Title ID and Release are required", systemImage: "exclamationmark.triangle")
            return
        }
        var list = selectedTemplate ?? SceneList(
            titleID: cleanID,
            title: title.isEmpty ? cleanID : title,
            duration: dur,
            filename: cleanRelease,
            videoHash: nil,
            videoSize: nil,
            release: cleanRelease
        )
        list.titleID = cleanID
        list.title = title.isEmpty ? cleanID : title
        list.duration = dur
        list.release = cleanRelease
        if list.filename == nil { list.filename = cleanRelease }
        list.scenes = [SceneList.Scene(start: start, end: end, category: "nudity")]
        onCommit(list)
    }
}

/// Detail page for inspecting, editing, offsetting, exporting, or deleting one scene list.
private struct SceneListDetailPage: View {
    @EnvironmentObject private var sceneFilters: SceneFilterStore
    @EnvironmentObject private var nav: SettingsNav

    let initialList: SceneList
    @State private var newStart = ""
    @State private var newEnd = ""
    @State private var showExport = false
    @State private var pendingPIN: PendingEdit?

    private struct PendingEdit: Identifiable {
        let id = UUID()
        let title: String
        let detail: String
        let apply: () -> Void
    }

    private var current: SceneList {
        sceneFilters.lists.first(where: { $0.storageKey == initialList.storageKey }) ?? initialList
    }

    var body: some View {
        SettingsGroup(header: "Release", footer: "Offset shifts all scenes by a constant amount in seconds. Glass never stretches timestamps.") {
            SettingsRow(label: "Title ID", value: current.titleID) {}
            SettingsRow(label: "Release", value: current.release) {}
            SettingsRow(label: "Duration", value: SceneList.formatTime(current.duration)) {}
            SettingsRow(
                label: "Timing offset",
                value: (current.offset ?? 0) == 0 ? "0.0 s" : String(format: "%+.1f s", current.offset ?? 0),
                chevron: true
            ) {
                nav.push("Timing offset") {
                    PickerPage(
                        options: stride(from: -10.0, through: 10.0, by: 0.5).map { $0 },
                        selected: current.offset ?? 0,
                        title: { $0 == 0 ? "0.0 s" : String(format: "%+.1f s", $0) }
                    ) { picked in
                        var updated = current
                        updated.offset = picked == 0 ? nil : picked
                        pendingPIN = PendingEdit(
                            title: "Change Timing Offset",
                            detail: "Enter your PIN to update the offset."
                        ) {
                            do {
                                try sceneFilters.upsert(updated)
                                nav.pop()
                                ToastCenter.shared.show("Offset updated")
                            } catch {
                                ToastCenter.shared.show(error.localizedDescription, systemImage: "exclamationmark.triangle")
                            }
                        }
                    }
                }
            }
        }

        SettingsGroup(header: "Add Nudity Scene") {
            TextEntryRow(label: "Start time", text: $newStart, placeholder: "24:10")
            TextEntryRow(label: "End time", text: $newEnd, placeholder: "24:45")
            SettingsRow(label: "Add Scene", icon: "plus") {
                addScene()
            }
        }

        SettingsGroup(header: "Scenes (\(current.scenes.count))") {
            ForEach(Array(current.scenes.enumerated()), id: \.offset) { idx, scene in
                SettingsRow(
                    label: "\(SceneList.formatTime(scene.start)) – \(SceneList.formatTime(scene.end))",
                    detail: scene.comment ?? scene.category,
                    value: scene.visual ? "Skip" : "Audio only",
                    destructive: false
                ) {
                    removeScene(at: idx)
                }
            }
        }

        SettingsGroup {
            SettingsRow(label: "Export to Phone", icon: "square.and.arrow.up") {
                showExport = true
            }
            SettingsRow(label: "Delete Scene List", destructive: true) {
                pendingPIN = PendingEdit(
                    title: "Delete Scene List",
                    detail: "Enter your PIN to remove this scene list."
                ) {
                    sceneFilters.remove(storageKey: current.storageKey)
                    nav.pop()
                    ToastCenter.shared.show("Scene list deleted")
                }
            }
        }
        .fullScreenCover(isPresented: $showExport) {
            PhoneInputSheet(
                title: "Export Scene List",
                prompt: "Download the JSON scene list for \(current.title ?? current.titleID).",
                exportFilename: "\(current.titleID)-scenes.json",
                exportText: sceneFilters.exportJSON(for: current)
            ) { showExport = false }
        }
        .fullScreenCover(item: $pendingPIN) { edit in
            ContentFilterPINPad(
                mode: .verify(
                    title: edit.title,
                    detail: edit.detail,
                    onVerified: { _ in
                        pendingPIN = nil
                        edit.apply()
                    },
                    onForgot: nil
                ),
                onCancel: { pendingPIN = nil }
            )
        }
    }

    private func addScene() {
        guard let s = SceneList.parseFlexibleTime(newStart),
              let e = SceneList.parseFlexibleTime(newEnd),
              e > s, e <= current.duration else {
            ToastCenter.shared.show("Enter valid start and end timestamps", systemImage: "exclamationmark.triangle")
            return
        }
        var updated = current
        updated.scenes.append(SceneList.Scene(start: s, end: e, category: "nudity"))
        updated.scenes.sort { $0.start < $1.start }
        pendingPIN = PendingEdit(
            title: "Add Scene",
            detail: "Enter your PIN to add \(SceneList.formatTime(s)) – \(SceneList.formatTime(e))."
        ) {
            do {
                try sceneFilters.upsert(updated)
                newStart = ""
                newEnd = ""
                ToastCenter.shared.show("Scene added")
            } catch {
                ToastCenter.shared.show(error.localizedDescription, systemImage: "exclamationmark.triangle")
            }
        }
    }

    private func removeScene(at index: Int) {
        guard current.scenes.indices.contains(index) else { return }
        var updated = current
        updated.scenes.remove(at: index)
        if !updated.scenes.contains(where: \.visual) {
            pendingPIN = PendingEdit(
                title: "Delete Last Scene",
                detail: "Removing the last visual scene deletes this scene list. Enter your PIN."
            ) {
                sceneFilters.remove(storageKey: current.storageKey)
                nav.pop()
                ToastCenter.shared.show("Scene list deleted")
            }
            return
        }
        pendingPIN = PendingEdit(
            title: "Remove Scene",
            detail: "Enter your PIN to remove this scene."
        ) {
            do {
                try sceneFilters.upsert(updated)
                ToastCenter.shared.show("Scene removed")
            } catch {
                ToastCenter.shared.show(error.localizedDescription, systemImage: "exclamationmark.triangle")
            }
        }
    }
}
