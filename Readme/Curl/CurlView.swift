import AppKit
import QuartzCore

/// Draws a page turning over bitmaps of the book, covering the web view while it does.
///
/// The turning page is a chain of `CurlPose.strips` strips hinged at their left edges, each with a
/// front and a back face showing its slice of a bitmap, as in `docs/mockups/open-book-v2.html`. The
/// view covers the book exactly and lets the page overflow it, so it should sit where that can show.
///
/// A finished `play` leaves the turned page lying flat, which keeps showing the landed spread with no
/// strips until `end` removes it, so the host can wait for the page underneath to be ready.
///
/// With one page across, `beginPage` turns the whole page about its left edge instead. Its back is
/// blank, it throws no shadow, and it fades out over the last `pageFadeShare` of the turn, as in the
/// mockup's one-page mode.
@MainActor
final class CurlView: NSView {
    private struct Strip {
        let layer: CATransformLayer
        let front: CALayer
        let back: CALayer
        let frontShade: CAGradientLayer
        let backShade: CAGradientLayer
    }

    /// A timed change, driven by the display link.
    private struct Animation {
        let duration: Double
        let step: (Double) -> Void
        let finish: () -> Void
        let completion: () -> Void
        var startTime: CFTimeInterval?
    }

    private static let perspective: CGFloat = 2400
    private static let crossfadeDuration = 0.2
    private static let flatteningShare = 0.05
    static let pageFadeShare = 0.3
    /// Display links don't tick for a window that's hidden or covered, but a turn must still end.
    private static let safetyMargin: Duration = .milliseconds(250)

    private(set) var progress = 0.0
    private(set) var direction = TurnDirection.forward

    private var strips: [Strip] = []
    private var pageLeft: CALayer?
    private var pageRight: CALayer?
    private var cast: CAGradientLayer?
    private var frontImage: CGImage?
    private var backImage: CGImage?
    private var crossfadeTop: CALayer?
    /// Holds the strips. A single page fades out by fading this.
    private var stage: CALayer?
    private(set) var isSinglePage = false
    /// The spine's shadow on the pages beneath a spread's turning page, which passes over it.
    private var spine: [CALayer] = []

    /// The colour of the spine's shadow, or nil for none, as with one page across. Set it before a
    /// turn begins. `beginPage` never draws one.
    var spineColor: CGColor?

    private var animation: Animation?
    private var link: CADisplayLink?
    private var safetyTimer: Task<Void, Never>?
    /// The frame the pose being made is for, when the display link is making it.
    private var poseTarget: Double?

    /// Measures each turn from `begin` until the page lies flat or the curl comes off.
    let frameMonitor = CurlFrameMonitor()

    var isPlaying: Bool { animation != nil }
    var isCrossfading: Bool { crossfadeTop != nil }
    var isShowing: Bool { !isHidden }

    // MARK: Exposed for tests

    var stripLayers: [CALayer] { strips.map(\.layer) }
    var stripFaces: [(front: CALayer, back: CALayer)] { strips.map { ($0.front, $0.back) } }
    var beneathLayers: (left: CALayer?, right: CALayer?) { (pageLeft, pageRight) }
    var castLayer: CALayer? { cast }
    var stageLayer: CALayer? { stage }
    var spineLayers: [CALayer] { spine }

