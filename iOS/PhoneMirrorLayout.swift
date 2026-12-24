import SwiftUI
import UIKit

// MARK: - iPhone mirror layout (custom build)
//
// An iPhone is too small to show a mirrored Mac screen at a usable size, and
// pointing on it from the picture itself is fiddly. So while mirroring, the
// iPhone becomes a remote control: everything around the controls is ONE
// trackpad, with the Mac screen drawn in it. The picture takes no touch: every
// finger, on the picture or beside it, drives the pointer. Extend mode, and
// the iPad, keep the picture layout.
//
//   portrait:  bar on top; trackpad; keys row (inverted T); keyboard
//   landscape: the picture spans the full width of the screen; the icon
//              column, the keys row and the keyboard lie over it
//
// A pinch zooms the picture (locally: the Mac is not told). Whatever does not
// fit in the uncovered part of the screen is reached by following the cursor,
// with a margin, like the iPad does above its keyboard (VideoView.followCursor).
//
// Every piece is placed by hand from the screen size in ONE view tree, so a
// rotation only moves them: the video view (which owns the keyboard's first
// responder) is never rebuilt, and the keyboard stays up.

struct PhoneMirrorLayout: View {
    @ObservedObject var receiver: StreamReceiver
    let useMetal: Bool
    @ObservedObject private var controls = LocalControls.shared
    /// Window safe-area insets (the screen itself ignores the safe area).
    @State private var insets = UIEdgeInsets.zero
    /// The pointer mode to put back when leaving the layout.
    @State private var savedMode: LocalPointerMode?

    private let barHeight = LocalControls.barHeight
    private let columnWidth: CGFloat = 44
    /// Keys row heights: two lines (inverted T) in portrait, one in landscape.
    private let keysRowPortrait: CGFloat = 2 * 38 + 3 * 4
    private let keysRowLandscape: CGFloat = 38 + 2 * 4

