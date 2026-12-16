//  AudioService.swift
//  原生录音：AVAudioEngine 采集 Float32 PCM，按住说话。
//  同时负责 AVAudioSession 的配置与前后台恢复——这是解决“退出再进入麦克风无声”的关键。

import Foundation
import AVFoundation

final class AudioService {

    static let shared = AudioService()

    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private let lock = NSLock()
    /// 串行化「激活会话 + 装卸 tap + 启动引擎」，重复预热/并发预热会重复 installTap 导致崩溃
    private let setupLock = NSLock()
    private var collected: [Float] = []
    private var isRunning = false
    private var isCollecting = false

    private(set) var sampleRate: Double = 48000
    private var recordingFlag = false
    var isRecording: Bool {
        lock.lock(); defer { lock.unlock() }
        return recordingFlag
    }

    // MARK: - 会话

    /// 配置并激活音频会话。App 回到前台、开始录音前都调用一次。
    @discardableResult
    func activateSession() -> Bool {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord,
                                    mode: .default,
                                    options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
            try session.setActive(true, options: [])
            return true
        } catch {
            #if DEBUG
            print("[AudioService] activate session failed: \(error)")
            #endif
            return false
        }
    }

    func deactivateSession() {
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
    }

    // MARK: - 预热

    /// 提前把音频引擎和 tap 挂好，按下麦克风时只剩开关标志（O(1)），
    /// 避免首次按键的 100~300ms 卡顿（原版 warmCapture 的等价实现）。
    func warmUp() {
        lock.lock()
        let running = isRunning
        lock.unlock()
        guard !running else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            BootTrace.mark("音频引擎预热开始")
            _ = self?.startEngineIfNeeded()
            BootTrace.mark("音频引擎预热完成")
        }
    }

    /// 启动引擎并常驻（录音开始/结束只切换采集开关）。
    private func startEngineIfNeeded() -> Bool {
        setupLock.lock()
        defer { setupLock.unlock() }
        lock.lock()
        let running = isRunning
        lock.unlock()
        if running { return true }

        guard activateSession() else { return false }

        let input = engine.inputNode
        let inputFormat = input.inputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0 else { return false }
        sampleRate = inputFormat.sampleRate

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
            guard let self, let channel = buffer.floatChannelData?[0] else { return }
            let count = Int(buffer.frameLength)
            guard count > 0, self.lock.try() else { return }
            defer { self.lock.unlock() }
            guard self.isCollecting else { return }
            self.collected.append(contentsOf: UnsafeBufferPointer(start: channel, count: count))
        }

        do {
            engine.prepare()
            try engine.start()
            lock.lock()
            isRunning = true
            lock.unlock()
            return true
        } catch {
            input.removeTap(onBus: 0)
            #if DEBUG
            print("[AudioService] engine start failed: \(error)")
            #endif
            return false
        }
    }

    // MARK: - 录音

    func startRecording() -> Bool {
        lock.lock()
        let running = isRunning
        lock.unlock()

        // 快路径：引擎已预热，只清缓冲并打开采集开关，立刻返回。
        if !running, !startEngineIfNeeded() { return false }

        lock.lock()
        guard isRunning else { lock.unlock(); return false }
        collected.removeAll(keepingCapacity: true)
        isCollecting = true
        recordingFlag = true
        lock.unlock()
        return true
    }

    /// 停止录音并返回采集到的样本（Float32）。引擎保持预热，下次按下无需重启。
    func stopRecording() -> (samples: [Float], sampleRate: Double) {
        lock.lock()
        guard recordingFlag else { lock.unlock(); return ([], sampleRate) }
        recordingFlag = false
        isCollecting = false
        let samples = collected
        collected.removeAll(keepingCapacity: true)
        let rate = sampleRate
        lock.unlock()
        return (samples, rate)
    }

    func cancelRecording() {
        _ = stopRecording()
    }
}
