// Tests/PurahCoreTests/MusicSyncTests.swift
import Testing
import Foundation
import SwiftUI
import AppKit
@testable import PurahCore
@testable import PurahUI

@Suite("System Music Sync Tests")
@MainActor
struct MusicSyncTests {
    @Test("Processes Music.app notification userInfo correctly")
    func testNotificationParsing() {
        let store = TestDefaults.makeWorkspaceStore("musicsynctests")
        let service = SystemMusicSyncService()

        let userInfo: [String: Any] = [
            "Player State": "Playing",
            "Name": "Ballad of the Goddess",
            "Artist": "Koji Kondo",
            "Total Time": 210000.0,
            "Player Position": 105.0
        ]
        let notification = Notification(
            name: Notification.Name("com.apple.Music.playerInfo"),
            object: nil,
            userInfo: userInfo
        )

        service.handlePlayerInfo(notification: notification, store: store)

        #expect(store._musicTrack.title == "Ballad of the Goddess")
        #expect(store._musicTrack.artist == "Koji Kondo")
        #expect(store._musicTrack.isPlaying == true)
        #expect(abs(store._musicTrack.playbackProgress - 0.5) < 0.05)
    }

    @Test("Fresh install starts with empty track, not sample placeholder")
    func testFreshInstallHasEmptyTrack() {
        let store = TestDefaults.makeWorkspaceStore("musicsynctests")
        #expect(store._musicTrack.title.isEmpty)
        #expect(store._musicTrack.artist.isEmpty)
        #expect(store._musicTrack.isPlaying == false)

        let suiteName = TestDefaults.uniqueName("test_music_fresh")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = MusicPluginState(
            storage: ScopedPluginStorage(pluginId: "music", defaults: defaults)
        )
        #expect(state.track.title.isEmpty)
        #expect(state.track.isPlaying == false)
        #expect(state.track.isSamplePlaceholder == false)

        // Storing a fake sample placeholder must be purged on reload
        let placeholder = MusicTrackInfo(title: "Zelda's Lullaby", artist: "Purah OST")
        state.track = placeholder
        state.save()
        state.load()
        #expect(state.track.title.isEmpty)
    }

    @Test("Toggles play pause in-memory fallback")
    func testPlayPauseFallback() {
        let store = TestDefaults.makeWorkspaceStore("musicsynctests")
        let service = SystemMusicSyncService()
        let originalState = store._musicTrack.isPlaying

        service.togglePlayPause(store: store)
        #expect(store._musicTrack.isPlaying != originalState)
    }

    @Test("togglePlayPause without a bound store never fakes playback")
    func testToggleWithoutStoreDoesNotSimulate() {
        let suiteName = TestDefaults.uniqueName("test_music_no_store")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = MusicPluginState(
            storage: ScopedPluginStorage(pluginId: "music", defaults: defaults)
        )
        // The no-track path is keyed on the title, so start from a blank one
        // rather than the state's sample/demo fallback.
        state.track = MusicTrackInfo(title: "", artist: "", isPlaying: false, durationSeconds: 0)
        #expect(state.track.title.isEmpty)
        #expect(state.track.isPlaying == false)

        state.togglePlayPause()

        #expect(state.track.isPlaying == false)
        #expect(state.isPlaying == false)
    }

    @Test("MusicTrackInfo supports local lyrics property and artwork caching")
    func testMusicTrackLyricsAndArtwork() {
        var track = MusicTrackInfo(
            title: "会呼吸的痛",
            artist: "梁静茹",
            album: "崇拜",
            lyrics: "在东京铁塔 第一次眺望\n看灯火模仿 坠落的星光"
        )
        #expect(track.lyrics != nil)
        #expect(track.lyrics?.contains("东京铁塔") == true)

        let dummyData = "mock-artwork-bytes".data(using: .utf8)
        track.artworkData = dummyData
        #expect(track.artworkData == dummyData)
    }

    @Test("Time anchor model ensures linear monotonic calculation without position corruption")
    func testTimeAnchorMonotonicCalculation() {
        let initialTime = Date()
        let track = MusicTrackInfo(
            title: "Test Track",
            artist: "Artist",
            isPlaying: true,
            currentPositionSeconds: 60.0,
            durationSeconds: 180.0,
            lastUpdated: initialTime,
            playbackRate: 1.0
        )

        // currentPositionSeconds remains constant ground truth
        #expect(track.currentPositionSeconds == 60.0)
        // calculatedCurrentTime is strictly >= currentPositionSeconds
        #expect(track.calculatedCurrentTime >= 60.0)
        #expect(track.calculatedProgress >= (60.0 / 180.0))
    }

