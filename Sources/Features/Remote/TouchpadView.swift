import SwiftUI

enum TouchpadMode: String, CaseIterable, Identifiable {
    case touchpad
    case dpad

    var id: String { rawValue }

    var label: String {
        switch self {
        case .touchpad: return "Тачпад"
        case .dpad: return "Крестовина"
        }
    }
}

struct TouchpadView: View {
    let mode: TouchpadMode
    let showsPointer: Bool
    var onMove: (Float, Float) -> Void
    var onClick: () -> Void
    var onCenter: () -> Void
    var onSwipe: (RemoteKey) -> Void
    var onScroll: (Float, Float) -> Void
    var onBack: () -> Void
    var onLongPress: () -> Void

    @State private var startDate = Date.distantPast
    @State private var totalTranslation: CGSize = .zero
    @State private var firedStep = 0
    @State private var lastMoveDate = Date.distantPast
    @State private var isTwoFinger = false
    @State private var didLongPress = false
    @State private var isTouching = false
    @State private var padSize: CGSize = .zero

    private let dpadStep: CGFloat = 30
    private let tapMaxDistance: CGFloat = 12
    private let tapMaxDuration: Double = 0.3
    private let moveThrottle: TimeInterval = 0.03

    var body: some View {
        ZStack {
            disc
            rings
            glowRing
            centerContent
        }
        .scaleEffect(isTouching ? 0.985 : 1)
        .animation(.easeOut(duration: 0.15), value: isTouching)
        .contentShape(Circle())
        .gesture(combinedGesture())
        .simultaneousGesture(
            MagnificationGesture()
                .onChanged { value in
                    if value.magnitude > 1.15 {
                        isTwoFinger = true
                    }
                }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { padSize = $0 }
        .accessibilityAction(named: Text("OK"), onCenter)
    }

    private var disc: some View {
        Circle()
            .fill(
                LinearGradient(colors: [Color(white: 0.17), Color(white: 0.11)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
            )
            .overlay(
                Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
    }

    private var rings: some View {
        ForEach(0..<6, id: \.self) { index in
            Circle()
                .strokeBorder(Color.white.opacity(0.05), lineWidth: 1)
                .padding(CGFloat(14 + index * 15))
        }
    }

    private var glowRing: some View {
        Circle()
            .strokeBorder(
                LinearGradient(colors: [Color.cyan.opacity(0.9), Color.blue.opacity(0.8)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                lineWidth: isTouching ? 4 : 2.5
            )
            .frame(width: 64, height: 64)
            .blur(radius: isTouching ? 2.5 : 1.5)
            .shadow(color: Color.blue.opacity(isTouching ? 0.8 : 0.45),
                    radius: isTouching ? 14 : 8)
            .animation(.easeOut(duration: 0.12), value: isTouching)
    }

    @ViewBuilder
    private var centerContent: some View {
        if !isTouching {
            Group {
                if mode == .dpad {
                    Image(systemName: "rectangle.inset.filled")
                } else if showsPointer {
                    Image(systemName: "hand.point.up.left")
                } else {
                    Image(systemName: "hand.draw")
                }
            }
            .font(.system(size: 26, weight: .light))
            .foregroundStyle(.white.opacity(0.3))
        }
    }

    private func combinedGesture() -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                handleDragChanged(value)
            }
            .onEnded { value in
                handleDragEnded(value)
            }
    }

    private func handleDragChanged(_ value: DragGesture.Value) {
        if startDate == Date.distantPast {
            startDate = Date()
            totalTranslation = value.translation
            firedStep = 0
            didLongPress = false
            isTouching = true
        }
        let now = Date()
        let delta = CGSize(width: value.translation.width - totalTranslation.width,
                           height: value.translation.height - totalTranslation.height)
        totalTranslation = value.translation

        if isTwoFinger {
            if now.timeIntervalSince(lastMoveDate) >= moveThrottle {
                lastMoveDate = now
                onScroll(Float(delta.width) * 3, Float(delta.height) * 3)
            }
            if value.translation.height < -50 && !didLongPress {
                didLongPress = true
                onBack()
            }
            return
        }

        if mode == .dpad || !showsPointer {
            let distance = hypot(value.translation.width, value.translation.height)
            let step = Int(distance / dpadStep)
            while firedStep < step {
                firedStep += 1
                onSwipe(dominantKey(translation: value.translation))
            }
        } else if showsPointer {
            if now.timeIntervalSince(lastMoveDate) >= moveThrottle {
                lastMoveDate = now
                onMove(Float(delta.width), Float(delta.height))
            }
        }
    }

    private func handleDragEnded(_ value: DragGesture.Value) {
        defer {
            startDate = Date.distantPast
            totalTranslation = .zero
            firedStep = 0
            isTwoFinger = false
            didLongPress = false
            isTouching = false
        }
        let duration = Date().timeIntervalSince(startDate)
        let distance = hypot(value.translation.width, value.translation.height)
        guard duration < tapMaxDuration, distance < tapMaxDistance else {
            if mode == .dpad, duration >= tapMaxDuration, distance < tapMaxDistance {
                onLongPress()
            }
            return
        }
        let centerDistance = hypot(value.startLocation.x - padSize.width / 2,
                                   value.startLocation.y - padSize.height / 2)
        if centerDistance <= 32 { onCenter() }
        else { onClick() }
    }

    private func dominantKey(translation: CGSize) -> RemoteKey {
        if abs(translation.width) >= abs(translation.height) {
            return translation.width > 0 ? .right : .left
        }
        return translation.height > 0 ? .down : .up
    }
}
