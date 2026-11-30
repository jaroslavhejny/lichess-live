import SwiftUI
import WidgetKit
import UserNotifications
import AppKit

final class NotificationDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate, ObservableObject {
    @Published var openMainRequested = false
    var model: AppModel?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { model?.shutdown() }
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
        WidgetCenter.shared.reloadAllTimelines()
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        if urls.contains(where: { $0.scheme == "chessbroadcast" && $0.host == "open" }) {
            openMainRequested = true
        }
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner]
    }
}

@main
struct ChessWidgetApp: App {
    @NSApplicationDelegateAdaptor(NotificationDelegate.self) private var notificationDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("Chess Broadcast", id: "main") {
            ContentView(model: model, engine: model.engine)
                .onAppear { notificationDelegate.model = model; model.start() }
                .onOpenURL { url in
                    if url.scheme == "chessbroadcast" && url.host == "open" {
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }
        }.windowResizability(.contentMinSize)
        MenuBarExtra {
            MenuBarContent(model: model)
        } label: {
            MenuBarLabel(delegate: notificationDelegate)
        }
    }
}

private struct MenuBarLabel: View {
    @ObservedObject var delegate: NotificationDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(nsImage: menuBarBishop)
            .accessibilityLabel("Chess Broadcast")
            .onAppear { openMainIfRequested() }
            .onChange(of: delegate.openMainRequested) { _, _ in openMainIfRequested() }
    }

    private func openMainIfRequested() {
        guard delegate.openMainRequested else { return }
        delegate.openMainRequested = false
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

private let menuBarBishop: NSImage = {
    let size = NSSize(width: 22, height: 22)
    let image = NSImage(size: size, flipped: false) { rect in
        NSImage(named: "wB")?.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.85)
        return true
    }
    image.isTemplate = false
    return image
}()

struct MenuBarContent: View {
    @ObservedObject var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @AppStorage("moveNotificationsEnabled") private var notificationsEnabled = false
    var body: some View {
        Text(model.selection?.name ?? "No game selected")
        Text(model.streamStatus.isEmpty ? "Not monitoring" : model.streamStatus)
        Divider()
        Toggle("Notifications", isOn: Binding(
            get: { notificationsEnabled },
            set: { enabled in
                if enabled { Task { await model.enableNotifications() } }
                else { notificationsEnabled = false }
            }
        ))
        Divider()
        if let url = model.selectedGameURL {
            Link("Open Game", destination: url)
        } else {
            Button("Open Game") {}.disabled(true)
        }
        Button("Open Chess Broadcast") { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
        Button("Quit Chess Broadcast") { model.shutdown(); NSApp.terminate(nil) }
    }
}

struct ContentView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var engine: StockfishEngine
    @State private var showSettings = false
    @State private var tvChannel = "best"
    @State private var engineButtonHovered = false
    @AppStorage("moveNotificationsEnabled") private var notificationsEnabled = false
    @AppStorage("liveBroadcastsOnly") private var liveBroadcastsOnly = false
    @AppStorage("runningGamesOnly") private var runningGamesOnly = false
    @AppStorage("showGameBoard") private var showGameBoard = false
    @AppStorage("gameBoardSize") private var gameBoardSize = 160
    @AppStorage("engineEnabled") private var engineEnabled = true

