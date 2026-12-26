import Foundation
import MediaPlayer
import WebKit
import AVFoundation

@MainActor
final class SoundEngine: NSObject, AVAudioPlayerDelegate {
    private static let extensions = ["mp3","m4a","flac","wav","aif","aiff","aac","caf"]
    private enum Problem: Error { case invalid }
    private var player: AVAudioPlayer?
    private var current = ""
    private var title = ""
    private var artist = ""
    private var stopAt: Date?
    private var remoteTargets: [(MPRemoteCommand,Any)] = []

    private func configureRemote() {
        if !remoteTargets.isEmpty { return }
        let center = MPRemoteCommandCenter.shared()
        for (button, action) in [(center.playCommand,"play"),(center.pauseCommand,"pause"),
                                 (center.nextTrackCommand,"next"),(center.previousTrackCommand,"prev")] {
            let token = button.addTarget { [weak self] _ in
                Task { @MainActor in
                    self?.view?.evaluateJavaScript("window.iosTransport?.('\(action)')")
                }
                return .success
            }
            remoteTargets.append((button,token))
        }
    }

    private func nowPlaying() {
        guard let sound = player else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title, MPMediaItemPropertyArtist: artist,
            MPMediaItemPropertyPlaybackDuration: sound.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: sound.currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: sound.isPlaying ? sound.rate : 0
        ]
    }
    private var timer: Timer?
    private weak var view: WKWebView?
    private var writes: [String: FileHandle] = [:]
    private let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Music", isDirectory: true)

    private func file(_ id: String) throws -> URL {
        guard id.count > 36, UUID(uuidString: String(id.prefix(36)))?.uuidString == String(id.prefix(36)), id.dropFirst(36).first == ".", Self.extensions.contains(String(id.dropFirst(37))) else { throw Problem.invalid }
        return directory.appendingPathComponent(id)
    }

    func command(_ args: [String:String], web: WKWebView?) throws -> Any {
        view = web
        let id = args["id"] ?? ""
        switch args["action"] {
        case "sleep":
            let delay = Double(args["seconds"] ?? "") ?? 0
            stopAt = delay > 0 ? Date().addingTimeInterval(delay) : nil
        case "begin":
            guard let ext = args["ext"], Self.extensions.contains(ext) else { throw Problem.invalid }
            let key = UUID().uuidString + "." + ext
            var dir = directory
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var attrs = URLResourceValues()
            attrs.isExcludedFromBackup = true
            try dir.setResourceValues(attrs)
            let path = try file(key)
            try Data().write(to: path, options: .completeFileProtectionUntilFirstUserAuthentication)
            writes[key] = try FileHandle(forWritingTo: path)
            return key
        case "append":
            guard let handle = writes[id], let encoded = args["chunk"],
                  let data = Data(base64Encoded: encoded), data.count <= 262144 else { throw Problem.invalid }
            try handle.write(contentsOf: data)
        case "finish":
            guard let handle = writes[id] else { throw Problem.invalid }
            guard let expected = UInt64(args["size"] ?? ""), expected > 0,
                  try handle.offset() == expected else { throw Problem.invalid }
            try handle.close()
            writes[id] = nil
        case "abort":
            if let handle = writes.removeValue(forKey: id) {
                try? handle.close()
                try FileManager.default.removeItem(at: file(id))
            }
        case "remove":
            try FileManager.default.removeItem(at: file(id))
        case "load":
            timer?.invalidate()
            player?.stop()
            current = ""
            player = nil
            nowPlaying()
            title = args["title"] ?? ""
            artist = args["artist"] ?? ""
            if id.isEmpty { return 0 }
            let sound = try AVAudioPlayer(contentsOf: file(id))
            sound.enableRate = true
            sound.delegate = self
            sound.prepareToPlay()
            player = sound
            current = id
            return sound.duration
        case "play":
            guard let sound = player, current == id else { throw Problem.invalid }
            try AVAudioSession.sharedInstance().setActive(true)
            if sound.currentTime >= sound.duration { sound.currentTime = 0 }
            configureRemote()
            guard sound.play() else { throw Problem.invalid }
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
        case "pause":
            player?.pause()
            timer?.invalidate()
        case "seek":
            if let value = Double(args["value"] ?? ""), value.isFinite {
                player?.currentTime = max(0,value)
            }
        case "rate":
            if let rate = Float(args["value"] ?? ""), (0.5...2).contains(rate) { player?.rate = rate }
        default: throw Problem.invalid
        }
        if ["play","pause","seek","rate"].contains(args["action"] ?? "") { nowPlaying() }
        return true
    }

    private func tick() {
        guard let sound = player else { return }
        if let limit = stopAt, Date() >= limit { sound.pause(); stopAt = nil }
        if !sound.isPlaying { timer?.invalidate(); nowPlaying() }
        send(sound.isPlaying ? "time" : "pause", sound.currentTime)
    }

    private func send(_ event: String, _ seconds: Double) {
        view?.evaluateJavaScript("window.songjianAudio?.('\(current)','\(event)',\(seconds))")
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard player === self.player else { return }
            self.timer?.invalidate()
            player.currentTime = 0
            self.send(flag ? "end" : "pause", 0)
        }
    }
}
