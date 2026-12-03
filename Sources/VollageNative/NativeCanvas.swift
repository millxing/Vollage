import SwiftUI
import AppKit

struct NativeCanvas: View {
    @State var model = CanvasModel()
    let request: UUID?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            ZStack {
                CanvasSurface(model: model)
                if model.clips.isEmpty && !model.performing && !model.resizingOutput {
                    ContentUnavailableView {
                        Label("Make a moving collage", systemImage: "rectangle.on.rectangle")
                    } description: { Text("Add videos or choose a folder. Your media stays on this Mac.") } actions: {
                        Button("Add Videos…") { model.chooseVideos() }
                        Button("Choose Folder…") { model.chooseFolder() }
                    }.preferredColorScheme(.dark)
                }
                VStack {
                    if model.busy {
                        HStack { ProgressView().controlSize(.small); Text(model.status); if model.status.hasPrefix("Preparing video") || model.status.hasPrefix("Preparing shuffle") { Button("Cancel") { model.cancelImport() } } }
                            .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8)).padding(16)
                    }
                    Spacer()
                    if model.recording != nil {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            HStack { Image(systemName: "record.circle.fill").foregroundStyle(.red); Text("Recording · \(Int(context.date.timeIntervalSince(model.recordingStarted)))s").monospacedDigit(); Button("Stop") { model.toggleRecording() } }
                                .padding(12).background(.black.opacity(0.9), in: RoundedRectangle(cornerRadius: 8)).foregroundStyle(.white).preferredColorScheme(.dark).padding(16)
                        }
                    } else if !model.busy && !model.performing && !model.status.isEmpty {
                        Text(model.status).font(.caption).lineLimit(2).padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8)).padding(8)
                    }
                }.allowsHitTesting(model.busy || model.recording != nil)
            }
            if !model.performing && model.sidebarVisible { InspectorView(model: model).frame(width: CanvasModel.sidebarWidth).disabled(model.busy) }
        }
        .ignoresSafeArea(.container, edges: (model.performing || model.fullscreen) ? .top : [])
        .background(Color.black)
        .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        .frame(minWidth: !model.performing && model.sidebarVisible ? 960 : 656, minHeight: 588)
        .navigationTitle(model.title)
        .focusedSceneValue(\.canvasModel, model)
        .background(WindowBinding(model: model))
        .background(EscapeHandler { model.exitPresentation() })
        .toolbar((model.performing || model.fullscreen) ? .hidden : .visible, for: .windowToolbar)
        .toolbar {
            Button("Add Videos", systemImage: "plus") { model.chooseVideos() }.help(ToolbarHelp.addVideos).disabled(!model.canEdit)
            Button(model.paused ? "Play All" : "Pause All", systemImage: model.paused ? "play.fill" : "pause.fill") { model.togglePlayback() }.help(ToolbarHelp.playback)
            Button(model.recording == nil ? "Record Output…" : "Stop Recording",
                   systemImage: model.recording == nil ? "record.circle" : "stop.circle.fill") {
                model.toggleRecording()
            }
            .help(ToolbarHelp.recording)
            .disabled(model.recording == nil && model.busy)
            Button("Undo", systemImage: "arrow.uturn.backward") { model.undo() }.disabled(model.undoStack.isEmpty || !model.canEdit).help(ToolbarHelp.undo)
            Button("Shuffle", systemImage: "shuffle") { model.shuffle() }.disabled(model.folder.isEmpty || model.busy).help(ToolbarHelp.shuffle)
            Spacer()
            Menu {
                Button("Save Project") { model.saveProject() }.keyboardShortcut("s")
                Button("Save Project As…") { model.saveProject(copy: true) }.keyboardShortcut("s", modifiers: [.command, .shift])
                OutputFrameMenu(model: model)
                Button("Save Screenshot…") { model.screenshot() }
                Button(model.recording == nil ? "Record Output…" : "Stop Recording") { model.toggleRecording() }
            } label: { Label("Save and Output", systemImage: "square.and.arrow.down") }.accessibilityLabel("Save and Output").help(ToolbarHelp.output)
            Button("Clean View", systemImage: "play.rectangle") { model.performing.toggle() }.help(ToolbarHelp.cleanView)
            Button("Fullscreen", systemImage: "arrow.up.left.and.arrow.down.right") { model.window?.toggleFullScreen(nil) }.help(ToolbarHelp.fullscreen)
            Button("Settings", systemImage: "gearshape") { openSettings() }.help(ToolbarHelp.settings)
            Button(model.sidebarVisible ? "Hide Right Sidebar" : "Show Right Sidebar", systemImage: "sidebar.right") {
                model.toggleSidebar()
            }.help(ToolbarHelp.sidebar)
        }
        .alert("Vollage", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) { Button("OK") { model.error = nil } } message: { Text(model.error ?? "") }
        .task {
            AppHub.open = { value in openWindow(value: value) }
            if !AppHub.models.contains(where: { $0 === model }) { AppHub.models.append(model) }
            if let request, let url = AppHub.pending.removeValue(forKey: request) { await model.load(url) }
            if let request, let recovered = AppHub.recoveries.removeValue(forKey: request) {
                model.apply(recovered.state); model.projectURL = recovered.project; model.changed(); model.status = "Recovered unsaved changes"; await RecoveryStore.shared.remove(recovered.id)
            }
            await AppHub.restoreOnce()
            await NativeChecks.runIfRequested(model)
        }
    }
}

struct OutputFrameMenu: View {
    let model: CanvasModel
    static let presets = [
        CGSize(width: 3840, height: 2160), CGSize(width: 3440, height: 1440),
        CGSize(width: 2560, height: 1440), CGSize(width: 1920, height: 1200),
        CGSize(width: 2048, height: 2048), CGSize(width: 1024, height: 1024)
    ]

    var body: some View {
        Menu("Resize Output Frame") {
            let document = model.document
            Button("Current · \(Int(document.canvasWidth)) × \(Int(document.canvasHeight))") {
                model.setCanvas(document.canvasWidth, document.canvasHeight)
            }
            Button("Window Size") { model.setCanvas(0, 0) }
            ForEach(Self.presets, id: \.self) { size in
                Button("\(Int(size.width)) × \(Int(size.height))") {
                    model.setCanvas(size.width, size.height)
                }
            }
            Divider()
            Button(model.resizingOutput ? "Done Resizing" : "Resize Manually") { model.toggleOutputResize() }
        }
        .disabled(!model.canEdit || model.recording != nil)
    }
}