    @Test("Pausing music preserves elapsed playback position without resetting or scrambling")
    func testPlayPausePreservesElapsedTime() async throws {
        let store = TestDefaults.makeWorkspaceStore("musicsynctests")
        let service = SystemMusicSyncService()

        // 1. Simulate track playing from 20 seconds ago starting at position 40.0s
        let initialAnchor = Date().addingTimeInterval(-20.0)
        store._musicTrack = MusicTrackInfo(
            title: "Song of Storms",
            artist: "Koji Kondo",
            isPlaying: true,
            playbackProgress: 0.20,
            currentPositionSeconds: 40.0,
            durationSeconds: 200.0,
            lastUpdated: initialAnchor,
            playbackRate: 1.0
        )

        #expect(store._musicTrack.calculatedCurrentTime >= 59.5)

        // 2. Pause playback
        service.togglePlayPause(store: store)

        #expect(store._musicTrack.isPlaying == false)
        #expect(store._musicTrack.playbackRate == 0.0)
        // Current position must be frozen at elapsed time (~60s), NOT reset to 40.0s or 0.0s!
        let pausedPos = store._musicTrack.currentPositionSeconds
        #expect(pausedPos >= 59.0 && pausedPos <= 65.0)
        #expect(store._musicTrack.calculatedCurrentTime == pausedPos)
        #expect(abs(store._musicTrack.playbackProgress - (pausedPos / 200.0)) < 0.01)

        // 3. Verify paused position remains strictly rock-solid over time without drift
        try await Task.sleep(nanoseconds: 50_000_000) // 50ms
        #expect(store._musicTrack.calculatedCurrentTime == pausedPos)

        // 4. Resume playback
        service.togglePlayPause(store: store)
        #expect(store._musicTrack.isPlaying == true)
        #expect(store._musicTrack.playbackRate == 1.0)
        #expect(store._musicTrack.calculatedCurrentTime >= pausedPos)
    }

    @Test("Pause notification with missing or zero position does not wipe out current playback position")
    func testPauseNotificationRetainsCurrentPosition() {
        let store = TestDefaults.makeWorkspaceStore("musicsynctests")
        let service = SystemMusicSyncService()

        // Simulate active track at 88 seconds
        store._musicTrack = MusicTrackInfo(
            title: "Gerudo Valley",
            artist: "Koji Kondo",
            isPlaying: true,
            currentPositionSeconds: 88.0,
            durationSeconds: 240.0,
            lastUpdated: Date(),
            playbackRate: 1.0
        )

        // Notification arrives indicating Paused, but omitting Player Position (standard macOS Apple Music behavior)
        let userInfo: [String: Any] = [
            "Player State": "Paused",
            "Name": "Gerudo Valley",
            "Artist": "Koji Kondo",
            "Total Time": 240000.0
        ]
        let notification = Notification(
            name: Notification.Name("com.apple.Music.playerInfo"),
            object: nil,
            userInfo: userInfo
        )

        service.handlePlayerInfo(notification: notification, store: store)

        #expect(store._musicTrack.isPlaying == false)
        #expect(store._musicTrack.currentPositionSeconds >= 87.5)
        #expect(store._musicTrack.playbackProgress >= (87.0 / 240.0))
    }

    @Test("extractNumericValue parses NSNumber, Double, Int, String, and nil robustly")
    func testExtractNumericValue() {
        #expect(SystemMusicSyncService.extractNumericValue(from: NSNumber(value: 42)) == 42.0)
        #expect(SystemMusicSyncService.extractNumericValue(from: Double(3.14)) == 3.14)
        #expect(SystemMusicSyncService.extractNumericValue(from: Int(100)) == 100.0)
        #expect(SystemMusicSyncService.extractNumericValue(from: "250.5") == 250.5)
        #expect(SystemMusicSyncService.extractNumericValue(from: nil) == nil)
        #expect(SystemMusicSyncService.extractNumericValue(from: "invalid") == nil)
    }

    @Test("MediaRemote bridge is dynamically available on macOS")
    func testMediaRemoteBridgeAvailability() {
        let bridge = SystemMediaRemoteBridge.shared
        #expect(bridge.isAvailable == true)
    }

    @Test("Processes MediaRemote multimedia dictionary correctly for system-wide players")
    func testProcessMediaRemoteData() {
        let store = TestDefaults.makeWorkspaceStore("musicsynctests")
        let service = SystemMusicSyncService()

        let dummyArtwork = "test-art-bytes".data(using: .utf8)
        let dict: [String: Any] = [
            "kMRMediaRemoteNowPlayingInfoTitle": "Never Gonna Give You Up",
            "kMRMediaRemoteNowPlayingInfoArtist": "Rick Astley",
            "kMRMediaRemoteNowPlayingInfoAlbum": "Whenever You Need Somebody",
            "kMRMediaRemoteNowPlayingInfoDuration": 213.0,
            "kMRMediaRemoteNowPlayingInfoElapsedTime": 75.0,
            "kMRMediaRemoteNowPlayingInfoPlaybackRate": 1.0,
            "kMRMediaRemoteNowPlayingInfoArtworkData": dummyArtwork as Any,
            "kMRMediaRemoteNowPlayingInfoIsMusicApp": false
        ]

        service.processMediaRemoteData(dict: dict, pid: 0, store: store)

        #expect(store._musicTrack.title == "Never Gonna Give You Up")
        #expect(store._musicTrack.artist == "Rick Astley")
        #expect(store._musicTrack.isPlaying == true)
        #expect(store._musicTrack.currentPositionSeconds == 75.0)
        #expect(store._musicTrack.durationSeconds == 213.0)
        #expect(store._musicTrack.artworkData == dummyArtwork)
        #expect(store._musicTrack.sourceApp == "Media Player")
    }

