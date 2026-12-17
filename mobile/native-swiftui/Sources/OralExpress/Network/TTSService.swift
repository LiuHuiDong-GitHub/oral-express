//  TTSService.swift
//  豆包 seed-tts-1.0 语音合成 + 原生播放。
//  参数与 oral-direct.js 完全一致：speaker=zh_female_jitangmeimei_mars_bigtts,
//  speech_rate=-3, loudness_rate=9（必须是整数）, mp3 / 24000Hz。

import Foundation
import AVFoundation

struct TTSResult {
    var ok: Bool
    var reason: String
    var detail: String
}

final class TTSService {

    static let shared = TTSService()

    private let url = URL(string: "https://openspeech.bytedance.com/api/v3/tts/unidirectional")!
    private let speaker = "zh_female_jitangmeimei_mars_bigtts"

    private var player: AVAudioPlayer?
    private var generation = 0

    /// 合成并播放；调用方可用返回值判断是否成功。
    /// - Parameter speechRate: 豆包 speech_rate（百分比，0 为原速）。默认 -3（约 0.97 倍速）。
    func speak(_ text: String, language: String = "en", speechRate: Int = -3) async -> TTSResult {
        let key = Keys.doubao
        guard !key.isEmpty else { return TTSResult(ok: false, reason: "missing-key", detail: "") }
        let spoken = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { return TTSResult(ok: false, reason: "empty", detail: "") }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("seed-tts-1.0", forHTTPHeaderField: "X-Api-Resource-Id")
        request.setValue(UUID().uuidString, forHTTPHeaderField: "X-Api-Request-Id")
        request.setValue(key, forHTTPHeaderField: "X-Api-Key")

        let body: [String: Any] = [
            "user": ["uid": "oral-express-native"],
            "req_params": [
                "text": spoken,
                "speaker": speaker,
                "audio_params": [
                    "format": "mp3",
                    "sample_rate": 24000,
                    "speech_rate": speechRate,
                    "loudness_rate": 9
                ],
                "additions": "{\"explicit_language\":\"\(language)\",\"post_process\":{\"pitch\":0}}"
            ]
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else {
            return TTSResult(ok: false, reason: "encode", detail: "")
        }
        request.httpBody = bodyData

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = response as? HTTPURLResponse
            guard let status = http?.statusCode, (200..<300).contains(status) else {
                let raw = String(data: data, encoding: .utf8) ?? ""
                return TTSResult(ok: false,
                                 reason: "http-\(http?.statusCode ?? -1)",
                                 detail: raw.replacingOccurrences(of: "\n", with: " ").prefix(200).description)
            }
            let mp3 = Self.extractAudio(from: data)
            guard !mp3.isEmpty else {
                let raw = String(data: data, encoding: .utf8) ?? ""
                return TTSResult(ok: false, reason: "empty-audio", detail: raw.prefix(200).description)
            }
            generation += 1
            let gen = generation
            let played = await play(data: mp3)
            if gen != generation { return TTSResult(ok: false, reason: "cancelled", detail: "") }
            return TTSResult(ok: played, reason: played ? "" : "play-failed", detail: "")
        } catch {
            return TTSResult(ok: false, reason: error.localizedDescription, detail: "")
        }
    }

    func stop() {
        generation += 1
        player?.stop()
        player = nil
    }

    // MARK: - 流式 JSON 解析（接口返回多个 JSON 对象拼接，含 data 字段的 base64 mp3）

    private static func extractAudio(from data: Data) -> Data {
        let raw = String(decoding: data, as: UTF8.self)
        var result = Data()
        let bytes = Array(raw.utf8)
        var index = 0
        while index < bytes.count {
            while index < bytes.count && (bytes[index] == 0x20 || bytes[index] == 0x0A || bytes[index] == 0x0D || bytes[index] == 0x09) {
                index += 1
            }
            guard index < bytes.count, bytes[index] == UInt8(ascii: "{") else {
                index += 1
                continue
            }
            let start = index
            var depth = 0
            var inString = false
            var escaped = false
            while index < bytes.count {
                let c = bytes[index]
                if inString {
                    if escaped { escaped = false }
                    else if c == UInt8(ascii: "\\") { escaped = true }
                    else if c == UInt8(ascii: "\"") { inString = false }
                } else if c == UInt8(ascii: "\"") {
                    inString = true
                } else if c == UInt8(ascii: "{") {
                    depth += 1
                } else if c == UInt8(ascii: "}") {
                    depth -= 1
                    if depth == 0 {
                        index += 1
                        break
                    }
                }
                index += 1
            }
            let slice = Data(bytes[start..<min(index, bytes.count)])
            if let obj = try? JSONSerialization.jsonObject(with: slice) as? [String: Any],
               let b64 = obj["data"] as? String,
               let chunk = Data(base64Encoded: b64) {
                result.append(chunk)
            }
        }
        return result
    }

    // MARK: - 播放

    private func play(data: Data) async -> Bool {
        let started = await MainActor.run { [weak self] () -> Bool in
            guard let self else { return false }
            self.player?.stop()
            do {
                let p = try AVAudioPlayer(data: data)
                p.prepareToPlay()
                self.player = p
                return p.play()
            } catch {
                self.player = nil
                return false
            }
        }
        // 按播放时长等待，最长 20 秒兜底。
        let duration = await MainActor.run { [weak self] in self?.player?.duration ?? 0 }
        let wait = duration > 0 ? min(duration + 0.2, 20) : 20
        try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        return started
    }
}
