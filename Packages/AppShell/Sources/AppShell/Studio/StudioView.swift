import AppKit
import StudioKit
import SwiftUI

/// Content of a studio window: preview, playback, timeline and the settings of the selected clip.
struct StudioView: View {
    let studio: StudioController
    let model: StudioModel

    private var document: StudioDocument { model.document }

    var body: some View {
        VStack(spacing: 0) {
            preview
            StudioTransport(model: model)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
            Divider()
            StudioTimelineView(studio: studio, model: model)
                .frame(height: 150)
            Divider()
            StudioInspector(model: model)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .frame(minHeight: 44)
        }
        .disabled(model.isSaving)
        .overlay(alignment: .bottom) { if model.isSaving { savingBanner } }
        .toolbar { toolbar }
        .background { shortcuts }
    }

    private var preview: some View {
        ZStack {
            Color.black
            if document.timeline.isEmpty {
                ContentUnavailableView {
                    Label("Nothing on the Timeline", systemImage: "film.stack")
                } description: {
                    Text("Add a video or a picture to start.")
                } actions: {
                    Button("Add Video or Picture…") { Task { await studio.addMedia() } }
                }
            } else if let problem = model.previewProblem {
                ContentUnavailableView(
                    "Can't Show the Preview",
                    systemImage: "exclamationmark.triangle",
                    description: Text(problem)
                )
            } else {
                PlayerView(player: model.player)
                    .onTapGesture { model.togglePlayback() }
                    .accessibilityLabel("Preview")
            }
            if model.isBuilding {
                ProgressView()
                    .controlSize(.small)
                    .padding(10)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var savingBanner: some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            Text("Saving the edited video…")
            Button("Stop") { model.cancelSaving() }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: .capsule)
        .padding(.bottom, 16)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button("Add Video or Picture", systemImage: "plus") { Task { await studio.addMedia() } }
                .help("Add videos or pictures at the playhead")
                .disabled(model.isSaving)
            Button("Split", systemImage: "scissors") { model.edit { $0.splitAtPlayhead() } }
                .help("Cut the clip in two at the playhead")
                .disabled(!document.canSplit || model.isSaving)
            Button("Delete", systemImage: "trash") { model.edit { $0.deleteSelection() } }
                .help("Remove the selected clips")
                .disabled(document.selection.isEmpty || model.isSaving)
            Button("Save to Library", systemImage: "square.and.arrow.down") {
                Task { await studio.saveToLibrary() }
            }
            .help("Save the edited video as a new recording in the library")
            .disabled(document.timeline.isEmpty || model.isSaving)
        }
    }

    /// Keys that work anywhere in the window. The buttons are invisible; the toolbar and the menus show the commands.
    private var shortcuts: some View {
        Group {
            Button("Play or Pause") { model.togglePlayback() }
                .keyboardShortcut(.space, modifiers: [])
            Button("Split") { model.edit { $0.splitAtPlayhead() } }
                .keyboardShortcut("b")
            Button("Cut") { model.edit { $0.cutSelection() } }
                .keyboardShortcut("x")
            Button("Copy") { document.copySelection() }
                .keyboardShortcut("c")
            Button("Paste") { model.edit { $0.paste() } }
                .keyboardShortcut("v")
            Button("Delete") { model.edit { $0.deleteSelection() } }
                .keyboardShortcut(.delete, modifiers: [])
            Button("Select All") { document.selectAll() }
                .keyboardShortcut("a")
            Button("Undo") { model.edit { $0.undo() } }
                .keyboardShortcut("z")
            Button("Redo") { model.edit { $0.redo() } }
                .keyboardShortcut("z", modifiers: [.command, .shift])
            Button("Back One Second") { model.step(by: -1) }
                .keyboardShortcut(.leftArrow, modifiers: [])
            Button("Forward One Second") { model.step(by: 1) }
                .keyboardShortcut(.rightArrow, modifiers: [])
            Button("Move Earlier") { model.edit { $0.moveSelection(by: -1) } }
                .keyboardShortcut(.leftArrow, modifiers: .option)
            Button("Move Later") { model.edit { $0.moveSelection(by: 1) } }
                .keyboardShortcut(.rightArrow, modifiers: .option)
        }
        .disabled(model.isSaving)
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

/// Play, time, undo and zoom, between the preview and the timeline.
private struct StudioTransport: View {
    let model: StudioModel

    private var document: StudioDocument { model.document }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                model.togglePlayback()
            } label: {
                Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .frame(width: 24, height: 24)
            }
            .help(model.isPlaying ? "Pause" : "Play")
            .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
            .disabled(document.timeline.isEmpty || model.previewProblem != nil)
            Text(
                TimeText.clock(document.playhead, tenths: true) + " / "
                    + TimeText.clock(document.timeline.duration, tenths: true)
            )
            .monospacedDigit()
            .foregroundStyle(.secondary)
            Spacer()
            Button("Undo", systemImage: "arrow.uturn.backward") { model.edit { $0.undo() } }
                .help("Undo the last edit")
                .disabled(!document.canUndo)
            Button("Redo", systemImage: "arrow.uturn.forward") { model.edit { $0.redo() } }
                .help("Redo the edit")
                .disabled(!document.canRedo)
            Divider().frame(height: 16)
            Button("Zoom Out", systemImage: "minus.magnifyingglass") { model.changeZoom(by: 0.7) }
                .help("Show more of the timeline")
            Button("Zoom In", systemImage: "plus.magnifyingglass") { model.changeZoom(by: 1.4) }
                .help("Show the timeline in more detail")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
    }
}