    @Test("MusicTrackInfo sourceIconName resolves appropriate SF Symbols")
    func testMusicTrackInfoSourceIconName() {
        let spotify = MusicTrackInfo(sourceApp: "Spotify")
        #expect(spotify.sourceIconName == "waveform")

        let safari = MusicTrackInfo(sourceApp: "Safari")
        #expect(safari.sourceIconName == "globe")

        let chrome = MusicTrackInfo(sourceApp: "Google Chrome")
        #expect(chrome.sourceIconName == "globe")

        let podcast = MusicTrackInfo(sourceApp: "Podcasts")
        #expect(podcast.sourceIconName == "antenna.radiowaves.left.and.right")

        let appleMusic = MusicTrackInfo(sourceApp: "Apple Music")
        #expect(appleMusic.sourceIconName == "music.note")
    }

    @Test("Preserves lyrics and syncedLyrics across 2s heartbeat updates in MediaRemote, Apple Music, and Spotify")
    func testLyricsPreservedAcrossHeartbeatUpdates() {
        let store = TestDefaults.makeWorkspaceStore("musicsynctests")
        let service = SystemMusicSyncService.shared
        let state = MusicPluginState(storage: ScopedPluginStorage(pluginId: "music_test_\(UUID().uuidString)"))
        state.mount(store: store)

        let plainText = "Line one of lyrics\nLine two of lyrics"
        let syncedLrc = "[00:10.00] Line one of lyrics\n[00:20.00] Line two of lyrics"

        store._musicTrack = MusicTrackInfo(
            title: "Starlight",
            artist: "Muse",
            album: "Black Holes and Revelations",
            isPlaying: true,
            currentPositionSeconds: 12.0,
            durationSeconds: 240.0,
            lyrics: plainText,
            syncedLyrics: syncedLrc
        )
        state.track = store._musicTrack

        // 1. Simulate 2.0s MediaRemote heartbeat update for the same track
        let mediaRemoteDict: [String: Any] = [
            "kMRMediaRemoteNowPlayingInfoTitle": "Starlight",
            "kMRMediaRemoteNowPlayingInfoArtist": "Muse",
            "kMRMediaRemoteNowPlayingInfoAlbum": "Black Holes and Revelations",
            "kMRMediaRemoteNowPlayingInfoDuration": 240.0,
            "kMRMediaRemoteNowPlayingInfoElapsedTime": 14.0,
            "kMRMediaRemoteNowPlayingInfoPlaybackRate": 1.0
        ]
        service.processMediaRemoteData(dict: mediaRemoteDict, pid: 0, store: store)

        #expect(store._musicTrack.lyrics == plainText, "processMediaRemoteData must preserve existing plain lyrics")
        #expect(store._musicTrack.syncedLyrics == syncedLrc, "processMediaRemoteData must preserve existing synced lyrics")
        #expect(state.track.lyrics == plainText, "MusicPluginState.track must preserve plain lyrics after heartbeat")
        #expect(state.track.syncedLyrics == syncedLrc, "MusicPluginState.track must preserve synced lyrics after heartbeat")

        // 2. Simulate Apple Music notification for the same track
        let appleMusicNotif = Notification(
            name: Notification.Name("com.apple.Music.playerInfo"),
            object: nil,
            userInfo: [
                "Player State": "Playing",
                "Name": "Starlight",
                "Artist": "Muse",
                "Album": "Black Holes and Revelations",
                "Total Time": 240000.0,
                "Player Position": 16.0
            ]
        )
        service.handleAppleMusicInfo(notification: appleMusicNotif, store: store)

        #expect(store._musicTrack.lyrics == plainText, "handleAppleMusicInfo must preserve existing plain lyrics")
        #expect(store._musicTrack.syncedLyrics == syncedLrc, "handleAppleMusicInfo must preserve existing synced lyrics")
        #expect(state.track.lyrics == plainText)
        #expect(state.track.syncedLyrics == syncedLrc)

        // 3. Simulate Spotify notification for the same track
        let spotifyNotif = Notification(
            name: Notification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil,
            userInfo: [
                "Player State": "Playing",
                "Name": "Starlight",
                "Artist": "Muse",
                "Album": "Black Holes and Revelations",
                "Duration": 240000.0,
                "Playback Position": 18.0
            ]
        )
        service.handleSpotifyInfo(notification: spotifyNotif, store: store)

        #expect(store._musicTrack.lyrics == plainText, "handleSpotifyInfo must preserve existing plain lyrics")
        #expect(store._musicTrack.syncedLyrics == syncedLrc, "handleSpotifyInfo must preserve existing synced lyrics")
        #expect(state.track.lyrics == plainText)
        #expect(state.track.syncedLyrics == syncedLrc)

        // 4. Verify cachedLyrics fallback when store track is recreated
        service.cacheLyrics(
            for: "Cached Song",
            artist: "Cached Artist",
            result: OnlineLyricsResult(plainLyrics: "Cached plain", syncedLyrics: "[00:05.00] Cached synced")
        )
        let cachedDict: [String: Any] = [
            "kMRMediaRemoteNowPlayingInfoTitle": "Cached Song",
            "kMRMediaRemoteNowPlayingInfoArtist": "Cached Artist",
            "kMRMediaRemoteNowPlayingInfoDuration": 180.0,
            "kMRMediaRemoteNowPlayingInfoElapsedTime": 5.0,
            "kMRMediaRemoteNowPlayingInfoPlaybackRate": 1.0
        ]
        service.processMediaRemoteData(dict: cachedDict, pid: 0, store: store)
        #expect(store._musicTrack.lyrics == "Cached plain")
        #expect(store._musicTrack.syncedLyrics == "[00:05.00] Cached synced")
    }