    private var broadcasts: [Broadcast] { model.broadcasts }
    private var games: [Game] { model.games }
    private var selection: Selection? { model.selection }
    private var streamStatus: String { model.streamStatus }
    private var broadcastClock: BroadcastClock? { model.broadcastClock }
    private var message: String { model.message }
    private var loading: Bool { model.loading }
    private var roundID: String { model.roundID }
    private var visibleBroadcasts: [Broadcast] {
        liveBroadcastsOnly ? broadcasts.filter { $0.round.ongoing == true } : broadcasts
    }
    private var visibleGames: [Game] {
        guard runningGamesOnly else { return games }
        guard broadcasts.first(where: { $0.id == roundID })?.round.ongoing == true else { return [] }
        return games.filter { $0.status == "*" }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Chess Broadcast").font(.headline)
                if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                   let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                    Text("\(version) (\(build))").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if selection != nil {
                    Circle().fill(streamStatus == "Live broadcast connected" || streamStatus.hasPrefix("Lichess TV ·") || streamStatus.hasPrefix("Player game connected") ? Color.green : Color.secondary).frame(width: 7, height: 7)
                    Text(streamStatus.isEmpty ? "Connecting…" : streamStatus).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Button { showGameBoard.toggle() } label: { Image(systemName: showGameBoard ? "square.grid.3x3.fill" : "square.grid.3x3") }
                    .help(showGameBoard ? "Hide board" : "Show board")
                Button { showSettings = true } label: { Image(systemName: "gearshape") }.help("Settings")
            }
            .buttonStyle(.borderless).padding(.horizontal, 18).padding(.vertical, 12)
            Divider()
            HStack(spacing: 0) {
                sidebar.frame(width: 250)
                Divider()
                gameDetail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 800, minHeight: 520)
        .onAppear {
            model.start()
            if let round = selection?.round, round.hasPrefix("tv:") { tvChannel = String(round.dropFirst(3)) }
        }
        .sheet(isPresented: $showSettings) {
            TokenSettings(model: model) {
                model.tokenChanged()
                WidgetCenter.shared.reloadAllTimelines()
                Task { await model.loadBroadcasts(); await model.loadGames(model.roundID) }
            }
        }
        .onChange(of: model.roundID) { _, id in Task { await model.loadGames(id) } }
        .onChange(of: liveBroadcastsOnly) { _, enabled in
            if enabled, !roundID.isEmpty, !visibleBroadcasts.contains(where: { $0.id == roundID }) { model.roundID = "" }
        }
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Lichess TV", systemImage: "tv").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Picker("Channel", selection: $tvChannel) {
                        Text("Best").tag("best")
                        Text("Bullet").tag("bullet")
                        Text("Blitz").tag("blitz")
                        Text("Rapid").tag("rapid")
                        Text("Classical").tag("classical")
                    }.labelsHidden()
                    Button(selection?.round == "tv:\(tvChannel)" ? "Watching" : "Watch TV") { model.selectTV(tvChannel) }
                        .disabled(selection?.round == "tv:\(tvChannel)")
                }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("BROADCASTS").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Spacer()
                        Button { Task { await model.loadBroadcasts(); await model.loadGames(roundID) } } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless).disabled(loading).help("Refresh broadcasts")
                    }
                    Picker("Broadcast", selection: $model.roundID) {
                        Text("Select a broadcast").tag("")
                        ForEach(visibleBroadcasts) { broadcast in Text(broadcast.label).tag(broadcast.id) }
                    }.labelsHidden()
                    Toggle("Live broadcasts only", isOn: $liveBroadcastsOnly).font(.caption)
                    if !roundID.isEmpty { Toggle("Running games only", isOn: $runningGamesOnly).font(.caption) }
                    if visibleGames.isEmpty && !games.isEmpty { Text("No running games in this round.").font(.caption).foregroundStyle(.secondary) }
                    ForEach(visibleGames) { game in
                        let selected = selection?.round == roundID && selection?.game == game.id
                        Button { model.select(game) } label: {
                            HStack(alignment: .top, spacing: 7) {
                                Circle().fill(selected ? Color.white : Color.green).frame(width: 6, height: 6).padding(.top, 5)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(game.listLabel).lineLimit(2)
                                    Text(game.status == "*" ? (broadcasts.first(where: { $0.id == roundID })?.round.ongoing == true ? "In progress" : "Upcoming") : (game.status == nil ? "Status unknown" : "Finished"))
                                        .font(.caption2).opacity(0.75)
                                }
                                Spacer(minLength: 0)
                            }.font(.caption).foregroundStyle(selected ? Color.white : Color.primary)
                                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                                .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        }.buttonStyle(.plain)
                    }
                }
                Divider()
                FollowedPlayersView(model: model.followed, selectedGameID: selection?.round == "" ? selection?.game : nil) { model.selectPlayerGame($0) }
                if selection?.round == "" { Text("Player games are delayed by Lichess and checked every 30 seconds.").font(.caption2).foregroundStyle(.secondary) }
                if loading { ProgressView().controlSize(.small) }
                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }.background(Color(nsColor: .controlBackgroundColor))
    }

    private var gameDetail: some View {
            VStack(alignment: .leading, spacing: 16) {
                if let selection {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(selection.name).font(.title3.weight(.semibold)).textSelection(.enabled)
                        HStack {
                            Text(streamStatus.isEmpty ? "Connecting…" : streamStatus)
                            if let timeControl = model.tvTimeControl, selection.round.hasPrefix("tv:") { Text("·  \(timeControl)") }
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    HStack(alignment: .top, spacing: 20) {
                        if showGameBoard {
                            VStack(alignment: .leading, spacing: 10) {
                                if let position = model.currentPosition {
                                    BoardView(fen: position.fen, lastMoveSquares: position.lastMoveSquares)
                                        .frame(width: CGFloat(gameBoardSize), height: CGFloat(gameBoardSize))
                                        .clipShape(RoundedRectangle(cornerRadius: 5))
                                } else {
                                    ContentUnavailableView("Waiting for position", systemImage: "square.grid.3x3")
                                        .frame(width: CGFloat(gameBoardSize), height: CGFloat(gameBoardSize))
                                }
                                Picker("Board size", selection: $gameBoardSize) {
                                    Text("Small").tag(100); Text("Medium").tag(160); Text("Large").tag(240)
                                }.labelsHidden().pickerStyle(.segmented).frame(width: max(200, CGFloat(gameBoardSize)))
                            }
                        }
                        VStack(alignment: .leading, spacing: 12) {
                            if let position = model.currentPosition {
                                if let white = position.white { playerCard("White", name: white, rating: position.whiteRating) }
                                if let black = position.black { playerCard("Black", name: black, rating: position.blackRating) }
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text("ENGINE").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                                    Spacer()
                                    Button { model.setEngineEnabled(!engineEnabled) } label: {
                                        Group {
                                            if engine.isTransitioning {
                                                HStack(spacing: 6) {
                                                    ProgressView().controlSize(.small)
                                                    Text(engineEnabled ? "Starting…" : "Stopping…")
                                                }
                                            } else {
                                                Label(engineEnabled ? "Stop" : "Start", systemImage: engineEnabled ? "stop.fill" : "play.fill")
                                                    .foregroundStyle(engineEnabled ? Color.red : Color.green)
                                            }
                                        }
                                        .font(.system(size: 12, weight: .semibold))
                                        .padding(.horizontal, 12).frame(minWidth: 76, minHeight: 36)
                                        .background((engineEnabled ? Color.red : Color.green).opacity(engineButtonHovered ? 0.2 : 0.1), in: RoundedRectangle(cornerRadius: 8))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(EngineControlButtonStyle())
                                    .disabled(engine.isTransitioning)
                                    .onHover { engineButtonHovered = $0 }
                                    .help(engineEnabled ? "Stop engine" : "Start engine")
                                    .accessibilityLabel(engineEnabled ? "Stop engine" : "Start engine")
                                }
                                Text(engine.evaluation ?? "—").font(.title.monospacedDigit().weight(.semibold))
                                HStack(spacing: 5) {
                                    Circle().fill(engineEnabled ? Color.green : Color.secondary).frame(width: 6, height: 6)
                                    Text(engineEnabled ? "Engine on" : "Engine off").fontWeight(.medium)
                                    if engineEnabled { Text("· \(engine.status)") }
                                }.font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                            if let broadcastClock { ClockPanel(clock: broadcastClock).padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 10)) }
                            if let move = model.currentPosition?.lastMove {
                                LabeledContent("Last move", value: move).font(.callout).padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                            }
                            if let url = model.selectedGameURL { Link("Open on Lichess ↗", destination: url).font(.caption) }
                        }.frame(minWidth: 180, maxWidth: 300)
                    }
                } else {
                    ContentUnavailableView("No game selected", systemImage: "square.grid.3x3", description: Text("Choose Lichess TV, a broadcast or a followed player."))
                        .frame(maxWidth: .infinity, minHeight: 300)
                }
                Toggle("Notifications", isOn: Binding(get: { notificationsEnabled }, set: { enabled in
                    if enabled { Task { await model.enableNotifications() } } else { notificationsEnabled = false }
                })).font(.caption)
                Text("The widget updates periodically; macOS controls the refresh schedule.").font(.caption2).foregroundStyle(.secondary)
            }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func playerCard(_ color: String, name: String, rating: Int?) -> some View {
        HStack(spacing: 10) {
            Circle().fill(color == "White" ? Color.white : Color.primary).frame(width: 11, height: 11).overlay(Circle().stroke(.secondary, lineWidth: 0.5))
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.callout.weight(.semibold)).lineLimit(1)
                Text(color + (rating.map { " · \($0)" } ?? "")).font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
        }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }

}