    private var videoAspect: CGFloat {
        let size = receiver.videoSize
        return size.width > 0 && size.height > 0 ? size.width / size.height : 16.0 / 10.0
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let landscape = w > h
            // Room the keyboard takes at the bottom (home indicator included
            // when none: the screen ignores the safe area, and so the keyboard's).
            let bottom = controls.dockedKeyboardHeight > 0 ? controls.dockedKeyboardHeight : insets.bottom
            let keysH: CGFloat = !controls.keyboardVisible ? 0
                : (landscape ? keysRowLandscape : keysRowPortrait)
            // Left/right keep clear of the notch in landscape.
            let left = max(8, insets.left), right = max(8, insets.right)
            let top = landscape ? 6 : insets.top

            // The rectangles of the three pieces, per orientation. The pieces
            // themselves are the same views in both (only their frames
            // change), so a rotation never rebuilds them.
            let r = rects(w: w, h: h, landscape: landscape, bottom: bottom, keysH: keysH,
                          left: left, right: right, top: top)
            let controlsRect = r.controls, padRect = r.pad, keysRect = r.keys

            ZStack(alignment: .topLeading) {
                TrackpadSurface(receiver: receiver, fullScreen: landscape) {
                    picture(viewport(landscape: landscape, h: h, rects: r))
                }
                .frame(width: padRect.width, height: padRect.height)
                .position(x: padRect.midX, y: padRect.midY)
                LocalControlBar(receiver: receiver, compact: true, showsPointerMode: false,
                                vertical: landscape)
                    .frame(width: controlsRect.width, height: controlsRect.height, alignment: .top)
                    .position(x: controlsRect.midX, y: controlsRect.midY)
                MacKeysRow(layout: landscape ? .phoneWide : .phone)
                    .frame(width: keysRect.width, height: keysRect.height)
                    // Over the picture in landscape, over black in portrait.
                    .background(RoundedRectangle(cornerRadius: 10)
                        .fill(Color.black.opacity(landscape && controls.keyboardVisible ? 0.85 : 0)))
                    .position(x: keysRect.midX, y: keysRect.midY)
            }
            .frame(width: w, height: h, alignment: .topLeading)
            .animation(.easeOut(duration: 0.25), value: controls.dockedKeyboardHeight)
            .animation(.easeOut(duration: 0.25), value: controls.keyboardVisible)
        }
        .background(Color.black)
        .background(SafeAreaInsetsReader { insets = $0 })
        .onAppear {
            // A phone trackpad only makes sense as a mouse: force it, and put
            // the user's choice back on the way out.
            savedMode = controls.mode
            controls.setTransientMode(.trackpad)   // not persisted: a kill here must not stick
            controls.rightClickArmed = false
            // A keyboard raised in the other layout belongs to a view that is
            // gone; start from a clean state. Nothing here slides the picture.
            controls.keyboardVisible = false
            controls.followKeyboard = false
        }
        .onDisappear {
            controls.followKeyboard = true
            if let saved = savedMode { controls.setTransientMode(saved) }
            savedMode = nil
        }
    }

    private func rects(w: CGFloat, h: CGFloat, landscape: Bool, bottom: CGFloat, keysH: CGFloat,
                       left: CGFloat, right: CGFloat, top: CGFloat)
        -> (controls: CGRect, pad: CGRect, keys: CGRect) {
        if landscape {
            let x = left + columnWidth + 8
            let rightW = max(0, w - x - right)
            return (CGRect(x: left, y: top, width: columnWidth, height: max(0, h - bottom - top)),
                    CGRect(x: 0, y: 0, width: w, height: h),
                    CGRect(x: x, y: h - bottom - keysH, width: rightW, height: keysH))
        }
        let zoneTop = top + barHeight + 8
        return (CGRect(x: 0, y: top, width: w, height: barHeight),
                CGRect(x: 10, y: zoneTop, width: max(0, w - 20),
                       height: max(0, h - bottom - keysH - zoneTop - 8)),
                CGRect(x: 0, y: h - bottom - keysH, width: w, height: keysH))
    }

    /// Where the picture may be drawn in the pad, and which part of it the
    /// controls leave uncovered.
    private func viewport(landscape: Bool, h: CGFloat,
                          rects r: (controls: CGRect, pad: CGRect, keys: CGRect)) -> PictureViewport {
        guard landscape else { return PictureViewport(fillsWidth: false, covered: .zero) }
        return PictureViewport(
            fillsWidth: true,
            covered: UIEdgeInsets(top: 0, left: r.controls.maxX + 8,
                                  bottom: controls.keyboardVisible ? h - r.keys.minY : 0,
                                  right: insets.right))
    }

    /// The Mac screen, untouchable. It still owns the keyboard's first
    /// responder (MacKeyInputView lives inside VideoView) and shows the cursor
    /// echo, so it must stay in the tree. The view fills the pad and places
    /// the picture inside itself.
    private func picture(_ viewport: PictureViewport) -> some View {
        VideoLayerView(displayLayer: receiver.displayLayer,
                       receiver: receiver,
                       useMetal: useMetal,
                       viewport: viewport)
            .id(useMetal)
            .allowsHitTesting(false)
    }
}

/// How `VideoView` places a zoomable picture that follows the cursor.
struct PictureViewport: Equatable {
    /// At rest the picture spans the view's width, even if it then overflows
    /// its height; otherwise it fits whole, at the top.
    var fillsWidth: Bool
    /// What lies over the view's edges: the cursor is kept clear of it, and
    /// the picture can slide far enough for its own edges to come out.
    var covered: UIEdgeInsets

    static let restingMargin: CGFloat = 12
    /// Past this fraction of the uncovered length from either edge, the
    /// picture follows the cursor (same as the iPad's keyboard shift).
    static let followMargin: CGFloat = 0.4