    @Test("Default sample tracks populate synced LRC lyrics out of the box and ultra-flat MusicDrawerView renders cleanly")
    func testDefaultSampleLyricsAndUltraFlatDrawer() {
        let defaultZelda = MusicTrackInfo()
        #expect(defaultZelda.lyrics != nil)
        #expect(defaultZelda.syncedLyrics != nil)

        let defaultMidnight = MusicTrackInfo(title: "Midnight City", artist: "M83")
        #expect(defaultMidnight.lyrics != nil)
        #expect(defaultMidnight.syncedLyrics != nil)

        let store = TestDefaults.makeWorkspaceStore("musicsynctests")
        let state = MusicPluginState(storage: ScopedPluginStorage(pluginId: "music_flat_test_\(UUID().uuidString)"))
        let ultraFlatHosting = NSHostingView(
            rootView: MusicDrawerView(state: state, store: store)
                .frame(width: 320, height: 42)
        )
        ultraFlatHosting.frame = NSRect(x: 0, y: 0, width: 320, height: 42)
        ultraFlatHosting.layoutSubtreeIfNeeded()
        #expect(ultraFlatHosting.fittingSize.width > 0)
    }

    @Test("MusicPlugin.normalizedSourceDisplayName and MusicDrawerView.resolveSourceAppIcon resolve cleanly")
    func testNormalizedSourceDisplayNameAndAppIconResolution() {
        #expect(MusicPlugin.normalizedSourceDisplayName(sourceApp: "Music") == "Apple Music")
        #expect(MusicPlugin.normalizedSourceDisplayName(sourceApp: "Apple Music") == "Apple Music")
        #expect(MusicPlugin.normalizedSourceDisplayName(sourceApp: "Player", bundleId: "com.apple.Music") == "Apple Music")
        #expect(MusicPlugin.normalizedSourceDisplayName(sourceApp: "Spotify") == "Spotify")
        #expect(MusicPlugin.normalizedSourceDisplayName(sourceApp: "Google Chrome") == "Chrome")
        #expect(MusicPlugin.normalizedSourceDisplayName(sourceApp: "Safari") == "Safari")

        let appleMusicIcon = MusicDrawerView.resolveSourceAppIcon(sourceApp: "Apple Music", bundleId: "com.apple.Music")
        #expect(appleMusicIcon != nil)
    }

    @Test("Visible-state comparison ignores the anchor and waveform, and notices real moves")
    func testMatchesVisibleState() {
        let base = MusicTrackInfo(
            title: "A", artist: "B", album: "C",
            currentPositionSeconds: 10, durationSeconds: 100, playbackRate: 0
        )

        var laterAnchor = base
        laterAnchor.lastUpdated = Date().addingTimeInterval(30)
        laterAnchor.waveformSamples = [0.9, 0.1]
        #expect(base.matchesVisibleState(of: laterAnchor))

        var moved = base
        moved.currentPositionSeconds = 20
        #expect(!base.matchesVisibleState(of: moved))

        var retitled = base
        retitled.title = "Different"
        #expect(!base.matchesVisibleState(of: retitled))
    }

    @Test("A heartbeat that reports the same paused track does not replace it")
    func testUnchangedHeartbeatLeavesTrackAlone() {
        let store = TestDefaults.makeWorkspaceStore("musicsynctests")
        let service = SystemMusicSyncService()
        let dict: [String: Any] = [
            "kMRMediaRemoteNowPlayingInfoTitle": "Quiet Hours",
            "kMRMediaRemoteNowPlayingInfoArtist": "Nobody",
            "kMRMediaRemoteNowPlayingInfoAlbum": "Silence",
            "kMRMediaRemoteNowPlayingInfoDuration": 200.0,
            "kMRMediaRemoteNowPlayingInfoElapsedTime": 40.0,
            "kMRMediaRemoteNowPlayingInfoPlaybackRate": 0.0,
            "kMRMediaRemoteNowPlayingInfoIsMusicApp": true
        ]

        service.processMediaRemoteData(dict: dict, pid: 0, store: store)
        let anchor = store._musicTrack.lastUpdated

        service.processMediaRemoteData(dict: dict, pid: 0, store: store)

        #expect(store._musicTrack.lastUpdated == anchor, "The second heartbeat wrote the track again")
        #expect(service.lyricFetchAttempts == 1, "A lyric-less track must not be looked up again every heartbeat")
    }

    @Test("Helper sub-process bundle identifier normalization strips .helper suffixes")
    func testNormalizeBundleIdentifier() {
        #expect(SystemMusicSyncService.normalizeBundleIdentifier("com.google.Chrome.helper.renderer") == "com.google.Chrome")
        #expect(SystemMusicSyncService.normalizeBundleIdentifier("com.google.Chrome.helper") == "com.google.Chrome")
        #expect(SystemMusicSyncService.normalizeBundleIdentifier("com.brave.Browser.helper.alerts") == "com.brave.Browser")
        #expect(SystemMusicSyncService.normalizeBundleIdentifier("com.apple.Safari") == "com.apple.Safari")
        #expect(SystemMusicSyncService.normalizeBundleIdentifier("com.spotify.client") == "com.spotify.client")
        #expect(SystemMusicSyncService.normalizeBundleIdentifier("") == "")
    }

