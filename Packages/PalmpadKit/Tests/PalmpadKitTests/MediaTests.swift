import Foundation
import Testing
@testable import PalmpadKit

struct MediaTests {
    @Test func mediaMessagesRoundTrip() throws {
        let messages: [Message] = [
            .nowPlaying(NowPlaying(title: "Song", artist: "Band", duration: 200, elapsed: 12, rate: 1, artworkID: "a1")),
            .nowPlaying(nil),
            .image(ImageAsset(id: "a1", data: Data(repeating: 7, count: 40_000))),
            .media(.seek(to: 42.5)),
            .media(.skip(by: -15)),
            .media(.subscribe(true)),
            .audio(AudioState(volume: 0.5, muted: false,
                              outputs: [AudioOutput(id: "BuiltIn", name: "MacBook Pro Speakers", kind: .builtIn)],
                              currentOutputID: "BuiltIn")),
            .audioCommand(.selectOutput(id: "BuiltIn")),
            .audioCommand(.stepVolume(up: true)),
            .goodbye(Goodbye(reason: .idle, idleMinutes: 15)),
            .goodbye(Goodbye(reason: .sleep)),
            .macState(MacState(locked: true)),
            .macCommand(.wake),
            .macState(MacState(locked: false, keepAwake: true, brightness: 0.58, darkMode: true)),
            .macCommand(.setBrightness(0.4)),
            .macCommand(.stepBrightness(up: false)),
            .macCommand(.setKeepAwake(true)),
            .macCommand(.setDarkMode(false)),
            .macCommand(.displayOff),
            .macInfo(MacInfo(model: "MacBook Air (M2, 2022)", modelIdentifier: "Mac14,2", systemVersion: "macOS 27.2",
                             helperVersion: "1.0 (1)", battery: .init(level: 0.82, charging: true, pluggedIn: true),
                             permissions: [.init(name: "Accessibility", state: .granted, detail: "Moves the pointer.")])),
            .macInfo(MacInfo(model: "Mac16,10", modelIdentifier: "Mac16,10", systemVersion: "macOS 27.2",
                             helperVersion: "1.0 (1)", battery: nil, permissions: [])),
        ]
        for message in messages {
            let framed = try MessageCodec.encodeFramed(Envelope(seq: 1, sentAt: 0, message: message))
            let payload = framed.dropFirst(4)
            #expect(try MessageCodec.decode(payload: Data(payload)).message == message)
        }
    }

    @Test func artworkFitsInOneFrame() throws {
        // A 300 px JPEG is about 30 KB; even a 600 KB image, base64 in JSON, stays under the limit.
        let framed = try MessageCodec.encodeFramed(Envelope(seq: 1, sentAt: 0, message: .image(ImageAsset(id: "x", data: Data(count: 600_000)))))
        #expect(framed.count < Framing.maxPayloadLength)
    }

    @Test func elapsedAdvancesWhilePlayingAndStopsAtTheEnd() {
        let playing = NowPlaying(title: "t", duration: 100, elapsed: 90, rate: 1)
        #expect(playing.elapsed(after: 5) == 95)
        #expect(playing.elapsed(after: 30) == 100)
        let paused = NowPlaying(title: "t", duration: 100, elapsed: 90, rate: 0)
        #expect(paused.elapsed(after: 30) == 90)
        let live = NowPlaying(title: "t", elapsed: 10, rate: 1)
        #expect(live.elapsed(after: 5) == 15)
    }

    /// Commands reported on 2026-11-27: Music lists 4 and 5 (tracks) plus 24 (seek);
    /// Dia playing a web video lists only play, pause, toggle, stop and 24.
    @Test func skipButtonsOnlyWhenThereAreNoTracksToChange() {
        let music = NowPlaying(title: "Heartless", canSeek: true, canSkip: false, canChangeTrack: true)
        let webVideo = NowPlaying(title: "Episode 5", canSeek: true, canSkip: false, canChangeTrack: false)
        let podcast = NowPlaying(title: "Show", canSeek: false, canSkip: true, canChangeTrack: false)
        let radio = NowPlaying(title: "Live", canSeek: false, canSkip: false, canChangeTrack: false)
        #expect(!music.usesSkipButtons)
        #expect(webVideo.usesSkipButtons)
        #expect(podcast.usesSkipButtons)
        #expect(!radio.usesSkipButtons)
    }
}
