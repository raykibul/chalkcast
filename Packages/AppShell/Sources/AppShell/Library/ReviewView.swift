import AVFoundation
import LibraryKit
import SwiftUI

/// Content of a review window.
struct ReviewView: View {
    let review: ReviewController
    let model: ReviewModel

    var body: some View {
        if let recording = model.recording {
            VStack(spacing: 0) {
                ReviewHeader(review: review, model: model, recording: recording)
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 12)
                if recording.isMissing || model.playbackProblem != nil {
                    unavailable(recording)
                } else {
                    PlayerView(player: model.player)
                        .onTapGesture { model.togglePlayback() }
                        .accessibilityLabel("Video")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.black)
                    ReviewControls(review: review, model: model)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 14)
                }
            }
            .toolbar { toolbar(recording) }
        }
    }

    private func unavailable(_ recording: RecordingSummary) -> some View {
        ContentUnavailableView {
            Label(
                recording.isMissing ? "File Not Found" : "Can't Play This Recording",
                systemImage: recording.isMissing ? "questionmark.folder" : "exclamationmark.triangle"
            )
        } description: {
            Text(
                recording.isMissing
                    ? "The file was moved or deleted outside Chalkcast. Put it back in the recordings folder to see it here again."
                    : model.playbackProblem ?? ""
            )
        } actions: {
            Button("Open Recordings Folder") { review.openFolder() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ToolbarContentBuilder
    private func toolbar(_ recording: RecordingSummary) -> some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button("Show in Finder", systemImage: "folder") { Task { await review.revealInFinder() } }
                .help("Show the file in Finder")
                .disabled(recording.isMissing)
            Button("Copy File", systemImage: "doc.on.doc") { Task { await review.copyFile() } }
                .help("Copy the file, to paste it in Finder, Mail or a chat")
                .disabled(recording.isMissing)
            ShareButton(isEnabled: !recording.isMissing) { await review.filesToShare() }
            Button("Edit in Studio", systemImage: "film.stack") { Task { await review.openStudio() } }
                .help("Cut, rearrange and add other videos and pictures, then save a new video")
                .disabled(!model.canEdit)
            Menu("Export", systemImage: "square.and.arrow.down") {
                ForEach(ExportPreset.allCases, id: \.self) { preset in
                    Button(preset.title + "…") { Task { _ = await review.export(preset) } }
                }
            }
            .help("Save a copy in another size")
            .disabled(!model.canEdit)
            Button("Move to Trash", systemImage: "trash") { Task { await review.delete() } }
                .help(recording.isMissing ? "Remove from the library" : "Move to the Trash")
                .disabled(model.activity != nil)
        }
    }
}

/// Title, editable in place, and facts about the file.
private struct ReviewHeader: View {
    let review: ReviewController
    let model: ReviewModel
    let recording: RecordingSummary

    @FocusState private var isEditing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            TextField("Title", text: title)
                .textFieldStyle(.plain)
                .font(.title2.weight(.semibold))
                .focused($isEditing)
                .disabled(!model.canEdit)
                .onSubmit {
                    commit()
                    isEditing = false
                }
                .onExitCommand {
                    model.titleDraft = nil
                    isEditing = false
                }
                .help("Click to rename the recording and its file")
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(.quaternary.opacity(isEditing ? 1 : 0), in: .rect(cornerRadius: 6))
                .padding(.horizontal, -6)
            Text(recording.detailText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .defaultFocus($isEditing, review.startsWithTitle)
        .onChange(of: isEditing) { if !isEditing { commit() } }
    }

    private var title: Binding<String> {
        Binding {
            model.titleDraft ?? recording.title
        } set: {
            // Fields also report their old text, when they get the focus for example.
            if $0 != model.titleDraft ?? recording.title { model.titleDraft = $0 }
        }
    }

    private func commit() { Task { await review.commitTitle() } }
}