    @Test("Browser app name resolution and AppleScript Tab jump generation with escaping")
    func testBrowserAppNameAndTabActivationScript() {
        #expect(SystemMusicSyncService.browserAppName(for: "com.google.Chrome") == "Google Chrome")
        #expect(SystemMusicSyncService.browserAppName(for: "com.apple.Safari") == "Safari")
        #expect(SystemMusicSyncService.browserAppName(for: "company.thebrowser.Browser") == "Arc")
        #expect(SystemMusicSyncService.browserAppName(for: "com.microsoft.edgemac") == "Microsoft Edge")
        #expect(SystemMusicSyncService.browserAppName(for: "com.brave.Browser") == "Brave Browser")
        #expect(SystemMusicSyncService.browserAppName(for: "com.apple.Music") == nil)

        // Chromium script escaping test
        let chromeScript = SystemMusicSyncService.buildBrowserTabActivationScript(
            appName: "Google Chrome",
            isSafari: false,
            trackTitle: "Hello \"World\" \\ Test"
        )
        #expect(chromeScript.contains("tell application \"Google Chrome\""))
        #expect(chromeScript.contains("Hello \\\"World\\\" \\\\ Test"))
        #expect(chromeScript.contains("set active tab index of w to tabIdx"))
        #expect(chromeScript.contains("set index of w to 1"))

        // Safari script test
        let safariScript = SystemMusicSyncService.buildBrowserTabActivationScript(
            appName: "Safari",
            isSafari: true,
            trackTitle: "Bilibili Music Video"
        )
        #expect(safariScript.contains("tell application \"Safari\""))
        #expect(safariScript.contains("Bilibili Music Video"))
        #expect(safariScript.contains("set current tab of w to t"))
    }

    @Test("Process tree tracing resolves current process and running fallback")
    func testProcessTreeTracing() {
        // The test bundle is a plain executable launched by Xcode, a terminal
        // or a CI shell, so its ancestor chain may contain no application at
        // all — asking about it made this test depend on who ran it. Ask about
        // a process that is an app instead, which is the question the resolver
        // exists to answer.
        if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first {
            let resolved = SystemMusicSyncService.resolveHostApplication(for: finder.processIdentifier)
            #expect(resolved?.bundleId == "com.apple.finder")
            #expect(resolved?.bundleId.contains(".helper") == false)
        }

        let fallback = SystemMusicSyncService.resolveRunningMediaAppFallback()
        if let fallback {
            #expect(!fallback.bundleId.isEmpty)
        }
    }

    @Test("Placeholder artist guard detects browser and player names accurately")
    func testPlaceholderArtistDetection() {
        #expect(SystemMusicSyncService.isPlaceholderArtist(""))
        #expect(SystemMusicSyncService.isPlaceholderArtist("   "))
        #expect(SystemMusicSyncService.isPlaceholderArtist("Apple Music"))
        #expect(SystemMusicSyncService.isPlaceholderArtist("spotify"))
        #expect(SystemMusicSyncService.isPlaceholderArtist("Google Chrome"))
        #expect(SystemMusicSyncService.isPlaceholderArtist("Safari"))
        #expect(SystemMusicSyncService.isPlaceholderArtist("Arc"))
        #expect(SystemMusicSyncService.isPlaceholderArtist("Unknown Artist"))
        #expect(SystemMusicSyncService.isPlaceholderArtist("Media Player", sourceApp: "Media Player"))

        #expect(!SystemMusicSyncService.isPlaceholderArtist("Jay Chou"))
        #expect(!SystemMusicSyncService.isPlaceholderArtist("Taylor Swift"))
        #expect(!SystemMusicSyncService.isPlaceholderArtist("周杰伦"))
        #expect(!SystemMusicSyncService.isPlaceholderArtist("Coldplay"))

        // Inferred artist and title from string containing " - "
        let inferred = SystemMusicSyncService.inferArtistAndTitle(from: "Jay Chou - Nocturne")
        #expect(inferred?.artist == "Jay Chou")
        #expect(inferred?.title == "Nocturne")

        let clean = SystemMusicSyncService.normalizeTrackTitleForSearch("Nocturne (feat. Artist) - Remastered 2020 (Official MV)")
        #expect(clean == "Nocturne")
    }

    @Test("Candidate scoring engine prioritizes exact studio version over live, remix, or duration mismatch")
    func testScoreLyricsCandidate() {
        let studioScore = SystemMusicSyncService.scoreLyricsCandidate(
            candidateTitle: "晴天",
            candidateArtist: "周杰伦",
            candidateDuration: 269.0,
            hasSyncedLyrics: true,
            targetTitle: "晴天",
            targetArtist: "周杰伦",
            targetDuration: 269.0
        )

        let liveScore = SystemMusicSyncService.scoreLyricsCandidate(
            candidateTitle: "晴天 (Live)",
            candidateArtist: "周杰伦",
            candidateDuration: 285.0,
            hasSyncedLyrics: true,
            targetTitle: "晴天",
            targetArtist: "周杰伦",
            targetDuration: 269.0
        )

        let instrumentalScore = SystemMusicSyncService.scoreLyricsCandidate(
            candidateTitle: "晴天 (伴奏)",
            candidateArtist: "周杰伦",
            candidateDuration: 269.0,
            hasSyncedLyrics: false,
            targetTitle: "晴天",
            targetArtist: "周杰伦",
            targetDuration: 269.0
        )

        let unrelatedScore = SystemMusicSyncService.scoreLyricsCandidate(
            candidateTitle: "青花瓷",
            candidateArtist: "周杰伦",
            candidateDuration: 239.0,
            hasSyncedLyrics: true,
            targetTitle: "晴天",
            targetArtist: "周杰伦",
            targetDuration: 269.0
        )

        #expect(studioScore > liveScore)
        #expect(studioScore > instrumentalScore)
        #expect(liveScore > unrelatedScore)
        #expect(unrelatedScore < 0)
    }