/// The clips side by side, as long as they play, under a ruler that moves the playhead.
private struct StudioTimelineView: View {
    let studio: StudioController
    let model: StudioModel

    private var document: StudioDocument { model.document }
    private let rulerHeight: CGFloat = 22
    private let trackHeight: CGFloat = 84
    private let gap: CGFloat = 6

    var body: some View {
        ScrollView(.horizontal) {
            ZStack(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: gap) {
                    ruler
                    HStack(spacing: 0) {
                        ForEach(document.timeline.clips) { clip in
                            StudioClipView(
                                clip: clip,
                                isSelected: document.selection.contains(clip.id),
                                width: CGFloat(clip.duration * model.zoom),
                                height: trackHeight
                            )
                            .onTapGesture { location in choose(clip, at: location.x) }
                            .contextMenu { menu(for: clip) }
                        }
                    }
                    .frame(height: trackHeight)
                }
                playhead
            }
            // Room after the end, to put the playhead there and paste.
            .frame(width: contentWidth + 60, alignment: .leading)
            .contentShape(Rectangle())
            .dropDestination(for: URL.self) { files, location in
                model.seek(to: Double(location.x) / model.zoom)
                Task { await studio.add(files) }
                return true
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
        .background(.background.secondary)
    }

    private var contentWidth: CGFloat { CGFloat(document.timeline.duration * model.zoom) }

    private var ruler: some View {
        let step = Self.tickStep(zoom: model.zoom)
        let count = min(Int(document.timeline.duration / step) + 1, 2_000)
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(.quaternary)
            ForEach(0..<count, id: \.self) { index in
                VStack(alignment: .leading, spacing: 1) {
                    Rectangle().fill(.secondary).frame(width: 1, height: 6)
                    Text(TimeText.clock(Double(index) * step))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                .offset(x: CGFloat(Double(index) * step * model.zoom))
            }
        }
        .frame(width: contentWidth + 60, height: rulerHeight, alignment: .topLeading)
        .clipped()
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0).onChanged { value in
                model.pause()
                model.seek(to: Double(value.location.x) / model.zoom)
            }
        )
        .help("Click or drag to move the playhead")
        .accessibilityElement()
        .accessibilityLabel("Playhead")
        .accessibilityValue(TimeText.spoken(document.playhead))
        .accessibilityAdjustableAction { direction in
            model.step(by: direction == .increment ? 1 : -1)
        }
    }

    private var playhead: some View {
        Rectangle()
            .fill(Color.red)
            .frame(width: 2, height: rulerHeight + gap + trackHeight)
            .offset(x: CGFloat(document.playhead * model.zoom) - 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// Seconds between labels on the ruler, so they are at least 60 points apart.
    static func tickStep(zoom: Double) -> TimeInterval {
        let steps: [TimeInterval] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1_800, 3_600]
        return steps.first { $0 * zoom >= 60 } ?? 3_600
    }

    /// A click selects the clip and moves the playhead there. With Command or Shift it adds to the selection instead.
    private func choose(_ clip: StudioClip, at x: CGFloat) {
        let flags = NSEvent.modifierFlags
        let extending = flags.contains(.command) || flags.contains(.shift)
        document.select(clip.id, extending: extending)
        guard !extending, let start = document.timeline.start(of: clip.id) else { return }
        model.pause()
        model.seek(to: start + Double(x) / model.zoom)
    }

    @ViewBuilder
    private func menu(for clip: StudioClip) -> some View {
        Button("Cut") {
            prepare(clip)
            model.edit { $0.cutSelection() }
        }
        Button("Copy") {
            prepare(clip)
            document.copySelection()
        }
        Button("Paste at Playhead") { model.edit { $0.paste() } }
            .disabled(!document.canPaste)
        Divider()
        Button("Move Earlier") {
            prepare(clip)
            model.edit { $0.moveSelection(by: -1) }
        }
        Button("Move Later") {
            prepare(clip)
            model.edit { $0.moveSelection(by: 1) }
        }
        Divider()
        Button("Delete") {
            prepare(clip)
            model.edit { $0.deleteSelection() }
        }
    }

    /// A right click outside the selection acts on that clip alone, as in Finder.
    private func prepare(_ clip: StudioClip) {
        if !document.selection.contains(clip.id) { document.select(clip.id) }
    }
}

