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

    @State private var phoneSheet: PhoneSheet?
    @State private var received: String?
    @State private var pinRequest: FilterPINRequest?

    private enum PhoneSheet: String, Identifiable {
        case standaloneJSON
        case exportAll

        var id: String { rawValue }
    }

    var body: some View {
        SettingsGroup(header: "Import & Create", footer: "Import a MovieContentFilter (.mcf) or Glass JSON list from your phone, or add scene timestamps directly on TV for a recent release.") {
            SettingsRow(label: "Import Glass JSON from Phone", icon: "iphone") {
                phoneSheet = .standaloneJSON
            }
            SettingsRow(label: "Import .mcf / JSON for Recent Title", chevron: true, icon: "doc.badge.plus") {
                nav.push("Select Release") {
                    ReleaseImportPage(progress: progress)
                }
            }
            SettingsRow(label: "Create Scene List on TV", chevron: true, icon: "plus.circle") {
                let draft = SceneDraft()
                nav.push("New Scene List") {
                    ManualSceneListCreatePage(progress: progress, draft: draft)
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
                        let draft = SceneDraft()
                        nav.push(list.title ?? list.titleID) {
                            SceneListDetailPage(initialList: list, draft: draft)
                        }
                    }
                }
                SettingsRow(label: "Export All Lists to Phone", icon: "square.and.arrow.up") {
                    phoneSheet = .exportAll
                }
            }
        }
        .fullScreenCover(item: $phoneSheet, onDismiss: {
            guard let text = received else { return }
            received = nil
            pinRequest = importRequest { try SceneList.parseStandaloneJSON(text) }
        }) { sheet in
            switch sheet {
            case .standaloneJSON:
                PhoneInputSheet(
                    title: "Import Scene List",
                    prompt: "Paste a Glass scene list JSON file and send it to your Apple TV.",
                    multiline: true
                ) { text in
                    received = text
                    phoneSheet = nil
                } onDone: { phoneSheet = nil }

            case .exportAll:
                PhoneInputSheet(
                    title: "Export Scene Lists",
                    prompt: "Download your saved Glass scene lists.",
                    exportFilename: "glass-scene-lists.json",
                    exportText: sceneFilters.exportAllJSON()
                ) { phoneSheet = nil }
            }
        }
        .filterPINGate($pinRequest)
    }

    private func releaseDetail(_ list: SceneList) -> String {
        var bits: [String] = []
        if let s = list.season, let e = list.episode { bits.append("S\(s):E\(e)") }
        if !list.release.isEmpty { bits.append(list.release) }
        bits.append(SceneList.formatTime(list.duration))
        return bits.joined(separator: " · ")
    }
}

/// Checks an import and returns the PIN request that saves it, or shows why it can't be used.
@MainActor
private func importRequest(_ parse: () throws -> [SceneList]) -> FilterPINRequest? {
    do {
        let lists = try parse()
        let count = lists.reduce(0) { $0 + $1.scenes.filter(\.visual).count }
        let name = lists.count == 1 ? "\(lists[0].title ?? lists[0].titleID) (\(lists[0].release))" : "\(lists.count) titles"
        return FilterPINRequest(
            title: "Confirm Scene Import",
            detail: "Enter your PIN to save \(count) scenes for \(name)."
        ) { _ in
            do {
                for list in lists { try AppStores.shared.sceneFilters.upsert(list) }
                ToastCenter.shared.show("Imported \(count) scenes")
            } catch {
                ToastCenter.shared.show(error.localizedDescription, systemImage: "exclamationmark.triangle")
            }
        }
    } catch {
        ToastCenter.shared.show(error.localizedDescription, systemImage: "exclamationmark.triangle")
        return nil
    }
}

/// Text typed on a page that `TextEntryRow` leaves (and unmounts) to edit: it has to
/// outlive the page, so it is made by the action that opens it.
@MainActor
private final class SceneDraft: ObservableObject {
    @Published var title = ""
    @Published var titleID = ""
    @Published var releaseName = ""
    @Published var durationText = "1:30:00"
    @Published var startText = ""
    @Published var endText = ""
    @Published var template: SceneList?
}

/// Pick a release, paste its list on the phone, confirm with the PIN: all on one page.
private struct ReleaseImportPage: View {
    @ObservedObject var progress: ProgressStore
    @State private var phoneTarget: PhoneTarget?
    @State private var received: (text: String, target: SceneList)?
    @State private var pinRequest: FilterPINRequest?