    /// Frame of the picture. `previous` is its frame so far: zooming holds the
    /// cursor still on screen, and the picture only slides when the cursor
    /// gets near an edge.
    func frame(video: CGSize, in bounds: CGSize, zoom: CGFloat, cursor: CGPoint, previous: CGRect?) -> CGRect {
        let m = fillsWidth ? 0 : Self.restingMargin
        let fitWidth = max(1, bounds.width - 2 * m) / video.width
        let fitHeight = max(1, bounds.height - 2 * m) / video.height
        let scale = (fillsWidth ? fitWidth : min(fitWidth, fitHeight)) * zoom
        let size = CGSize(width: video.width * scale, height: video.height * scale)
        let old = previous ?? CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                                     width: size.width, height: size.height)
        return CGRect(
            x: Self.origin(length: size.width, from: covered.left, to: bounds.width - covered.right,
                           cursor: cursor.x, old: (old.minX, old.width), restingMargin: nil),
            y: Self.origin(length: size.height, from: covered.top, to: bounds.height - covered.bottom,
                           cursor: cursor.y, old: (old.minY, old.height),
                           restingMargin: fillsWidth ? nil : m),
            width: size.width, height: size.height)
    }

    /// One axis. `from`...`to` is the uncovered span; a picture that fits in
    /// it is centred, or `restingMargin` away from its start.
    private static func origin(length: CGFloat, from: CGFloat, to: CGFloat, cursor: CGFloat,
                               old: (origin: CGFloat, length: CGFloat), restingMargin: CGFloat?) -> CGFloat {
        let span = max(0, to - from)
        if length <= span {
            let slack = span - length
            return from + (restingMargin.map { min($0, slack) } ?? slack / 2)
        }
        let onScreen = old.origin + cursor * old.length
        let margin = span * followMargin
        let target = min(max(onScreen, from + margin), to - margin) - cursor * length
        return min(max(target, to - length), from)
    }
}

// MARK: - Trackpad surface

/// The trackpad of the iPhone mirror layout: the same gestures as trackpad
/// mode on the picture (move, tap, two-finger scroll and right-click,
/// three-finger drag) except that a pinch zooms the picture here, fed by its own `TrackpadEngine`. `content` is drawn on
/// the pad but under the touch layer, so it never receives a touch.
struct TrackpadSurface<Content: View>: View {
    let receiver: StreamReceiver
    /// Edge to edge, with no pad drawn around the picture (landscape).
    var fullScreen = false
    @ViewBuilder let content: () -> Content

    private var cornerRadius: CGFloat { fullScreen ? 0 : 18 }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(fullScreen ? Color.black : Color(white: 0.13))
            content()
            TrackpadTouchSurface(receiver: receiver)
        }
        .overlay(
            Text("Trackpad")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.white.opacity(0.22))
                .padding(10)
                .opacity(fullScreen ? 0 : 1)
                .allowsHitTesting(false),
            alignment: .bottomTrailing)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

private struct TrackpadTouchSurface: UIViewRepresentable {
    let receiver: StreamReceiver

    func makeUIView(context: Context) -> TrackpadTouchView {
        let view = TrackpadTouchView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true
        let controls = LocalControls.shared
        view.engine.receiver = receiver
        controls.receiver = receiver
        // Modifiers armed in the keys row ride on clicks.
        receiver.clickMods = { controls.takeMods() }
        // Scroll deltas travel in video pixels; the picture is not what the
        // fingers act on, so use a fixed, comfortable ratio.
        view.engine.pointsPerVideoPixel = { 0.5 }
        view.engine.onPinch = { controls.zoomPicture(by: $0) }
        return view
    }

    func updateUIView(_ uiView: TrackpadTouchView, context: Context) {
        uiView.engine.receiver = receiver
    }

    static func dismantleUIView(_ uiView: TrackpadTouchView, coordinator: ()) {
        uiView.engine.reset()
    }
}

private final class TrackpadTouchView: UIView {
    let engine = TrackpadEngine()

    private func fingers(_ touches: Set<UITouch>) -> Set<UITouch> {
        touches.filter { $0.type != .pencil }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let f = fingers(touches)
        if !f.isEmpty { engine.began(f, all: event?.allTouches ?? f) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let f = fingers(touches)
        if !f.isEmpty { engine.moved(f, event: event) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let f = fingers(touches)
        if !f.isEmpty { engine.ended(f, cancelled: false) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        let f = fingers(touches)
        if !f.isEmpty { engine.ended(f, cancelled: true) }
    }
}