    @Test("MusicPluginState lyrics candidate switching and timing adjustment")
    func testMusicPluginStateLyricsControls() {
        let suiteName = TestDefaults.uniqueName("test_music_lyrics")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = TestDefaults.makeWorkspaceStore("musicsynctests")
        let state = MusicPluginState(
            storage: ScopedPluginStorage(pluginId: "music", defaults: defaults)
        )
        state.mount(store: store)

        let candidateA = LyricsCandidate(
            id: "cand-1",
            title: "Song A",
            artist: "Artist A",
            source: "LRCLIB",
            plainLyrics: "Line 1\nLine 2",
            syncedLyrics: "[00:01.00]Line 1\n[00:03.00]Line 2",
            score: 95.0
        )
        let candidateB = LyricsCandidate(
            id: "cand-2",
            title: "Song A (Alt)",
            artist: "Artist A",
            source: "NetEase",
            plainLyrics: "Line 1 Alt\nLine 2 Alt",
            syncedLyrics: "[00:01.50]Line 1 Alt\n[00:03.50]Line 2 Alt",
            score: 80.0
        )

        state.track = MusicTrackInfo(
            title: "Song A",
            artist: "Artist A",
            lyrics: candidateA.plainLyrics,
            syncedLyrics: candidateA.syncedLyrics,
            selectedLyricsCandidateId: candidateA.id,
            lyricsCandidates: [candidateA, candidateB]
        )
        store._musicTrack = state.track

        #expect(state.track.selectedLyricsCandidateId == "cand-1")
        #expect(state.track.lyrics?.contains("Line 1") == true)

        // Switch to Candidate B
        state.selectLyricsCandidate(candidateB, store: store)
        #expect(state.track.selectedLyricsCandidateId == "cand-2")
        #expect(state.track.lyrics?.contains("Alt") == true)
        #expect(store._musicTrack.selectedLyricsCandidateId == "cand-2")

        // Timing adjustment
        #expect(state.track.lyricsOffsetSeconds == 0.0)
        state.adjustLyricsOffset(by: 0.5, store: store)
        #expect(state.track.lyricsOffsetSeconds == 0.5)
        #expect(store._musicTrack.lyricsOffsetSeconds == 0.5)

        state.adjustLyricsOffset(by: -1.0, store: store)
        #expect(state.track.lyricsOffsetSeconds == -0.5)

        state.resetLyricsOffset(store: store)
        #expect(state.track.lyricsOffsetSeconds == 0.0)

        // Hide lyrics
        #expect(state.track.isLyricsHidden == false)
        state.setLyricsHidden(true, store: store)
        #expect(state.track.isLyricsHidden == true)
        #expect(store._musicTrack.isLyricsHidden == true)

        state.setLyricsHidden(false, store: store)
        #expect(state.track.isLyricsHidden == false)
    }

    @Test("processMediaRemoteData resolves client bundle ID and display name for Chrome, Spotify, and accessory apps")
    func testMediaRemoteClientBundleResolution() {
        let store = TestDefaults.makeWorkspaceStore("musicsynctests")
        let service = SystemMusicSyncService()

        let neiroDict: [String: Any] = [
            "kMRMediaRemoteNowPlayingInfoTitle": "10月無口な君を忘れる (Piano ver.)",
            "kMRMediaRemoteNowPlayingInfoArtist": "Atarayo",
            "kMRMediaRemoteNowPlayingInfoAlbum": "Acoustic Session",
            "kMRMediaRemoteNowPlayingInfoDuration": 342.5,
            "kMRMediaRemoteNowPlayingInfoElapsedTime": 12.0,
            "kMRMediaRemoteNowPlayingInfoPlaybackRate": 1.0,
            "kPurahMRClientBundleIdentifier": "app.neiro.ui",
            "kPurahMRClientDisplayName": "Neiro"
        ]
        service.processMediaRemoteData(dict: neiroDict, pid: 0, store: store)
        #expect(store._musicTrack.title == "10月無口な君を忘れる (Piano ver.)")
        #expect(store._musicTrack.artist == "Atarayo")
        #expect(store._musicTrack.sourceApp == "Neiro")
        #expect(store._musicTrack.sourceBundleId == "app.neiro.ui")
        #expect(store._musicTrack.isPlaying == true)

        let chromeDict: [String: Any] = [
            "kMRMediaRemoteNowPlayingInfoTitle": "Lofi Hip Hop Radio",
            "kMRMediaRemoteNowPlayingInfoArtist": "Lofi Girl",
            "kMRMediaRemoteNowPlayingInfoDuration": 3600.0,
            "kMRMediaRemoteNowPlayingInfoElapsedTime": 120.0,
            "kMRMediaRemoteNowPlayingInfoPlaybackRate": 1.0,
            "kPurahMRClientBundleIdentifier": "com.google.Chrome.helper.renderer"
        ]
        service.processMediaRemoteData(dict: chromeDict, pid: 0, store: store)
        #expect(store._musicTrack.sourceBundleId == "com.google.Chrome")
        #expect(store._musicTrack.sourceApp == "Google Chrome")
    }