    // MARK: Setting up

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("CurlView is created in code")
    }

    /// Clicks and keys belong to whatever's underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Shows the turn at its start: progress 0 going forward and 1 going backward, because a backward
    /// turn is a forward one played in reverse. Each image is one page, not a spread.
    ///
    /// `spread` is where the two pages lie when they're zoomed and the fold can be anywhere: the turn
    /// is hinged at its middle and cut off at the view's edges. Those pictures are of the pages as the
    /// view shows them, spine and all, so none is drawn over them.
    func begin(
        _ d: TurnDirection, front: CGImage, back: CGImage, beneathLeft: CGImage, beneathRight: CGImage,
        spread: CGRect? = nil
    ) {
        let setUpTime = CACurrentMediaTime()
        let held = heldLayer
        clear()
        keep(held)
        direction = d
        frontImage = front
        backImage = back
        let area = spread ?? bounds
        let withSpine = spread == nil
        withoutActions {
            layer?.masksToBounds = !withSpine
            let pageWidth = area.width / 2
            let page = CGRect(x: area.minX, y: area.minY, width: pageWidth, height: area.height)
            pageLeft = addImageLayer(beneathLeft, frame: page)
            pageRight = addImageLayer(beneathRight, frame: page.offsetBy(dx: pageWidth, dy: 0))
            if withSpine { addSpine() }
            cast = addCast(over: area)
            buildStrips(
                front: front, back: .image(back), area: area, pageWidth: pageWidth, hinge: pageWidth,
                withSpine: withSpine)
            isHidden = false
        }
        setProgress(d == .forward ? 0 : 1)
        frameMonitor.start(on: self, direction: d, setUpTime: setUpTime)
    }

    /// Shows a one-page turn at its start, as `begin` does. `front` is the page that turns, the one
    /// being left going forward and the one coming back going backward, and `beneath` the one under
    /// it. Its back is plain `blank`, the colour of the paper.
    func beginPage(_ d: TurnDirection, front: CGImage, beneath: CGImage, blank: CGColor) {
        let setUpTime = CACurrentMediaTime()
        let held = heldLayer
        clear()
        keep(held)
        direction = d
        isSinglePage = true
        frontImage = front
        withoutActions {
            pageLeft = addImageLayer(beneath, frame: bounds)
            // Never shown, as a page turning alone over itself casts nothing worth seeing.
            cast = addCast(over: bounds)
            buildStrips(
                front: front, back: .blank(blank), area: bounds, pageWidth: bounds.width, hinge: 0,
                withSpine: false)
            isHidden = false
        }
        setProgress(d == .forward ? 0 : 1)
        frameMonitor.start(on: self, direction: d, setUpTime: setUpTime)
    }

    /// How opaque a single turning page is at progress `t`: whole, then fading to nothing over the
    /// last `pageFadeShare` of the turn.
    static func pageOpacity(t: Double) -> Double {
        t > 1 - pageFadeShare ? max(0, (1 - t) / pageFadeShare) : 1
    }

    /// Covers the view with a still picture of it, until a turn begins over it or the curl comes off.
    func hold(_ image: CGImage) {
        clear()
        withoutActions {
            pageLeft = addImageLayer(image, frame: bounds)
            isHidden = false
        }
        heldLayer = pageLeft
    }
    /// The still picture `hold` covers the view with, until the curl comes off.
    private(set) var heldLayer: CALayer?

    /// Puts the picture `hold` covered the view with back under the turn that replaces it. The turn's
    /// pictures are new, and a zoomed turn's large: they can reach the screen a frame or two after
    /// the layers holding them, and the view beneath, already on the new page, would show through
    /// meanwhile. The page being left shows instead, as it's what the turn starts from. Outside the
    /// turn it's what the view shows too, and inside it the turn's opaque pictures cover it.
    private func keep(_ held: CALayer?) {
        guard let held else { return }
        withoutActions { layer?.insertSublayer(held, at: 0) }
        heldLayer = held
    }

    /// Fades one whole spread into another, for readers who've asked for less motion. `withSpine`
    /// is false for pictures of zoomed pages, which have their spine in them, wherever it fell.
    func crossfade(from: CGImage, to: CGImage, withSpine: Bool = true, completion: @escaping () -> Void) {
        clear()
        withoutActions {
            pageLeft = addImageLayer(to, frame: bounds)
            crossfadeTop = addImageLayer(from, frame: bounds)
            if withSpine { addSpine() }
            isHidden = false
        }
        run(
            duration: Self.crossfadeDuration,
            step: { [weak self] p in
                self?.withoutActions { self?.crossfadeTop?.opacity = Float((1 - p) * (1 - p)) }
            },
            finish: { [weak self] in
                self?.withoutActions {
                    self?.crossfadeTop?.removeFromSuperlayer()
                    self?.crossfadeTop = nil
                }
            },
            completion: completion)
    }

    private func addImageLayer(_ image: CGImage, frame: CGRect) -> CALayer {
        let picture = CALayer()
        picture.frame = frame
        picture.contents = image
        picture.contentsScale = Self.scale(of: image, width: frame.width)
        layer?.addSublayer(picture)
        return picture
    }

    /// The web view's spine shadow is under the curl, so the pages beneath carry their own.
    private func addSpine() {
        guard let spineColor else { return }
        let shadows = SpineShadow.makeLayers()
        let frames = SpineShadow.frames(in: bounds)
        shadows.left.frame = frames.left
        shadows.right.frame = frames.right
        for shadow in [shadows.left, shadows.right] {
            shadow.colors = SpineShadow.colors(spineColor)
            layer?.addSublayer(shadow)
        }
        spine = [shadows.left, shadows.right]
    }

    /// The soft shadow the turning page throws across the spread beneath it.
    private func addCast(over area: CGRect) -> CAGradientLayer {
        let shadow = CAGradientLayer()
        shadow.frame = area
        shadow.startPoint = CGPoint(x: 0, y: 0.5)
        shadow.endPoint = CGPoint(x: 1, y: 0.5)
        shadow.colors = [
            CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 0.2), CGColor(gray: 0, alpha: 0),
        ]
        shadow.locations = [0.18, 0.5, 0.82]
        shadow.opacity = 0
        layer?.addSublayer(shadow)
        return shadow
    }

    private enum Back {
        case image(CGImage)
        case blank(CGColor)
    }

    /// `hinge` is where the page is fixed in `area`: the spine for a spread, the left edge for one page.
    private func buildStrips(
        front: CGImage, back: Back, area: CGRect, pageWidth: CGFloat, hinge: CGFloat, withSpine: Bool
    ) {
        // Applied about its centre, the spine, like the mockup's perspective on the book.
        let stage = CALayer()
        stage.frame = area
        var perspective = CATransform3DIdentity
        perspective.m34 = -1 / Self.perspective
        stage.sublayerTransform = perspective
        layer?.addSublayer(stage)
        self.stage = stage

        let count = CurlPose.strips
        let stripWidth = pageWidth / CGFloat(count)
        let height = area.height
        var parent = stage
        strips = (0..<count).map { index in
            let chain = CATransformLayer()
            chain.bounds = CGRect(x: 0, y: 0, width: stripWidth, height: height)
            chain.anchorPoint = CGPoint(x: 0, y: 0.5)
            chain.position = CGPoint(x: index == 0 ? hinge : stripWidth, y: height / 2)
            parent.addSublayer(chain)
            parent = chain

            let isLast = index == count - 1
            let faceFrame = chain.bounds
            let slice = stripWidth / pageWidth

            let frontFace = makeFace(
                front, frame: faceFrame, pageWidth: pageWidth, outerEdge: isLast ? .layerRightEdge : [])
            frontFace.contentsRect = CGRect(x: CGFloat(index) * slice, y: 0, width: slice, height: 1)
            chain.addSublayer(frontFace)

            // Facing the other way, so its slice runs from the spine outward along the chain.
            let backFace: CALayer
            switch back {
            case let .image(image):
                backFace = makeFace(
                    image, frame: faceFrame, pageWidth: pageWidth, outerEdge: isLast ? .layerLeftEdge : [])
                backFace.contentsRect = CGRect(x: 1 - CGFloat(index + 1) * slice, y: 0, width: slice, height: 1)
            case let .blank(color):
                backFace = makeFace(nil, frame: faceFrame, pageWidth: pageWidth, outerEdge: isLast ? .layerLeftEdge : [])
                backFace.backgroundColor = color
            }
            backFace.transform = CATransform3DMakeRotation(.pi, 0, 1, 0)
            chain.addSublayer(backFace)

            let strip = Strip(
                layer: chain, front: frontFace, back: backFace,
                frontShade: addShade(to: frontFace, spineOnLeft: true),
                backShade: addShade(to: backFace, spineOnLeft: false))
            // A spread's pages carry the spine's shadow, as in the mockup, so a flat leaf looks just
            // like the page it covers. Both faces are hinged at the spine.
            if withSpine, hinge > 0, let spineColor {
                let near = CGFloat(index) * stripWidth
                addSpine(to: frontFace, from: near, to: near + stripWidth, color: spineColor, spineOnLeft: true)
                addSpine(to: backFace, from: near, to: near + stripWidth, color: spineColor, spineOnLeft: false)
            }
            return strip
        }
    }

    /// Faces share the bitmap, so it's uploaded once. Only the page's outside edges are smoothed.
    /// A smoothed hinge leaves a line: both neighbours partly cover the pixels there, letting a little
    /// of what's behind them through. Overlapping the strips instead, as the mockup does, shades those
    /// pixels twice or not at all, because Core Animation depth-sorts each face and shade separately.
    private func makeFace(
        _ image: CGImage?, frame: CGRect, pageWidth: CGFloat, outerEdge: CAEdgeAntialiasingMask
    ) -> CALayer {
        let face = CALayer()
        face.frame = frame
        if let image {
            face.contents = image
            face.contentsScale = Self.scale(of: image, width: pageWidth)
        }
        face.isDoubleSided = false
        face.allowsEdgeAntialiasing = true
        face.edgeAntialiasingMask = outerEdge.union([.layerTopEdge, .layerBottomEdge])
        return face
    }

    /// Starts at the spine side, so a shade can be set the same way on either face. Its edges match
    /// its face's, so the two cover exactly the same pixels.
    private func addShade(to face: CALayer, spineOnLeft: Bool) -> CAGradientLayer {
        let shade = CAGradientLayer()
        shade.frame = face.bounds
        shade.startPoint = CGPoint(x: spineOnLeft ? 0 : 1, y: 0.5)
        shade.endPoint = CGPoint(x: spineOnLeft ? 1 : 0, y: 0.5)
        shade.isDoubleSided = false
        shade.allowsEdgeAntialiasing = true
        shade.edgeAntialiasingMask = face.edgeAntialiasingMask
        face.addSublayer(shade)
        return shade
    }

    /// The part of the spine's shadow that falls on one strip's face, over its shade.
    private func addSpine(to face: CALayer, from near: CGFloat, to far: CGFloat, color: CGColor, spineOnLeft: Bool) {
        guard let stops = SpineShadow.stops(from: near, to: far) else { return }
        let shadow = CAGradientLayer()
        shadow.frame = face.bounds
        shadow.startPoint = CGPoint(x: spineOnLeft ? 0 : 1, y: 0.5)
        shadow.endPoint = CGPoint(x: spineOnLeft ? 1 : 0, y: 0.5)
        shadow.locations = stops.map { NSNumber(value: $0.location) }
        shadow.colors = stops.map { color.copy(alpha: color.alpha * $0.share) ?? color }
        shadow.isDoubleSided = false
        shadow.allowsEdgeAntialiasing = true
        shadow.edgeAntialiasingMask = face.edgeAntialiasingMask
        face.addSublayer(shadow)
    }

    /// Pixels per point of a bitmap drawn at `width` points, so it's shown at its full resolution.
    private static func scale(of image: CGImage, width: CGFloat) -> CGFloat {
        width > 0 ? CGFloat(image.width) / width : 1
    }

    // MARK: Moving

    func setProgress(_ t: Double) {
        guard let cast else { return }
        let started = CACurrentMediaTime()
        progress = t
        withoutActions {
            let angles = Self.drawnAngles(t: t)
            var previous = 0.0
            for (index, strip) in strips.enumerated() {
                let angle = angles[index]
                strip.layer.transform = CATransform3DMakeRotation((angle - previous) * .pi / 180, 0, 1, 0)
                // Darkness is that of the hinge at each end, where neighbouring strips agree. One
                // flat shade per strip would show the strips as bands on a pale page.
                let outer = angles[min(index + 1, angles.count - 1)]
                let colors = [
                    CGColor(gray: 0, alpha: CurlPose.shade(angle: (angle + (index == 0 ? angle : previous)) / 2)),
                    CGColor(gray: 0, alpha: CurlPose.shade(angle: (angle + outer) / 2)),
                ]
                strip.frontShade.colors = colors
                strip.backShade.colors = colors
                previous = angle
            }
            if isSinglePage {
                stage?.opacity = Float(Self.pageOpacity(t: t))
            } else {
                cast.opacity = Float(CurlPose.cast(t: t))
            }
        }
        frameMonitor.posed(started: started, target: poseTarget)
    }

    /// `CurlPose.angles`, except that `CurlPose` stops 0.5 degrees short of flat, which would make the
    /// page jump as a backward turn begins and a forward one ends. This closes the gap over the last
    /// `flatteningShare` of the turn.
    static func drawnAngles(t: Double) -> [Double] {
        let closing = min(1, max(0, (t - (1 - flatteningShare)) / flatteningShare)) * 0.5
        return CurlPose.angles(t: t).map { max(-180, $0 - closing) }
    }

    /// Runs from one progress to another at the curl's pace, then lays the page flat where it fell.
    func play(from: Double, to: Double, completion: @escaping () -> Void) {
        setProgress(from)
        run(
            duration: abs(to - from) * CurlPose.duration,
            step: { [weak self] p in self?.setProgress(from + (to - from) * p) },
            finish: { [weak self] in self?.layFlat(at: to) },
            completion: completion)
    }

    /// Replaces the strips with the page they became, flat like the web view's page, not 0.5 degrees
    /// off it, so there's no jump when the web view takes over.
    private func layFlat(at t: Double) {
        frameMonitor.stop()
        withoutActions {
            if isSinglePage {
                // Gone over, it's faded away and what was beneath is the page.
                if t < 1 { pageLeft?.contents = frontImage }
            } else if t >= 1 {
                pageLeft?.contents = backImage
            } else {
                pageRight?.contents = frontImage
            }
            cast?.opacity = 0
            stage?.removeFromSuperlayer()
            stage = nil
            strips = []
        }
    }

    /// Finishes whatever's playing at once, completion included.
    func snapToEnd() {
        finishAnimation()
    }

    /// Removes the curl, showing what's underneath. Any animation is dropped, unfinished.
    func end() {
        clear()
        withoutActions { isHidden = true }
    }

    private func clear() {
        frameMonitor.stop()
        stopAnimation()
        withoutActions {
            layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
            layer?.masksToBounds = false
        }
        strips = []
        heldLayer = nil
        pageLeft = nil
        pageRight = nil
        cast = nil
        crossfadeTop = nil
        stage = nil
        spine = []
        isSinglePage = false
        frontImage = nil
        backImage = nil
    }

    private func withoutActions(_ changes: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        changes()
        CATransaction.commit()
    }

    // MARK: Timing

    private func run(
        duration: Double, step: @escaping (Double) -> Void, finish: @escaping () -> Void,
        completion: @escaping () -> Void
    ) {
        stopAnimation()
        animation = Animation(duration: duration, step: step, finish: finish, completion: completion)
        let link = displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
        safetyTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration) + Self.safetyMargin)
            if !Task.isCancelled { self?.finishAnimation() }
        }
    }

    /// Timed from the first frame shown, as in the mockup, so a slow start doesn't lose any of the
    /// curl. Each frame is posed for the moment it reaches the screen.
    @objc private func tick(_ link: CADisplayLink) {
        guard let current = animation else { return }
        poseTarget = link.targetTimestamp
        defer { poseTarget = nil }
        guard let start = current.startTime else {
            animation?.startTime = link.targetTimestamp
            current.step(0)
            return
        }
        let elapsed = link.targetTimestamp - start
        if elapsed >= current.duration {
            finishAnimation()
        } else {
            current.step(elapsed / current.duration)
        }
    }

    private func finishAnimation() {
        guard let finished = animation else { return }
        stopAnimation()
        finished.finish()
        finished.completion()
    }

    private func stopAnimation() {
        animation = nil
        link?.invalidate()
        link = nil
        safetyTimer?.cancel()
        safetyTimer = nil
    }
}