/// One clip on the timeline.
private struct StudioClipView: View {
    let clip: StudioClip
    let isSelected: Bool
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        VStack(alignment: .leading, spacing: 2) {
            Label(clip.title, systemImage: clip.kind == .movie ? "film" : "photo")
                .font(.caption.weight(.medium))
                .lineLimit(1)
            Text(TimeText.clock(clip.duration, tenths: true))
                .font(.caption2)
                .monospacedDigit()
                .opacity(0.8)
        }
        .foregroundStyle(.white)
        .padding(6)
        .frame(width: max(width - 2, 2), height: height, alignment: .topLeading)
        .background(clip.kind == .movie ? Color.blue.opacity(0.75) : Color.purple.opacity(0.75), in: shape)
        .overlay { shape.strokeBorder(isSelected ? Color.yellow : Color.clear, lineWidth: 3) }
        .clipShape(shape)
        .contentShape(shape)
        .padding(.trailing, 2)
        .help(clip.title)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Settings of the one selected clip: how long a picture stays, or which part of a video plays.
private struct StudioInspector: View {
    let model: StudioModel

    private var document: StudioDocument { model.document }

    var body: some View {
        let selected = document.selectedClips
        HStack(spacing: 24) {
            if selected.count == 1, let clip = selected.first {
                Label(clip.title, systemImage: clip.kind == .movie ? "film" : "photo")
                    .lineLimit(1)
                    .frame(maxWidth: 260, alignment: .leading)
                switch clip.kind {
                case .image: pictureSettings(clip)
                case .movie: movieSettings(clip)
                }
            } else if selected.count > 1 {
                Text("\(selected.count) clips selected")
            } else {
                Text("Select a clip to change it, or add a video or picture at the playhead.")
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
    }

    private func pictureSettings(_ clip: StudioClip) -> some View {
        Stepper(
            value: Binding(
                get: { clip.duration },
                set: { seconds in model.edit { $0.setDuration(of: clip.id, to: seconds) } }
            ),
            in: StudioClip.minimumDuration...StudioClip.maximumImageDuration,
            step: 0.5
        ) {
            Text("Shows for \(TimeText.clock(clip.duration, tenths: true))")
                .monospacedDigit()
        }
    }

    @ViewBuilder
    private func movieSettings(_ clip: StudioClip) -> some View {
        let length = clip.sourceDuration ?? clip.sourceEnd
        Stepper(
            value: Binding(
                get: { clip.sourceStart },
                set: { start in model.edit { $0.trim(clip.id, from: start, to: clip.sourceEnd) } }
            ),
            in: 0...max(0, clip.sourceEnd - StudioClip.minimumDuration),
            step: 0.1
        ) {
            Text("Starts at \(TimeText.clock(clip.sourceStart, tenths: true))")
                .monospacedDigit()
        }
        .help("Where this clip starts in its video")
        Stepper(
            value: Binding(
                get: { clip.sourceEnd },
                set: { end in model.edit { $0.trim(clip.id, from: clip.sourceStart, to: end) } }
            ),
            in: min(clip.sourceStart + StudioClip.minimumDuration, length)...length,
            step: 0.1
        ) {
            Text("Ends at \(TimeText.clock(clip.sourceEnd, tenths: true))")
                .monospacedDigit()
        }
        .help("Where this clip ends in its video")
    }
}
