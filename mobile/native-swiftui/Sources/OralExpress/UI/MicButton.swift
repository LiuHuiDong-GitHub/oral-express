//  MicButton.swift
//  与 ipad.css 一致：iPad 124px / iPhone 96px 圆形，蓝色径向渐变（中心 35% / 30%），
//  按下放大 1.12 并出现脉冲环。按住说话、松手结束。

import SwiftUI

struct MicButton: View {

    let size: CGFloat
    let isRecording: Bool
    let isEnabled: Bool
    let onPress: () -> Void
    let onRelease: () -> Void

    @State private var isPressed = false
    @State private var pulseScale: CGFloat = 0.92
    @State private var pulseOpacity: Double = 0.7

    private var iconSize: CGFloat { size * 0.36 }

    var body: some View {
        ZStack {
            if isRecording {
                Circle()
                    .stroke(Color.micMid.opacity(0.28), lineWidth: 2)
                    .frame(width: size + 20, height: size + 20)
                    .scaleEffect(pulseScale)
                    .opacity(pulseOpacity)
            }

            Circle()
                .fill(
                    RadialGradient(
                        colors: [.micLight, .micMid, .micDeep],
                        center: UnitPoint(x: 0.35, y: 0.30),
                        startRadius: 2,
                        endRadius: size * 0.78
                    )
                )
                .frame(width: size, height: size)
                .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 1))
                .shadow(color: Color.micMid.opacity(isRecording ? 0.45 : 0.35),
                        radius: isRecording ? size * 0.20 : size * 0.15,
                        x: 0,
                        y: isRecording ? size * 0.17 : size * 0.11)
                .scaleEffect(isRecording ? 1.12 : 1)

            Image(systemName: "mic.fill")
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(.white.opacity(isEnabled ? 1 : 0.45))
        }
        .frame(width: size + 24, height: size + 24)
        .contentShape(Circle())
        .opacity(isEnabled ? 1 : 0.4)
        .scaleEffect(isPressed ? 1.06 : 1)
        .animation(.easeInOut(duration: 0.16), value: isRecording)
        .animation(.easeInOut(duration: 0.16), value: isPressed)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard isEnabled else { return }
                    if !isPressed {
                        isPressed = true
                        onPress()
                    }
                }
                .onEnded { _ in
                    guard isPressed else { return }
                    isPressed = false
                    onRelease()
                }
        )
        .onChange(of: isRecording) { _, recording in
            if recording { startPulse() } else { stopPulse() }
        }
        .accessibilityLabel(isRecording ? "正在录音，松开结束" : "按住说话")
        .accessibilityAddTraits(.isButton)
    }

    private func startPulse() {
        pulseScale = 0.92
        pulseOpacity = 0.7
        withAnimation(.easeOut(duration: 1.1).repeatForever(autoreverses: false)) {
            pulseScale = 1.18
            pulseOpacity = 0
        }
    }

    private func stopPulse() {
        withAnimation(.easeOut(duration: 0.15)) {
            pulseScale = 0.92
            pulseOpacity = 0
        }
    }
}