private struct EngineControlButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

@MainActor
final class AppModel: ObservableObject {
    let engine = StockfishEngine()
    let followed = FollowedPlayersModel()
    @Published var broadcasts: [Broadcast] = []
    @Published var games: [Game] = []
    @Published var roundID = ""
    @Published var message = ""
    @Published var selection = loadSelection()
    @Published var loading = false
    @Published var streamStatus = ""
    @Published var broadcastClock: BroadcastClock?
    @Published var tvTimeControl: String?
    @Published var currentPosition: SavedPosition? = loadSelection().flatMap { loadPosition(for: $0) }
    private var lastEvaluation: (score: Int, ply: Int)?
    private var clockText: String?
    private var currentNotificationTitle = "Chess Broadcast"
    @AppStorage("moveNotificationsEnabled") private var notificationsEnabled = false
    @AppStorage("streamRetryAfter") private var streamRetryAfter = 0.0
    @AppStorage("streamRateLimitDelay") private var streamRateLimitDelay = 0.0
    @AppStorage("engineEnabled") private var engineEnabled = true
    var selectedGameURL: URL? {
        guard let selection else { return nil }
        if let url = selection.gameURL { return url }
        return broadcasts.first(where: { $0.id == selection.round })?.round.url?.appendingPathComponent(selection.game)
    }
    private var monitoringTask: Task<Void, Never>?
    private var startupTask: Task<Void, Never>?
    private var tvDetailsTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        engine.setEnabled(engineEnabled)
        engine.onEvaluation = { [weak self] score, ply, _ in
            guard let self else { return }
            if let selection = self.selection, let fen = self.engine.evaluatedFEN, let evaluation = self.engine.evaluation,
               saveEvaluation(evaluation, fen: fen, for: selection) {
                WidgetCenter.shared.reloadTimelines(ofKind: "ChessPositionBoardV3")
            }
            if let previous = self.lastEvaluation, ply == previous.ply + 1 {
                let change = score - previous.score
                let movedWhite = !ply.isMultiple(of: 2)
                let gameTitle = self.currentNotificationTitle
                let clocks = self.clockText
                if (movedWhite ? -change : change) >= 100 {
                    Task { await self.notifyEvaluation(title: "Possible blunder", previous: previous.score, current: score, gameTitle: gameTitle, clocks: clocks) }
                } else if abs(change) >= 50 {
                    Task { await self.notifyEvaluation(title: "Evaluation change", previous: previous.score, current: score, gameTitle: gameTitle, clocks: clocks) }
                }
            }
            self.lastEvaluation = (score, ply)
        }
        followed.start()
        restartMonitoring()
        startupTask = Task {
            await loadBroadcasts()
            if roundID.isEmpty, let selection,
               broadcasts.contains(where: { $0.id == selection.round && $0.round.ongoing == true }) {
                roundID = selection.round
            }
        }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.suspendForSleep() }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.wake() }
        })
    }
    private func restartMonitoring() {
        tvDetailsTask?.cancel()
        tvDetailsTask = nil
        tvTimeControl = nil
        let previousTask = monitoringTask
        previousTask?.cancel()
        monitoringTask = Task {
            await previousTask?.value
            guard !Task.isCancelled else { return }
            await monitorSelection()
        }
    }
    func tokenChanged() { followed.restart(); restartMonitoring() }
    func setEngineEnabled(_ enabled: Bool) {
        engineEnabled = enabled
        lastEvaluation = nil
        engine.setEnabled(enabled)
        if !enabled, let selection {
            clearEvaluation(for: selection)
            currentPosition = loadPosition(for: selection)
            WidgetCenter.shared.reloadTimelines(ofKind: "ChessPositionBoardV3")
        } else if enabled, let position = currentPosition {
            let fields = position.fen.split(separator: " ")
            let fullMove = fields.count > 5 ? Int(fields[5]) ?? 1 : 1
            let ply = max(0, (fullMove - 1) * 2 + (fields.count > 1 && fields[1] == "b" ? 1 : 0))
            engine.analyze(fen: position.fen, ply: ply)
        }
    }
    private func suspendForSleep() {
        monitoringTask?.cancel()
        followed.suspend()
        lastEvaluation = nil
        engine.reset()
        streamStatus = "Mac sleeping; reconnecting after wake."
    }
    private func wake() { followed.restart(); restartMonitoring() }
    func shutdown() {
        tvDetailsTask?.cancel(); tvDetailsTask = nil
        monitoringTask?.cancel(); monitoringTask = nil
        startupTask?.cancel(); startupTask = nil
        followed.suspend()
        engine.shutdown()
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observers.removeAll()
    }

    @MainActor func loadBroadcasts() async {
        loading = true
        defer { loading = false }
        do { broadcasts = try await fetchBroadcasts(); message = broadcasts.isEmpty ? "No broadcasts are available." : "" }
        catch { message = "Could not load broadcasts: \(error.localizedDescription)" }
    }
    @MainActor func loadGames(_ id: String) async {
        games = []
        guard !id.isEmpty else { return }
        do {
            let loaded = try await fetchGames(round: id)
            guard roundID == id else { return }
            games = loaded
            message = loaded.isEmpty ? "No games are available in this round." : ""
        } catch { if roundID == id { message = "Could not load games: \(error.localizedDescription)" } }
    }
    func select(_ game: Game) {
        if selection?.round != roundID || selection?.game != game.id {
            engine.reset()
            lastEvaluation = nil
            clockText = nil
            broadcastClock = nil
            currentNotificationTitle = "Chess Broadcast"
        }
        let gameURL = broadcasts.first(where: { $0.id == roundID })?.round.url?.appendingPathComponent(game.id)
        let selected = Selection(round: roundID, game: game.id, name: game.label, gameURL: gameURL)
        guard let groupID, !groupID.isEmpty, let defaults = UserDefaults(suiteName: groupID), let data = try? JSONEncoder().encode(selected) else {
            message = "Could not save the selection for the widget."
            return
        }
        defaults.set(data, forKey: selectionKey)
        if let fen = game.fen {
            savePosition(fen, for: selected, white: game.players?.first?.name, black: game.players?.dropFirst().first?.name, whiteRating: game.players?.first?.rating, blackRating: game.players?.dropFirst().first?.rating)
        }
        selection = selected
        currentPosition = loadPosition(for: selected)
        restartMonitoring()
        message = "Game selected. Add or refresh the Chess Position & Game widget."
        WidgetCenter.shared.reloadAllTimelines()
    }

    func selectPlayerGame(_ player: FollowedPlayer) {
        guard let gameURL = player.gameURL, let gameID = player.status?.playingId,
              let groupID, !groupID.isEmpty, let defaults = UserDefaults(suiteName: groupID) else { return }
        let selected = Selection(round: "", game: gameID, name: player.user.username + "'s game", gameURL: gameURL)
        guard let data = try? JSONEncoder().encode(selected) else { return }
        engine.reset()
        lastEvaluation = nil
        clockText = nil
        broadcastClock = nil
        currentNotificationTitle = "Chess Broadcast"
        defaults.set(data, forKey: selectionKey)
        selection = selected
        currentPosition = loadPosition(for: selected)
        restartMonitoring()
        message = "Watching \(player.user.username)'s game with Lichess's spectator delay."
        WidgetCenter.shared.reloadAllTimelines()
    }

    func selectTV(_ channel: String) {
        guard ["best", "bullet", "blitz", "rapid", "classical"].contains(channel),
              let groupID, !groupID.isEmpty, let defaults = UserDefaults(suiteName: groupID) else { return }
        let selected = Selection(round: "tv:\(channel)", game: channel, name: "Lichess TV · \(channel.capitalized)", gameURL: URL(string: "https://lichess.org/tv/\(channel)"))
        guard let data = try? JSONEncoder().encode(selected) else { return }
        engine.reset()
        lastEvaluation = nil
        clockText = nil
        broadcastClock = nil
        defaults.set(data, forKey: selectionKey)
        selection = selected
        currentPosition = loadPosition(for: selected)
        restartMonitoring()
        message = "Watching Lichess TV · \(channel.capitalized)."
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func monitorTV(_ selected: Selection) async throws {
        let channel = String(selected.round.dropFirst(3))
        var white: String?
        var black: String?
        var whiteRating: Int?
        var blackRating: Int?
        var lastFEN: String?
        try await streamTV(channel, onConnected: { [self] in
            streamStatus = "Lichess TV connected"
            streamRetryAfter = 0
            streamRateLimitDelay = 0
        }) { [self] event in
            guard !Task.isCancelled, let fen = event.d.fen else { return }
            if event.t == "featured" {
                tvDetailsTask?.cancel()
                tvTimeControl = nil
                engine.reset()
                lastEvaluation = nil
                lastFEN = nil
                white = event.d.players?.first(where: { $0.color == "white" })?.name
                black = event.d.players?.first(where: { $0.color == "black" })?.name
                whiteRating = event.d.players?.first(where: { $0.color == "white" })?.rating
                blackRating = event.d.players?.first(where: { $0.color == "black" })?.rating
                if let id = event.d.id, id.count == 8, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
                   var current = selection, current.round == selected.round, current.game == selected.game,
                   let groupID, let defaults = UserDefaults(suiteName: groupID) {
                    current.gameURL = URL(string: "https://lichess.org/\(id)")
                    if let white, let black { current.name = "\(white) – \(black)" }
                    if let data = try? JSONEncoder().encode(current) { defaults.set(data, forKey: selectionKey); selection = current }
                    tvDetailsTask = Task { [weak self] in
                        guard let self else { return }
                        do {
                            let info = try await fetchTVGameDetails(id)
                            guard !Task.isCancelled, let label = info.timeControl,
                                  self.selection?.round == current.round, self.selection?.gameURL == current.gameURL else { return }
                            self.tvTimeControl = label
                            saveTimeControl(label, for: current)
                            WidgetCenter.shared.reloadTimelines(ofKind: "ChessPositionBoardV3")
                        } catch { /* The game remains watchable when its details are unavailable. */ }
                    }
                }
            } else if event.t != "fen" { return }
            let secondsWhite = event.d.wc ?? event.d.players?.first(where: { $0.color == "white" })?.seconds
            let secondsBlack = event.d.bc ?? event.d.players?.first(where: { $0.color == "black" })?.seconds
            let clocks = "\(secondsWhite.map { BroadcastClock.format($0) } ?? "?") – \(secondsBlack.map { BroadcastClock.format($0) } ?? "?")"
            if let white, let black { currentNotificationTitle = "\(white) – \(black)" }
            clockText = visibleClocks(clocks)
            let fields = fen.split(separator: " ")
            let fullMove = fields.count > 5 ? Int(fields[5]) ?? 1 : 1
            let ply = max(0, (fullMove - 1) * 2 + (fields.count > 1 && fields[1] == "b" ? 1 : 0))
            if lastFEN != fen {
                if event.t == "fen", lastFEN != nil, let move = event.d.lm, notificationsEnabled {
                    let content = UNMutableNotificationContent()
                    content.title = currentNotificationTitle
                    content.body = move + (clockText.map { "  \($0)" } ?? "")
                    do { try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) }
                    catch { message = "Could not send notification: \(error.localizedDescription)" }
                }
                let move = event.d.lm ?? event.d.lastMove
                savePosition(fen, for: selected, white: white, black: black, lastMove: move, clocks: clocks, resetTimeControl: event.t == "featured", lastMoveSquares: move, whiteRating: whiteRating, blackRating: blackRating)
                engine.analyze(fen: fen, ply: ply)
                lastFEN = fen
            } else {
                savePosition(fen, for: selected, white: white, black: black, clocks: clocks)
            }
            let game = StreamGame(gameURL: nil, moves: [], result: nil, fen: fen, clocks: clocks, white: white, black: black)
            currentPosition = loadPosition(for: selected)
            broadcastClock = BroadcastClock(game: game)
            streamStatus = "Lichess TV · \(channel.capitalized)"
            WidgetCenter.shared.reloadTimelines(ofKind: "ChessPositionBoardV3")
        }
    }

    @MainActor func enableNotifications() async {
        do {
            let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
            notificationsEnabled = allowed
            if !allowed { message = "Notifications are disabled in System Settings. Allow them there to enable move notifications." }
        } catch {
            notificationsEnabled = false
            message = "Could not enable notifications: \(error.localizedDescription)"
        }
    }

    func notificationTitle(_ game: StreamGame, fallback: String) -> String {
        func shortName(_ name: String) -> String {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if let comma = trimmed.firstIndex(of: ",") { return String(trimmed[..<comma]) }
            return trimmed.split(separator: " ").last.map(String.init) ?? trimmed
        }
        if let white = game.white, let black = game.black { return "\(shortName(white)) – \(shortName(black))" }
        return fallback.replacingOccurrences(of: #"\s*\(\d+\)"#, with: "", options: .regularExpression)
    }

    func notifyMove(_ game: StreamGame, previous: StreamGame, fallbackName: String, evaluation: String?) async {
        guard notificationsEnabled else { return }
        let content = UNMutableNotificationContent()
        content.title = notificationTitle(game, fallback: fallbackName)
        let moveText: String
        if game.moves.count == previous.moves.count + 1, let move = game.moves.last {
            let ply = game.moves.count
            moveText = "\((ply + 1) / 2)\(ply.isMultiple(of: 2) ? "..." : ".") \(move)"
        } else {
            moveText = "\(game.moves.count - previous.moves.count) new moves"
        }
        content.body = moveText + (visibleClocks(game.clocks).map { "  \($0)" } ?? "") + (evaluation.map { "  \($0)" } ?? "")
        do { try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) }
        catch { await MainActor.run { message = "Could not send notification: \(error.localizedDescription)" } }
    }

    func notifyEvaluation(title: String, previous: Int, current: Int, gameTitle: String, clocks: String?) async {
        guard notificationsEnabled else { return }
        func label(_ score: Int) -> String {
            if abs(score) >= 100_000 { return score > 0 ? "mate for White" : "mate for Black" }
            return String(format: "%+.2f", Double(score) / 100)
        }
        let content = UNMutableNotificationContent()
        content.title = gameTitle
        content.body = "\(title) · \(label(previous)) → \(label(current))" + (clocks.map { " · \($0)" } ?? "")
        do { try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) }
        catch { await MainActor.run { message = "Could not send notification: \(error.localizedDescription)" } }
    }

    func notifyFinished(_ game: StreamGame, name: String) async {
        guard notificationsEnabled, let result = game.result else { return }
        let content = UNMutableNotificationContent()
        content.title = notificationTitle(game, fallback: name)
        content.body = "Game finished · \(result)" + (visibleClocks(game.clocks).map { " · \($0)" } ?? "")
        do { try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) }
        catch { await MainActor.run { message = "Could not send notification: \(error.localizedDescription)" } }
    }

    func updateWidgetPosition(_ game: StreamGame, for selected: Selection) {
        guard let fen = game.fen else {
            streamStatus = "Connected; could not calculate the board position."
            return
        }
        let lastMove: String? = game.moves.last.map { move in
            let ply = game.moves.count
            return "\((ply + 1) / 2)\(ply.isMultiple(of: 2) ? "..." : ".") \(move)"
        }
        savePosition(fen, for: selected, white: game.white, black: game.black, lastMove: lastMove, clocks: game.clocks, lastMoveSquares: game.lastMoveSquares, whiteRating: game.whiteRating, blackRating: game.blackRating)
        currentPosition = loadPosition(for: selected)
        engine.analyze(fen: fen, ply: game.moves.count)
        WidgetCenter.shared.reloadTimelines(ofKind: "ChessPositionBoardV3")
    }

    func monitorSelection() async {
        guard let selected = selection else { return }
        var previous: StreamGame?
        var needsClockSync = true
        while !Task.isCancelled {
            let wait = streamRetryAfter - Date().timeIntervalSince1970
            if wait > 0 {
                streamStatus = "Lichess rate limit; retrying in \(Int(ceil(wait))) seconds."
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            }
            do {
                streamStatus = "Connecting to the broadcast…"
                if selected.round.hasPrefix("tv:") {
                    try await monitorTV(selected)
                    if Task.isCancelled { return }
                    streamStatus = "Lichess TV disconnected; reconnecting…"
                    try await Task.sleep(for: .seconds(5))
                    continue
                }
                let onConnected: () async -> Void = { [self] in
                    guard !Task.isCancelled else { return }
                    needsClockSync = true
                    previous = nil
                    lastEvaluation = nil
                    engine.reset()
                    streamRetryAfter = 0
                    streamRateLimitDelay = 0
                    streamStatus = selected.round.isEmpty ? "Connected; player game is delayed" : "Connected; waiting for the selected game…"
                }
                var finished = false
                let onPGN: (String) async -> Void = { [self] pgn in
                    guard !Task.isCancelled, let game = parseStreamGame(pgn, gameID: selected.game) else { return }
                    streamStatus = selected.round.isEmpty ? "Player game connected · delayed" : "Live broadcast connected"
                    if selection?.round == selected.round, selection?.game == selected.game,
                       selection?.gameURL == nil, let gameURL = game.gameURL, var current = selection {
                        current.gameURL = gameURL
                        if let groupID, let defaults = UserDefaults(suiteName: groupID), let data = try? JSONEncoder().encode(current) {
                            defaults.set(data, forKey: selectionKey)
                            selection = current
                        }
                    }
                    currentNotificationTitle = notificationTitle(game, fallback: selected.name)
                    clockText = visibleClocks(game.clocks)
                    if needsClockSync || previous?.moves != game.moves || previous?.clocks != game.clocks || previous?.result != game.result {
                        broadcastClock = selected.round.isEmpty ? nil : BroadcastClock(game: game)
                        needsClockSync = false
                    }
                    if previous == nil { updateWidgetPosition(game, for: selected) }
                    if let old = previous, game.moves != old.moves {
                        if game.moves.count > old.moves.count, Array(game.moves.prefix(old.moves.count)) == old.moves {
                            let evaluation = game.fen != nil && game.fen == engine.evaluatedFEN ? engine.evaluation : nil
                            await notifyMove(game, previous: old, fallbackName: selected.name, evaluation: evaluation)
                        }
                        guard !Task.isCancelled else { return }
                        updateWidgetPosition(game, for: selected)
                    }
                    if let old = previous, game.moves == old.moves, game.clocks != old.clocks, let fen = game.fen {
                        savePosition(fen, for: selected, white: game.white, black: game.black, clocks: game.clocks)
                        WidgetCenter.shared.reloadTimelines(ofKind: "ChessPositionBoardV3")
                    }
                    if let old = previous, old.result == nil, game.result != nil {
                        await notifyFinished(game, name: selected.name)
                    }
                    finished = game.result != nil
                    previous = game
                }
                if selected.round.isEmpty {
                    try await pollPlayerGame(selected.game, onConnected: onConnected, onPGN: onPGN)
                    if finished { streamStatus = "Player game finished"; return }
                } else {
                    try await streamRound(selected.round, onConnected: onConnected, onPGN: onPGN)
                }
                if Task.isCancelled { return }
                streamStatus = "Broadcast disconnected; reconnecting…"
            } catch StreamError.rateLimited {
                if Task.isCancelled { return }
                streamRateLimitDelay = min(max(60, streamRateLimitDelay * 2), 600)
                streamRetryAfter = Date().timeIntervalSince1970 + streamRateLimitDelay
                continue
            } catch let error as LichessHTTPError where error.status == 401 || error.status == 403 {
                streamStatus = error.localizedDescription + " Open Settings to update the token."
                return
            } catch let error as TokenError {
                streamStatus = error.localizedDescription
                return
            } catch {
                if Task.isCancelled { return }
                streamStatus = "Broadcast error: \(error.localizedDescription). Reconnecting…"
            }
            do { try await Task.sleep(for: .seconds(5)) }
            catch { return }
        }
    }
}