    @Test("Paused background player notification does not hijack an actively playing third-party media session")
    func testPausedBackgroundPlayerDoesNotHijackActiveSession() {
        let store = TestDefaults.makeWorkspaceStore("musicsynctests")
        let service = SystemMusicSyncService()

        // Active playback in Chrome
        store._musicTrack = MusicTrackInfo(
            title: "Bilibili Live Stream",
            artist: "Creator",
            isPlaying: true,
            currentPositionSeconds: 45.0,
            durationSeconds: 300.0,
            playbackRate: 1.0,
            sourceApp: "Google Chrome",
            sourceBundleId: "com.google.Chrome"
        )

        // Background Apple Music emits a Paused notification for an old song
        let pausedAppleMusicNotif = Notification(
            name: Notification.Name("com.apple.Music.playerInfo"),
            object: nil,
            userInfo: [
                "Player State": "Paused",
                "Name": "Old Paused Track",
                "Artist": "Old Artist",
                "Total Time": 200000.0
            ]
        )
        service.handleAppleMusicInfo(notification: pausedAppleMusicNotif, store: store)

        // Chrome session must remain intact and playing
        #expect(store._musicTrack.title == "Bilibili Live Stream")
        #expect(store._musicTrack.sourceBundleId == "com.google.Chrome")
        #expect(store._musicTrack.isPlaying == true)

        // If Spotify actively starts playing, it SHOULD take over
        let playingSpotifyNotif = Notification(
            name: Notification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil,
            userInfo: [
                "Player State": "Playing",
                "Name": "New Spotify Song",
                "Artist": "Spotify Artist",
                "Duration": 180000.0,
                "Playback Position": 5.0
            ]
        )
        service.handleSpotifyInfo(notification: playingSpotifyNotif, store: store)
        #expect(store._musicTrack.title == "New Spotify Song")
        #expect(store._musicTrack.sourceBundleId == "com.spotify.client")
        #expect(store._musicTrack.isPlaying == true)
    }

    @Test("Closed player (Apple Music or Neiro) never fakes playback, progress advancement, or seek")
    func testClosedPlayerNeverFakesPlaybackOrSeek() {
        let store = TestDefaults.makeWorkspaceStore("musicsynctests")
        let service = SystemMusicSyncService()

        store._musicTrack = MusicTrackInfo(
            title: "10月無口な君を忘れる (Piano ver.)",
            artist: "Atarayo",
            album: "Acoustic Session",
            isPlaying: false,
            playbackProgress: 0.1,
            currentPositionSeconds: 30.0,
            durationSeconds: 300.0,
            lastUpdated: Date(),
            playbackRate: 0.0,
            sourceApp: "Neiro",
            sourceBundleId: "app.neiro.ui"
        )

        // Simulate Neiro being closed (not running)
        let closedChecker: (String) -> Bool = { _ in false }

        // Clicking Play when Neiro is closed must NOT flip isPlaying or playbackRate
        service.togglePlayPause(store: store, runningBundleChecker: closedChecker)
        #expect(store._musicTrack.isPlaying == false)
        #expect(store._musicTrack.playbackRate == 0.0)
        #expect(store._musicTrack.currentPositionSeconds == 30.0)
        #expect(store._musicTrack.calculatedCurrentTime == 30.0)

        // Scrubbing progress bar when Neiro is closed must NOT move position
        service.seek(to: 0.75, store: store, runningBundleChecker: closedChecker)
        #expect(store._musicTrack.currentPositionSeconds == 30.0)
        #expect(store._musicTrack.playbackProgress == 0.1)

        // If Neiro IS running, Play and Seek work normally
        let runningChecker: (String) -> Bool = { $0 == "app.neiro.ui" }
        service.togglePlayPause(store: store, runningBundleChecker: runningChecker)
        #expect(store._musicTrack.isPlaying == true)
        #expect(store._musicTrack.playbackRate == 1.0)

        service.seek(to: 0.5, store: store, runningBundleChecker: runningChecker)
        #expect(store._musicTrack.currentPositionSeconds == 150.0)
        #expect(store._musicTrack.playbackProgress == 0.5)

        // If Neiro then quits while playing, attempting any action or halting freezes position and stops playback
        service.haltPlaybackToPaused(store: store)
        #expect(store._musicTrack.isPlaying == false)
        #expect(store._musicTrack.playbackRate == 0.0)
    }