    private struct PhoneTarget: Identifiable {
        let id = UUID()
        let list: SceneList
    }

    var body: some View {
        RecentReleasePickerPage(progress: progress) { picked in
            phoneTarget = PhoneTarget(list: picked)
        }
        .fullScreenCover(item: $phoneTarget, onDismiss: {
            guard let input = received else { return }
            received = nil
            pinRequest = importRequest { [try SceneList.parse(input.text, for: input.target)] }
        }) { chosen in
            let target = chosen.list
            PhoneInputSheet(
                title: "Import .mcf or JSON",
                prompt: "Paste a MovieContentFilter (.mcf) or Glass JSON scene list for \(target.title ?? target.titleID) (\(target.release)).",
                multiline: true
            ) { text in
                received = (text: text, target: target)
                phoneTarget = nil
            } onDone: { phoneTarget = nil }
        }
        .filterPINGate($pinRequest)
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
            // Only a release played on this Apple TV has the name playback is matched by.
            guard let link = row.lastLink else { continue }
            let hints = link.stream.behaviorHints
            let filename = hints?.filename
            let hash = hints?.videoHash
            let size = hints?.videoSize
            // The same label `SceneFilterStore.match` builds for the playing source.
            let release = filename ?? StreamEntry(stream: link.stream, addonName: link.addonName, addonID: "", index: 0).fullName
            guard !release.isEmpty else { continue }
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
                episodeID: row.type == "movie" ? nil : row.videoID,
                release: release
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
    @EnvironmentObject private var sceneFilters: SceneFilterStore
    @ObservedObject var draft: SceneDraft
    @State private var pinRequest: FilterPINRequest?

    var body: some View {
        SettingsGroup(header: "Title & Release", footer: "Pick a recent release so duration and filename match exactly, or enter them manually.") {
            SettingsRow(label: "Fill from Recent Title", value: draft.template?.title ?? "Choose", chevron: true) {
                nav.push("Select Release") {
                    RecentReleasePickerPage(progress: progress) { chosen in
                        draft.template = chosen
                        draft.title = chosen.title ?? chosen.titleID
                        draft.titleID = chosen.titleID
                        draft.releaseName = chosen.release
                        draft.durationText = SceneList.formatTime(chosen.duration)
                        nav.pop()
                    }
                }
            }
            TextEntryRow(label: "Title ID (IMDb)", text: $draft.titleID, placeholder: "tt1234567")
            TextEntryRow(label: "Title Name", text: $draft.title, placeholder: "Movie or Show")
            TextEntryRow(label: "Release / Filename", text: $draft.releaseName, placeholder: "Example.Release.mkv")
            TextEntryRow(label: "Duration (H:MM:SS)", text: $draft.durationText, placeholder: "1:45:00")
        }

        SettingsGroup(header: "First Nudity Scene", footer: "Enter timestamps as H:MM:SS, MM:SS, or seconds. You can add more scenes after saving.") {
            TextEntryRow(label: "Start time", text: $draft.startText, placeholder: "18:20")
            TextEntryRow(label: "End time", text: $draft.endText, placeholder: "18:55")
            SettingsRow(label: "Save Scene List", icon: "checkmark.circle") {
                save()
            }
        }
        .filterPINGate($pinRequest)
    }

    private func save() {
        guard let dur = SceneList.parseFlexibleTime(draft.durationText), dur > 0 else {
            ToastCenter.shared.show("Enter a valid duration", systemImage: "exclamationmark.triangle")
            return
        }
        guard let start = SceneList.parseFlexibleTime(draft.startText),
              let end = SceneList.parseFlexibleTime(draft.endText),
              end > start, end <= dur else {
            ToastCenter.shared.show("Enter a valid start and end time", systemImage: "exclamationmark.triangle")
            return
        }
        let cleanID = draft.titleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanRelease = draft.releaseName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty, !cleanRelease.isEmpty else {
            ToastCenter.shared.show("Title ID and Release are required", systemImage: "exclamationmark.triangle")
            return
        }
        let name = draft.title.isEmpty ? cleanID : draft.title
        var list = draft.template ?? SceneList(
            titleID: cleanID,
            title: name,
            duration: dur,
            filename: nil,
            videoHash: nil,
            videoSize: nil,
            release: cleanRelease
        )
        if list.release != cleanRelease {
            // Typed by hand: the recent title's own file identity no longer applies.
            list.filename = nil
            list.videoHash = nil
            list.videoSize = nil
        }
        list.titleID = cleanID
        list.title = name
        list.release = cleanRelease
        // The text has whole seconds only; keep the exact runtime unless it was edited.
        if SceneList.formatTime(list.duration) != draft.durationText { list.duration = dur }
        list.scenes = [SceneList.Scene(start: start, end: end, category: "nudity")]
        let created = list
        pinRequest = FilterPINRequest(title: "Save Scene List", detail: "Enter your PIN to save this scene list.") { _ in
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

/// Timing offset picker. Hosts its own PIN gate: the detail page is unmounted underneath.
private struct SceneOffsetPage: View {
    @EnvironmentObject private var sceneFilters: SceneFilterStore
    @EnvironmentObject private var nav: SettingsNav
    let list: SceneList
    @State private var pinRequest: FilterPINRequest?

    var body: some View {
        PickerPage(
            options: stride(from: -10.0, through: 10.0, by: 0.5).map { $0 },
            selected: list.offset ?? 0,
            title: { $0 == 0 ? "0.0 s" : String(format: "%+.1f s", $0) }
        ) { picked in
            var updated = list
            updated.offset = picked == 0 ? nil : picked
            let changed = updated
            pinRequest = FilterPINRequest(
                title: "Change Timing Offset",
                detail: "Enter your PIN to update the offset."
            ) { _ in
                do {
                    try sceneFilters.upsert(changed)
                    nav.pop()
                    ToastCenter.shared.show("Offset updated")
                } catch {
                    ToastCenter.shared.show(error.localizedDescription, systemImage: "exclamationmark.triangle")
                }
            }
        }
        .filterPINGate($pinRequest)
    }
}

/// Detail page for inspecting, editing, offsetting, exporting, or deleting one scene list.
private struct SceneListDetailPage: View {
    @EnvironmentObject private var sceneFilters: SceneFilterStore
    @EnvironmentObject private var nav: SettingsNav

    let initialList: SceneList
    @ObservedObject var draft: SceneDraft
    @State private var showExport = false
    @State private var pinRequest: FilterPINRequest?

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
                let list = current
                nav.push("Timing offset") {
                    SceneOffsetPage(list: list)
                }
            }
        }

        SettingsGroup(header: "Add Nudity Scene") {
            TextEntryRow(label: "Start time", text: $draft.startText, placeholder: "24:10")
            TextEntryRow(label: "End time", text: $draft.endText, placeholder: "24:45")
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
                pinRequest = FilterPINRequest(
                    title: "Delete Scene List",
                    detail: "Enter your PIN to remove this scene list."
                ) { _ in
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
                exportFilename: "glass-scenes.json",
                exportText: sceneFilters.exportJSON(for: current)
            ) { showExport = false }
        }
        .filterPINGate($pinRequest)
    }

    private func addScene() {
        guard let s = SceneList.parseFlexibleTime(draft.startText),
              let e = SceneList.parseFlexibleTime(draft.endText),
              e > s, e <= current.duration else {
            ToastCenter.shared.show("Enter valid start and end timestamps", systemImage: "exclamationmark.triangle")
            return
        }
        var updated = current
        updated.scenes.append(SceneList.Scene(start: s, end: e, category: "nudity"))
        updated.scenes.sort { $0.start < $1.start }
        pinRequest = FilterPINRequest(
            title: "Add Scene",
            detail: "Enter your PIN to add \(SceneList.formatTime(s)) – \(SceneList.formatTime(e))."
        ) { _ in
            do {
                try sceneFilters.upsert(updated)
                draft.startText = ""
                draft.endText = ""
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
            pinRequest = FilterPINRequest(
                title: "Delete Last Scene",
                detail: "Removing the last visual scene deletes this scene list. Enter your PIN."
            ) { _ in
                sceneFilters.remove(storageKey: current.storageKey)
                nav.pop()
                ToastCenter.shared.show("Scene list deleted")
            }
            return
        }
        pinRequest = FilterPINRequest(
            title: "Remove Scene",
            detail: "Enter your PIN to remove this scene."
        ) { _ in
            do {
                try sceneFilters.upsert(updated)
                ToastCenter.shared.show("Scene removed")
            } catch {
                ToastCenter.shared.show(error.localizedDescription, systemImage: "exclamationmark.triangle")
            }
        }
    }
}