/// Playback, trimming and progress below the video.
private struct ReviewControls: View {
    let review: ReviewController
    let model: ReviewModel

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    model.togglePlayback()
                } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.borderless)
                .help(model.isPlaying ? "Pause (Space)" : "Play (Space)")
                .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
                TrimTimeline(model: model, takesFocus: !review.startsWithTitle)
                    .frame(height: 56)
                PlaybackClock(model: model)
            }
            // A fixed height, so that the video does not jump when a trim starts or ends.
            footer
                .frame(height: 50)
        }
    }

    @ViewBuilder private var footer: some View {
        if let activity = model.activity {
            ActivityRow(activity: activity) { model.cancelActivity() }
        } else if model.trim.isTrimmed, model.exported == nil {
            TrimRow(review: review, model: model)
        } else {
            HStack(spacing: 8) {
                if let exported = model.exported {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("Exported “\(exported.lastPathComponent)”").lineLimit(1).truncationMode(.middle)
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([exported]) }
                        .buttonStyle(.link)
                    if model.trim.isTrimmed {
                        Spacer()
                        Button("Back to Trimming") { model.dismissExported() }
                    }
                } else {
                    Text("Saved in your library. Drag the ends of the strip to trim.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { review.window.performClose(nil) }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}

private struct PlaybackClock: View {
    let model: ReviewModel

    var body: some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(TimeText.clock(model.currentTime, tenths: true))
            Text(TimeText.clock(model.trim.duration, tenths: true)).foregroundStyle(.secondary)
        }
        .font(.callout)
        .monospacedDigit()
        .frame(minWidth: 52, alignment: .trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(TimeText.spoken(model.currentTime)) of \(TimeText.spoken(model.trim.duration))"
        )
    }
}

private struct ActivityRow: View {
    let activity: ReviewModel.Activity
    let cancel: () -> Void

    private var name: String { activity.kind == .exporting ? "Exporting…" : "Trimming…" }

    var body: some View {
        HStack(spacing: 12) {
            Text(name)
            ProgressView(value: activity.progress)
                .accessibilityLabel(name)
            Text(activity.progress, format: .percent.precision(.fractionLength(0)))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
            Button("Cancel", action: cancel)
                .keyboardShortcut(.cancelAction)
        }
    }
}

/// What the chosen trim will really keep, and the choice of an exact cut.
private struct TrimRow: View {
    let review: ReviewController
    let model: ReviewModel

    private var description: TrimDescription? { model.plan.map(TrimDescription.init) }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.planProblem ?? description?.kept ?? "Checking where the video can be cut…")
                    .monospacedDigit()
                if let extra = description?.extra {
                    Text(extra).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                } else if model.isExact {
                    Text("An exact cut converts the video again, which takes longer.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .help(description?.extra ?? "")
            Spacer(minLength: 0)
            if model.isExact || description?.extra != nil {
                Toggle(
                    "Cut exactly",
                    isOn: Binding {
                        model.isExact
                    } set: {
                        model.setExact($0)
                    }
                )
                .toggleStyle(.checkbox)
                .help("Start exactly where you chose, by converting the video again. Slower than a quick cut.")
            }
            Button("Reset") { model.resetTrim() }
                .help("Keep the whole recording")
            Button("Save Trim…") { Task { await review.saveTrim() } }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("s")
                .help("Replace the recording by the part between the handles (⌘S)")
                .disabled(model.planProblem != nil)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Opens the macOS share sheet next to itself.
struct ShareButton: View {
    let isEnabled: Bool
    /// Asked for when the button is clicked. Nothing is shared if it returns none.
    let files: () async -> [URL]
    @State private var anchor = NSView()

    var body: some View {
        Button("Share", systemImage: "square.and.arrow.up") {
            Task {
                let files = await files()
                guard !files.isEmpty else { return }
                NSSharingServicePicker(items: files).show(relativeTo: .zero, of: anchor, preferredEdge: .minY)
            }
        }
        .background(AnchorView(view: anchor))
        .help("Share with AirDrop, Mail, Messages and other apps")
        .disabled(!isEnabled)
    }

    private struct AnchorView: NSViewRepresentable {
        let view: NSView
        func makeNSView(context: Context) -> NSView { view }
        func updateNSView(_ view: NSView, context: Context) {}
    }
}

/// Picture of a player, without controls.
struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerLayerView { PlayerLayerView(player: player) }
    func updateNSView(_ view: PlayerLayerView, context: Context) {}
}

final class PlayerLayerView: NSView {
    let playerLayer: AVPlayerLayer

    init(player: AVPlayer) {
        playerLayer = AVPlayerLayer(player: player)
        super.init(frame: .zero)
        playerLayer.videoGravity = .resizeAspect
        layer = playerLayer
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }
}