    @Test("Quitting source player preserves its bundle ID so clicking album cover re-opens that exact player instead of Apple Music")
    func testClosedPlayerArtworkJumpPreservesOriginalApp() {
        let store = TestDefaults.makeWorkspaceStore("musicsynctests")
        let service = SystemMusicSyncService()

        // 1. Neiro is playing a song
        let playingDict: [String: Any] = [
            "kMRMediaRemoteNowPlayingInfoTitle": "10月無口な君を忘れる (Piano ver.)",
            "kMRMediaRemoteNowPlayingInfoArtist": "Atarayo",
            "kMRMediaRemoteNowPlayingInfoDuration": 342.5,
            "kMRMediaRemoteNowPlayingInfoElapsedTime": 42.0,
            "kMRMediaRemoteNowPlayingInfoPlaybackRate": 1.0,
            "kPurahMRClientBundleIdentifier": "app.neiro.ui",
            "kPurahMRClientDisplayName": "Neiro"
        ]
        service.processMediaRemoteData(dict: playingDict, pid: 0, store: store)
        #expect(store._musicTrack.sourceBundleId == "app.neiro.ui")
        #expect(store._musicTrack.sourceApp == "Neiro")

        // 2. User quits Neiro; MediaRemote emits a follow-up snapshot with pid=0 and no clientBundleId
        let postQuitDict: [String: Any] = [
            "kMRMediaRemoteNowPlayingInfoTitle": "10月無口な君を忘れる (Piano ver.)",
            "kMRMediaRemoteNowPlayingInfoArtist": "Atarayo",
            "kMRMediaRemoteNowPlayingInfoDuration": 342.5,
            "kMRMediaRemoteNowPlayingInfoElapsedTime": 42.0,
            "kMRMediaRemoteNowPlayingInfoPlaybackRate": 0.0
        ]
        service.processMediaRemoteData(dict: postQuitDict, pid: 0, store: store)

        // Source app and bundle ID MUST remain Neiro ("app.neiro.ui"), never wiped out or replaced with Apple Music
        #expect(store._musicTrack.sourceBundleId == "app.neiro.ui")
        #expect(store._musicTrack.sourceApp == "Neiro")

        // 3. Resolving target player when clicking the album cover must return app.neiro.ui even though Neiro is not running
        let target = SystemMusicSyncService.resolveTargetPlayer(
            for: store._musicTrack,
            fallbackTrack: store._musicTrack
        )
        #expect(target.bundleId == "app.neiro.ui")
        #expect(target.appName == "Neiro")

        // 4. Even if sourceBundleId was accidentally empty or defaulted to com.apple.Music while sourceApp is "Neiro" or "Spotify",
        // resolveTargetPlayer infers the true player bundle ID from sourceApp
        let inferredNeiro = SystemMusicSyncService.resolveTargetPlayer(
            for: MusicTrackInfo(title: "Track", sourceApp: "Neiro", sourceBundleId: "com.apple.Music")
        )
        #expect(inferredNeiro.bundleId == "app.neiro.ui")
        #expect(inferredNeiro.appName == "Neiro")
    }

    @Test("Status heartbeat pauses when idle and re-arms on supported player launch, media notification, or drawer expansion")
    func testStatusHeartbeatPausesWhenIdleAndRearmsOnDemand() {
        let suiteName = TestDefaults.uniqueName("test_music_heartbeat_idle")
        let defaults = TestDefaults.make(suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = PurahWorkspaceStore(userDefaults: defaults)
        let service = SystemMusicSyncService()
        defer { service.stopListening() }

        var isSupportedPlayerRunning = false
        service.allowsStatusHeartbeatInTests = true
        service.supportedMediaPlayerRunningChecker = { _ in isSupportedPlayerRunning }

        // 1. No supported player running, nothing playing, drawer collapsed -> heartbeat stays paused.
        service.startListening(into: store)
        #expect(service.isListening)
        #expect(!service.isStatusHeartbeatActive, "2.0s heartbeat must stay paused when no supported player is running and nothing is playing")

        // 2. Unrelated app launch must not wake the heartbeat.
        service.handleApplicationLaunched(bundleIdentifier: "com.apple.TextEdit", store: store)
        #expect(!service.isStatusHeartbeatActive)

        // 3. Supported media player launches -> heartbeat automatically re-arms.
        isSupportedPlayerRunning = true
        service.handleApplicationLaunched(bundleIdentifier: "com.spotify.client", store: store)
        #expect(service.isStatusHeartbeatActive, "Launching a supported media player must re-arm the heartbeat")

        // 4. Supported player terminates and nothing is playing -> heartbeat pauses again.
        isSupportedPlayerRunning = false
        service.handleApplicationTerminated(bundleIdentifier: "com.spotify.client", store: store)
        #expect(!service.isStatusHeartbeatActive, "Quitting the last supported player while idle must pause the heartbeat")

        // 5. Media notification arrives with active playback -> heartbeat re-arms.
        let playNotif = Notification(
            name: Notification.Name("com.apple.Music.playerInfo"),
            object: nil,
            userInfo: [
                "Player State": "Playing",
                "Name": "Kass's Theme",
                "Artist": "Manaka Kataoka",
                "Total Time": 180000.0,
                "Player Position": 10.0
            ]
        )
        service.handleAppleMusicInfo(notification: playNotif, store: store)
        #expect(store._musicTrack.isPlaying)
        #expect(service.isStatusHeartbeatActive, "Incoming playback notification must re-arm the heartbeat")

        // 6. Playback halts while no player runs -> heartbeat pauses again.
        service.haltPlaybackToPaused(store: store)
        #expect(!store._musicTrack.isPlaying)
        #expect(!service.isStatusHeartbeatActive, "Halting playback with no supported player running must pause the heartbeat")

        // 7. Music drawer expands -> heartbeat re-arms; collapsing pauses it again.
        service.setDrawerExpanded(true, store: store)
        #expect(service.isStatusHeartbeatActive, "Expanding the Music drawer must re-arm the heartbeat")

        service.setDrawerExpanded(false, store: store)
        #expect(!service.isStatusHeartbeatActive, "Collapsing the Music drawer while idle must pause the heartbeat")
    }
}