struct TokenSettings: View {
    @ObservedObject var model: AppModel
    let onChange: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var hasToken = false
    @State private var errorMessage = ""
    @State private var checkMessage = ""
    @State private var checking = false
    @State private var tab = "lichess"
    @AppStorage("moveNotificationsEnabled") private var notificationsEnabled = false
    @AppStorage("friendStatusNotificationsEnabled") private var friendNotificationsEnabled = true
    @AppStorage("showGameBoard") private var showGameBoard = false
    @AppStorage("gameBoardSize") private var gameBoardSize = 160
    @AppStorage("engineEnabled") private var engineEnabled = true

    var body: some View {
        VStack(spacing: 0) {
            Text("Settings").font(.headline).padding(.top, 16)
            Picker("Settings", selection: $tab) {
                Label("General", systemImage: "gearshape").tag("general")
                Label("Lichess", systemImage: "key").tag("lichess")
                Label("Notifications", systemImage: "bell").tag("notifications")
                Label("Widget", systemImage: "square.grid.2x2").tag("widget")
            }.pickerStyle(.segmented).labelsHidden().padding(16)
            Divider()
            Group {
                switch tab {
                case "lichess": lichessSettings
                case "notifications":
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Notifications").font(.headline)
                        Toggle("Move notifications", isOn: Binding(get: { notificationsEnabled }, set: { enabled in
                            if enabled { Task { await model.enableNotifications() } } else { notificationsEnabled = false }
                        }))
                        Toggle("Friend status notifications", isOn: $friendNotificationsEnabled)
                        if friendNotificationsEnabled && !notificationsEnabled { Text("Enable move notifications to receive friend alerts.").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                    }
                case "widget":
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Widget").font(.headline)
                        Text("The widget shows your selected game. macOS controls how often it refreshes.").foregroundStyle(.secondary)
                        Toggle("Show board in main window", isOn: $showGameBoard)
                        Picker("Board size", selection: $gameBoardSize) {
                            Text("Small").tag(100); Text("Medium").tag(160); Text("Large").tag(240)
                        }.disabled(!showGameBoard)
                        Spacer()
                    }
                default:
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Chess Broadcast").font(.headline)
                        Text("Follow broadcasts, Lichess TV and games played by followed players.").foregroundStyle(.secondary)
                        Toggle("Enable Stockfish engine", isOn: Binding(get: { engineEnabled }, set: { model.setEngineEnabled($0) }))
                        Text("When disabled, Stockfish stops and engine evaluations are hidden.").font(.caption).foregroundStyle(.secondary)
                        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                           let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
                            Text("Version \(version) (\(build))").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(20)
            Divider()
            HStack { Spacer(); Button("Close") { dismiss() } }.padding(12)
        }
        .frame(width: 540, height: 410)
        .onAppear { refreshTokenState() }
    }

    private var lichessSettings: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: hasToken ? "checkmark.circle" : "key")
                    .font(.title2).foregroundStyle(hasToken ? Color.green : Color.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(hasToken ? "Token saved" : "No token saved").font(.headline)
                    Text(checkMessage.isEmpty ? "Stored securely in macOS Keychain." : checkMessage)
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                Button(checking ? "Checking…" : "Check token") { Task { await checkToken() } }.disabled(!hasToken || checking)
            }.padding(12).background(Color.green.opacity(hasToken ? 0.09 : 0.03), in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Text(hasToken ? "Replace token" : "Add token").frame(width: 100, alignment: .trailing)
                SecureField("lip_…", text: $token)
                Button("Save") { saveToken() }.disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Text("Optional. The token helps with broadcast limits and lets you see followed players. Enable study:read and follow:read.")
                .font(.caption).foregroundStyle(.secondary).padding(.leading, 108)
            Link("Create a token on Lichess ↗", destination: URL(string: "https://lichess.org/account/oauth/token")!).font(.caption).padding(.leading, 108)
            if !errorMessage.isEmpty { Text(errorMessage).font(.caption).foregroundStyle(.red) }
            Spacer()
            Button("Remove token…") { removeToken() }.disabled(!hasToken).foregroundStyle(.red).buttonStyle(.plain)
        }
    }
    func refreshTokenState() {
        do { hasToken = try readLichessToken() != nil; errorMessage = "" }
        catch { errorMessage = error.localizedDescription }
    }
    func saveToken() {
        do {
            try saveLichessToken(token.trimmingCharacters(in: .whitespacesAndNewlines))
            token = ""
            hasToken = true
            errorMessage = ""
            checkMessage = ""
            onChange()
        } catch { errorMessage = error.localizedDescription }
    }
    func removeToken() {
        do { try deleteLichessToken(); token = ""; hasToken = false; errorMessage = ""; checkMessage = ""; onChange() }
        catch { errorMessage = error.localizedDescription }
    }
    @MainActor func checkToken() async {
        checking = true
        defer { checking = false }
        do {
            guard let details = try await checkLichessToken() else {
                checkMessage = "The saved token is invalid, expired, or missing."
                return
            }
            let scopes = Set(details.scopes.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            let missing = ["study:read", "follow:read"].filter { !scopes.contains($0) }
            checkMessage = "Token belongs to \(details.userId). " + (missing.isEmpty ? "Permissions study:read and follow:read are present." : "Missing permissions: \(missing.joined(separator: ", ")).")
        } catch { checkMessage = "Token check failed: \(error.localizedDescription)" }
    }
}
