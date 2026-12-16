//  ASRService.swift
//  豆包语音识别（volc.seedasr.auc）：submit + 轮询 query。
//  网页端把录音重采样到 16k、封装 WAV 后上传；这里做同样的处理。

import Foundation

struct ASRResult {
    var ok: Bool
    var text: String
    var reason: String
}

final class ASRService {

    static let shared = ASRService()

    private let submitURL = URL(string: "https://openspeech.bytedance.com/api/v3/auc/bigmodel/submit")!
    private let queryURL = URL(string: "https://openspeech.bytedance.com/api/v3/auc/bigmodel/query")!

    /// - Parameters:
    ///   - samples: Float32 PCM，范围 [-1, 1]
    ///   - sampleRate: 原始采样率
    ///   - language: "en-US" 或 "zh-CN"
    func recognize(samples: [Float], sampleRate: Double, language: String) async -> ASRResult {
        let key = Keys.doubao
        guard !key.isEmpty else { return ASRResult(ok: false, text: "", reason: "missing-key") }
        guard !samples.isEmpty else { return ASRResult(ok: false, text: "", reason: "silence") }

        let pcm16k = Self.resampleTo16kInt16(samples, sourceRate: sampleRate)
        guard !pcm16k.isEmpty else { return ASRResult(ok: false, text: "", reason: "empty") }
        let wav = Self.makeWAV(pcm16k: pcm16k, sampleRate: 16000)
        let audioB64 = wav.base64EncodedString()
        let requestId = UUID().uuidString
        let lang = language.lowercased().hasPrefix("zh") ? "zh-CN" : "en-US"

        let submitBody: [String: Any] = [
            "user": ["uid": "oral-express-native"],
            "audio": [
                "data": audioB64,
                "format": "wav",
                "codec": "raw",
                "rate": 16000,
                "bits": 16,
                "channel": 1,
                "language": lang
            ],
            "request": [
                "model_name": "bigmodel",
                "enable_itn": true,
                "enable_punc": true,
                "show_utterances": false
            ]
        ]

        var submit = URLRequest(url: submitURL)
        submit.httpMethod = "POST"
        submit.timeoutInterval = 45
        submit.setValue("application/json", forHTTPHeaderField: "Content-Type")
        submit.setValue("volc.seedasr.auc", forHTTPHeaderField: "X-Api-Resource-Id")
        submit.setValue(requestId, forHTTPHeaderField: "X-Api-Request-Id")
        submit.setValue(key, forHTTPHeaderField: "X-Api-Key")
        submit.httpBody = try? JSONSerialization.data(withJSONObject: submitBody)

        do {
            _ = try await URLSession.shared.data(for: submit)
        } catch {
            return ASRResult(ok: false, text: "", reason: "network")
        }

        // 轮询结果：最多 24 次，间隔 600~800ms。
        try? await Task.sleep(nanoseconds: 600_000_000)
        for attempt in 0..<24 {
            var query = URLRequest(url: queryURL)
            query.httpMethod = "POST"
            query.timeoutInterval = 45
            query.setValue("application/json", forHTTPHeaderField: "Content-Type")
            query.setValue("volc.seedasr.auc", forHTTPHeaderField: "X-Api-Resource-Id")
            query.setValue(requestId, forHTTPHeaderField: "X-Api-Request-Id")
            query.setValue(key, forHTTPHeaderField: "X-Api-Key")
            query.httpBody = Data("{}".utf8)

            guard let (data, response) = try? await URLSession.shared.data(for: query) else {
                return ASRResult(ok: false, text: "", reason: "network")
            }
            let http = response as? HTTPURLResponse
            let statusCode = http?.value(forHTTPHeaderField: "x-api-status-code") ?? String(http?.statusCode ?? 0)
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            let text = Self.extractText(body)

            if statusCode == "20000001" || statusCode == "20000002" {
                if attempt >= 23 { return ASRResult(ok: false, text: "", reason: "timeout") }
                try? await Task.sleep(nanoseconds: 800_000_000)
                continue
            }
            if statusCode == "20000003" {
                return ASRResult(ok: false, text: "", reason: "silence")
            }
            if text.isEmpty {
                let reason = statusCode.hasPrefix("200") ? "empty" : "asr-\(statusCode)"
                return ASRResult(ok: false, text: "", reason: reason)
            }
            return ASRResult(ok: true, text: text, reason: "")
        }
        return ASRResult(ok: false, text: "", reason: "timeout")
    }

    private static func extractText(_ body: [String: Any]) -> String {
        if let result = body["result"] as? [String: Any], let text = result["text"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let text = body["text"] as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    // MARK: - 重采样 / WAV 封装

    private static func resampleTo16kInt16(_ input: [Float], sourceRate: Double) -> [Int16] {
        guard sourceRate > 0, !input.isEmpty else { return [] }
        let ratio = sourceRate / 16000
        let outLen = max(1, Int(Double(input.count) / ratio))
        var output = [Int16](repeating: 0, count: outLen)
        for i in 0..<outLen {
            let x = Double(i) * ratio
            let i0 = min(input.count - 1, Int(x))
            let i1 = min(input.count - 1, i0 + 1)
            let t = x - Double(i0)
            let value = input[i0] * Float(1 - t) + input[i1] * Float(t)
            let clamped = max(-32767, min(32767, Int((value * 32767).rounded())))
            output[i] = Int16(clamped)
        }
        return output
    }

    private static func makeWAV(pcm16k: [Int16], sampleRate: Int) -> Data {
        var data = Data()
        let dataBytes = pcm16k.count * 2
        func appendString(_ s: String) { data.append(contentsOf: Array(s.utf8)) }
        func appendUInt32(_ v: UInt32) { var le = v.littleEndian; withUnsafeBytes(of: &le) { data.append(contentsOf: $0) } }
        func appendUInt16(_ v: UInt16) { var le = v.littleEndian; withUnsafeBytes(of: &le) { data.append(contentsOf: $0) } }

        appendString("RIFF")
        appendUInt32(UInt32(36 + dataBytes))
        appendString("WAVE")
        appendString("fmt ")
        appendUInt32(16)
        appendUInt16(1)
        appendUInt16(1)
        appendUInt32(UInt32(sampleRate))
        appendUInt32(UInt32(sampleRate * 2))
        appendUInt16(2)
        appendUInt16(16)
        appendString("data")
        appendUInt32(UInt32(dataBytes))
        for sample in pcm16k {
            var le = sample.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        return data
    }
}
