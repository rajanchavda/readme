import AppKit
import Foundation
import Testing
@testable import Readme

private final class FixtureToken {}

private func fixture(_ name: String) throws -> URL {
    let root = try #require(Bundle(for: FixtureToken.self).url(forResource: "Fixtures", withExtension: nil))
    return root.appendingPathComponent(name)
}

/// A bitmap with a colour per side, to tell which half went where.
private func spread(width: Int = 2000, height: Int = 1400, left: CGColor, right: CGColor) throws -> CGImage {
    let context = try #require(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(left)
    context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
    context.setFillColor(right)
    context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
    return try #require(context.makeImage())
}

private let red = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
private let green = CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
private let blue = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
private let yellow = CGColor(srgbRed: 1, green: 1, blue: 0, alpha: 1)

/// The colour of a bitmap's only colour, as 8-bit red, green and blue.
private func colour(of image: CGImage) -> [UInt8] {
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = CGContext(
        data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    context?.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return Array(pixel[0..<3])
}

private func relativeRotation(of layer: CALayer) -> Double {
    // A rotation about y: m11 is its cosine and m13 minus its sine.
    let transform = layer.transform
    return atan2(-Double(transform.m13), Double(transform.m11)) * 180 / .pi
}

/// The book tests use a window that's never shown, as in `SpreadCacheTests`.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct CurlViewTests {
    let window: NSWindow
    let view: BookWebView
    let cache: SpreadCache
    let curl: CurlView

    init() {
        let frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: frame)
        view = BookWebView(frame: frame)
        curl = CurlView(frame: frame)
        content.addSubview(view)
        content.addSubview(curl)
        window.contentView = content
        cache = SpreadCache(visible: view)
    }

    private func preparedCurl() throws -> CurlView {
        let half = try spread(width: 1000, left: red, right: red)
        curl.begin(.forward, front: half, back: half, beneathLeft: half, beneathRight: half)
        return curl
    }

    private func coordinator(
        reduceMotion: Bool = false, instant: Bool = false, patience: Duration = TurnCoordinator.defaultPatience
    ) -> TurnCoordinator {
        TurnCoordinator(
            book: view, cache: cache, curl: curl, reduceMotion: { reduceMotion }, isZoomed: { instant },
            patience: patience)
    }

    /// Where `count` forward turns should end up, found by walking in a second view.
    private func locationAfter(_ count: Int, from fraction: Double? = nil) async throws -> ReaderLocation {
        let otherWindow = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        otherWindow.isReleasedWhenClosed = false
        let walker = BookWebView(frame: view.frame)
        otherWindow.contentView = walker
        var location = try await walker.open(fixture("long.epub"), at: nil)
        if let fraction { location = try #require(await walker.go(toFraction: fraction)) }
        for _ in 0..<count { location = try #require(await walker.next()) }
        return location
    }

    /// Opens the long book on screen, as in the app, with the buffer full.
    private func openWithFullBuffer(at fraction: Double? = nil) async throws -> ReaderLocation {
        window.orderFrontRegardless()
        var location = try await view.open(fixture("long.epub"), at: nil)
        if let fraction { location = try #require(await view.go(toFraction: fraction)) }
        await cache.refresh(around: location)
        await cache.neighboursReady()
        return location
    }

    private func waitUntilDone(_ turns: TurnCoordinator) async throws {
        while turns.isTurning { try await Task.sleep(for: .milliseconds(10)) }
    }

    // MARK: Required by the plan

    @Test func oneLayerPerStrip() throws {
        _ = try preparedCurl()
        #expect(curl.stripLayers.count == 28)
        // Each hangs from the one before, so the page bends as a chain.
        for (earlier, later) in zip(curl.stripLayers, curl.stripLayers.dropFirst()) {
            #expect(later.superlayer === earlier)
        }
        #expect(curl.stripLayers.allSatisfy { $0 is CATransformLayer })
    }

    @Test func poseMatchesGeometry() throws {
        _ = try preparedCurl()
        curl.setProgress(0.25)
        let angles = CurlPose.angles(t: 0.25)
        var previous = 0.0
        for (strip, angle) in zip(curl.stripLayers, angles) {
            #expect(abs(relativeRotation(of: strip) - (angle - previous)) < 0.01)
            previous = angle
        }
    }

    // MARK: Faces

    @Test func stripsAreHingedOnTheirLeftEdges() throws {
        _ = try preparedCurl()
        let width = 500.0 / 28
        for (index, strip) in curl.stripLayers.enumerated() {
            #expect(strip.anchorPoint == CGPoint(x: 0, y: 0.5))
            #expect(abs(strip.position.x - (index == 0 ? 500 : width)) < 0.001)
        }
    }

    /// Zoomed, the fold can be anywhere in the view, and the spread run off it: the turn is hinged
    /// there, laid over the part of the view the spread covers, and cut off at the view's edges.
    @Test func aSpreadCanBeHingedWhereverItsFoldFalls() throws {
        let half = try spread(width: 1200, left: red, right: red)
        let area = CGRect(x: -200, y: 50, width: 1200, height: 600)
        curl.begin(.forward, front: half, back: half, beneathLeft: half, beneathRight: half, spread: area)
        #expect(curl.beneathLayers.left?.frame == CGRect(x: -200, y: 50, width: 600, height: 600))
        #expect(curl.beneathLayers.right?.frame == CGRect(x: 400, y: 50, width: 600, height: 600))
        #expect(curl.stageLayer?.frame == area)
        #expect(abs((curl.stripLayers.first?.position.x ?? 0) - 600) < 0.001)
        #expect(curl.castLayer?.frame == area)
        #expect(curl.layer?.masksToBounds == true)
        // The pictures have the fold's shadow in them already.
        #expect(curl.spineLayers.isEmpty)
        curl.end()
        #expect(curl.layer?.masksToBounds == false)
    }

    /// A zoomed turn's pictures are new and large, and can reach the screen a frame or two after the
    /// still picture covering the view is let go. That picture stays under them until the curl comes
    /// off, so what shows meanwhile is the page being left, never the new one beneath the curl.
    @Test(arguments: [true, false])
    func aHeldPictureStaysUnderTheTurnThatReplacesIt(asSpread: Bool) throws {
        let still = try spread(width: 1200, left: red, right: red)
        curl.hold(still)
        let held = try #require(curl.heldLayer)
        let half = try spread(width: 1200, left: red, right: red)
        if asSpread {
            curl.begin(.forward, front: half, back: half, beneathLeft: half, beneathRight: half,
                spread: CGRect(x: -200, y: 50, width: 1200, height: 600))
        } else {
            curl.beginPage(.forward, front: half, beneath: half, blank: CGColor(gray: 1, alpha: 1))
        }
        #expect(curl.heldLayer === held)
        #expect(held.superlayer === curl.layer)
        #expect(curl.layer?.sublayers?.first === held)
        #expect(held.frame == curl.bounds)
        curl.end()
        #expect(curl.heldLayer == nil)
        #expect(held.superlayer == nil)
    }

    /// Together the faces show the whole bitmap in order. The back runs the other way along the chain.
    @Test func facesCoverTheirBitmapsInOrder() throws {
        _ = try preparedCurl()
        let slice = 1.0 / 28
        for (index, (front, back)) in curl.stripFaces.enumerated() {
            #expect(abs(front.contentsRect.minX - Double(index) * slice) < 0.0001)
            #expect(abs(front.contentsRect.width - slice) < 0.0001)
            #expect(abs(back.contentsRect.maxX - (1 - Double(index) * slice)) < 0.0001)
            #expect(abs(back.contentsRect.width - slice) < 0.0001)
            #expect(!front.isDoubleSided && !back.isDoubleSided)
        }
    }

    /// Smoothing a hinge leaves a visible line down the page there.
    @Test func onlyThePagesOutsideEdgesAreSmoothed() throws {
        _ = try preparedCurl()
        let sides: CAEdgeAntialiasingMask = [.layerLeftEdge, .layerRightEdge]
        for (index, (front, back)) in curl.stripFaces.enumerated() {
            let isLast = index == curl.stripFaces.count - 1
            let frontShade = try #require(front.sublayers?.first)
            let backShade = try #require(back.sublayers?.first)
            for layer in [front, back, frontShade, backShade] {
                #expect(layer.allowsEdgeAntialiasing)
            }
            #expect(front.edgeAntialiasingMask.intersection(sides) == (isLast ? .layerRightEdge : []))
            #expect(back.edgeAntialiasingMask.intersection(sides) == (isLast ? .layerLeftEdge : []))
            #expect(frontShade.edgeAntialiasingMask == front.edgeAntialiasingMask)
            #expect(backShade.edgeAntialiasingMask == back.edgeAntialiasingMask)
        }
    }

    @Test func facesShowTheRightBitmaps() throws {
        let front = try spread(width: 1000, left: red, right: red)
        let back = try spread(width: 1000, left: blue, right: blue)
        curl.begin(.forward, front: front, back: back, beneathLeft: front, beneathRight: back)
        for faces in curl.stripFaces {
            #expect((faces.front.contents as! CGImage) === front)
            #expect((faces.back.contents as! CGImage) === back)
        }
    }

    @Test func facesDrawAtTheBitmapsScale() throws {
        // 1000 by 1400 pixels on a 500 by 700 point page.
        let half = try spread(width: 1000, height: 1400, left: red, right: red)
        curl.begin(.forward, front: half, back: half, beneathLeft: half, beneathRight: half)
        for faces in curl.stripFaces {
            #expect(faces.front.contentsScale == 2)
            #expect(faces.back.contentsScale == 2)
        }
        #expect(curl.beneathLayers.left?.contentsScale == 2)
        #expect(curl.beneathLayers.right?.contentsScale == 2)
    }

    /// Darkness at a face's spine-side and outer ends.
    private func shadeEnds(_ face: CALayer) throws -> (spine: CGFloat, outer: CGFloat) {
        let shade = try #require(face.sublayers?.first as? CAGradientLayer)
        let colors = try #require(shade.colors as? [CGColor])
        return (colors[0].alpha, colors[1].alpha)
    }

    @Test func shadeAndCastFollowTheProgress() throws {
        _ = try preparedCurl()
        curl.setProgress(0.5)
        for (front, back) in curl.stripFaces {
            #expect(abs(try shadeEnds(front).spine - 0.16) < 0.001)
            #expect(abs(try shadeEnds(front).outer - 0.16) < 0.001)
            #expect(abs(try shadeEnds(back).spine - 0.16) < 0.001)
            #expect(abs(try shadeEnds(back).outer - 0.16) < 0.001)
        }
        #expect(abs(Double(try #require(curl.castLayer).opacity) - 1) < 0.001)
        curl.setProgress(0.25)
        #expect(abs(Double(try #require(curl.castLayer).opacity) - CurlPose.cast(t: 0.25)) < 0.001)
    }

    /// Neighbours must agree at their hinge, or the strips show as bands.
    @Test func shadeIsContinuousAcrossHinges() throws {
        _ = try preparedCurl()
        curl.setProgress(0.25)
        let angles = CurlPose.angles(t: 0.25)
        for (index, (earlier, later)) in zip(curl.stripFaces, curl.stripFaces.dropFirst()).enumerated() {
            let hinge = CurlPose.shade(angle: (angles[index] + angles[index + 1]) / 2)
            #expect(abs(try shadeEnds(earlier.front).outer - hinge) < 0.0001)
            #expect(abs(try shadeEnds(later.front).spine - hinge) < 0.0001)
            #expect(abs(try shadeEnds(earlier.back).outer - hinge) < 0.0001)
            #expect(abs(try shadeEnds(later.back).spine - hinge) < 0.0001)
        }
        // And the shade does vary along the page at this point in the turn.
        let ends = (try shadeEnds(try #require(curl.stripFaces.first).front).spine,
                    try shadeEnds(try #require(curl.stripFaces.last).front).outer)
        #expect(abs(ends.0 - ends.1) > 0.05)
    }

    /// `CurlPose` stops 0.5 degrees short of flat, which would be a jump at the very start of a
    /// backward turn.
    @Test func aTurnBackwardStartsExactlyFlat() throws {
        #expect(CurlView.drawnAngles(t: 1).allSatisfy { $0 == -180 })
        let half = try spread(width: 1000, left: red, right: red)
        curl.begin(.backward, front: half, back: half, beneathLeft: half, beneathRight: half)
        #expect(curl.progress == 1)
        #expect(abs(abs(relativeRotation(of: try #require(curl.stripLayers.first))) - 180) < 0.001)
        for strip in curl.stripLayers.dropFirst() {
            #expect(abs(relativeRotation(of: strip)) < 0.001)
        }
    }

    /// Away from the very end, the page follows the approved geometry exactly, and getting flat
    /// is gradual.
    @Test func flatteningOnlyTouchesTheEnd() {
        for t in [0, 0.25, 0.5, 0.75, 0.94] {
            #expect(CurlView.drawnAngles(t: t) == CurlPose.angles(t: t))
        }
        let steps = stride(from: 0.95, through: 1, by: 0.01).map { CurlView.drawnAngles(t: $0)[0] }
        for (earlier, later) in zip(steps, steps.dropFirst()) {
            #expect(abs(later - earlier) < 0.2)
        }
    }

    @Test func clicksOnlyTurnPagesOnTheBooksEdges() {
        let desk = DeskView(
            frame: NSRect(x: 0, y: 0, width: 1048, height: 620),
            bookFrame: NSRect(x: 34, y: 34, width: 980, height: 552))
        #expect(desk.turn(at: NSPoint(x: 40, y: 300)) == .backward)
        #expect(desk.turn(at: NSPoint(x: 1000, y: 300)) == .forward)
        #expect(desk.turn(at: NSPoint(x: 524, y: 300)) == nil)
        // The bare desk, on all sides.
        #expect(desk.turn(at: NSPoint(x: 10, y: 300)) == nil)
        #expect(desk.turn(at: NSPoint(x: 1040, y: 300)) == nil)
        #expect(desk.turn(at: NSPoint(x: 40, y: 10)) == nil)
        #expect(desk.turn(at: NSPoint(x: 1000, y: 610)) == nil)
    }

    @Test func perspectiveMatchesTheMockup() throws {
        _ = try preparedCurl()
        let stage = try #require(curl.stripLayers.first?.superlayer)
        #expect(abs(Double(stage.sublayerTransform.m34) + 1.0 / 2400) < 1e-9)
    }

    // MARK: Playing

    @Test func aFinishedPlayLandsFlatOnTheBackPage() async throws {
        let front = try spread(width: 1000, left: red, right: red)
        let back = try spread(width: 1000, left: blue, right: blue)
        let left = try spread(width: 1000, left: green, right: green)
        let right = try spread(width: 1000, left: yellow, right: yellow)
        curl.begin(.forward, front: front, back: back, beneathLeft: left, beneathRight: right)

        var finished = false
        curl.play(from: 0, to: 1) { finished = true }
        #expect(curl.isPlaying)
        #expect(!finished)
        curl.snapToEnd()
        #expect(finished)
        #expect(!curl.isPlaying)
        #expect(curl.stripLayers.isEmpty)
        // The turned page now lies flat, in place of what it landed on.
        #expect((curl.beneathLayers.left?.contents as! CGImage) === back)
        #expect((curl.beneathLayers.right?.contents as! CGImage) === right)
        #expect(curl.isShowing)

        curl.end()
        #expect(!curl.isShowing)
    }

    @Test func aPlayBackLandsFlatOnTheFrontPage() throws {
        let front = try spread(width: 1000, left: red, right: red)
        let back = try spread(width: 1000, left: blue, right: blue)
        let left = try spread(width: 1000, left: green, right: green)
        let right = try spread(width: 1000, left: yellow, right: yellow)
        curl.begin(.backward, front: front, back: back, beneathLeft: left, beneathRight: right)

        var finished = false
        curl.play(from: 1, to: 0) { finished = true }
        curl.snapToEnd()
        #expect(finished)
        #expect((curl.beneathLayers.left?.contents as! CGImage) === left)
        #expect((curl.beneathLayers.right?.contents as! CGImage) === front)
    }

    /// A window that's hidden or covered gets no display-link ticks, but the turn must still end.
    @Test func playFinishesWithoutADisplay() async throws {
        _ = try preparedCurl()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            curl.play(from: 0, to: 1) { continuation.resume() }
        }
        #expect(!curl.isPlaying)
    }

    // MARK: Spine

    /// While a turn covers the book, the spine's shadow lies on the pages beneath, under the leaf.
    @Test func theSpineShadowLiesBetweenThePagesBeneathAndTheLeaf() throws {
        curl.spineColor = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.3)
        _ = try preparedCurl()
        let layers = try #require(curl.layer?.sublayers)
        let shadows = curl.spineLayers
        #expect(shadows.count == 2)
        let stage = try #require(curl.stageLayer.flatMap { layers.firstIndex(of: $0) })
        let right = try #require(curl.beneathLayers.right.flatMap { layers.firstIndex(of: $0) })
        for shadow in shadows {
            let index = try #require(layers.firstIndex(of: shadow))
            #expect(index > right)
            #expect(index < stage)
        }
        // Meeting at the spine.
        #expect(shadows.map(\.frame.maxX).contains(500))
        #expect(shadows.map(\.frame.minX).contains(500))
    }

    /// A gradient layer's alpha at `u` (0...1 across its width), reading its colours and stops.
    private func alpha(of gradient: CAGradientLayer, at u: Double) throws -> Double {
        let colors = try #require(gradient.colors as? [CGColor]).map { Double($0.alpha) }
        let locations = (gradient.locations?.map(\.doubleValue))
            ?? colors.indices.map { Double($0) / Double(max(1, colors.count - 1)) }
        // Along the gradient's own direction, which runs left or right.
        let t = gradient.startPoint.x <= gradient.endPoint.x ? u : 1 - u
        if t <= locations[0] { return colors[0] }
        for i in 1..<locations.count where t <= locations[i] {
            let span = locations[i] - locations[i - 1]
            let f = span > 0 ? (t - locations[i - 1]) / span : 1
            return colors[i - 1] + (colors[i] - colors[i - 1]) * f
        }
        return colors[colors.count - 1]
    }

    /// The spine's shadow on the book, `distance` points from the spine, as the window draws it.
    private func bookSpineAlpha(atDistance distance: Double, color: CGColor) throws -> Double {
        let (_, right) = SpineShadow.makeLayers()
        right.colors = SpineShadow.colors(color)
        guard distance < Double(SpineShadow.reach) else { return 0 }
        return try alpha(of: right, at: distance / Double(SpineShadow.reach))
    }

    /// A flat leaf must look just like the page it covers, or the spine's shadow pops as a turn starts
    /// and ends. Its faces carry the same shadow on their spine side.
    @Test func aFlatLeafCarriesTheSpinesShadow() throws {
        let color = CGColor(srgbRed: 70 / 255, green: 50 / 255, blue: 25 / 255, alpha: 0.32)
        curl.spineColor = color
        _ = try preparedCurl()
        let stripWidth = 500.0 / 28
        var checked = 0
        for (index, faces) in curl.stripFaces.enumerated() {
            for u in stride(from: 0.0, through: 1.0, by: 0.25) {
                // The front runs out from the spine along the chain, and the back runs back towards it.
                let frontDistance = (Double(index) + u) * stripWidth
                let backDistance = (Double(index) + 1 - u) * stripWidth
                let front = try bookSpineAlpha(atDistance: frontDistance, color: color)
                let back = try bookSpineAlpha(atDistance: backDistance, color: color)
                let frontSpine = faces.front.sublayers?.compactMap { $0 as? CAGradientLayer }.dropFirst().first
                let backSpine = faces.back.sublayers?.compactMap { $0 as? CAGradientLayer }.dropFirst().first
                if front > 0 || back > 0 { checked += 1 }
                #expect(abs((try frontSpine.map { try alpha(of: $0, at: u) } ?? 0) - front) < 0.002)
                #expect(abs((try backSpine.map { try alpha(of: $0, at: u) } ?? 0) - back) < 0.002)
            }
        }
        #expect(checked > 0)
        // Flat at both ends, so the leaf adds no shade of its own there.
        for t in [0.0, 1.0] {
            curl.setProgress(t)
            for (front, _) in curl.stripFaces {
                #expect(try shadeEnds(front).spine < 0.0001)
            }
        }
    }

    /// Without a spine colour, as with one page, the faces have only their shade.
    @Test func aLeafWithoutASpineHasOnlyItsShade() throws {
        curl.spineColor = nil
        _ = try preparedCurl()
        for (front, back) in curl.stripFaces {
            #expect(front.sublayers?.count == 1)
            #expect(back.sublayers?.count == 1)
        }
    }

    @Test func aSinglePageHasNoSpine() throws {
        curl.spineColor = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.3)
        let page = try spread(width: 2000, left: red, right: red)
        curl.beginPage(.forward, front: page, beneath: page, blank: blue)
        #expect(curl.spineLayers.isEmpty)
    }

    // MARK: One page across

    @Test func aSinglePageIsHingedAtItsLeftEdge() throws {
        let page = try spread(width: 2000, left: red, right: red)
        curl.beginPage(.forward, front: page, beneath: page, blank: blue)
        #expect(curl.isSinglePage)
        #expect(curl.stripLayers.count == 28)
        let width = 1000.0 / 28
        for (index, strip) in curl.stripLayers.enumerated() {
            #expect(abs(strip.position.x - (index == 0 ? 0 : width)) < 0.001)
            #expect(abs(strip.bounds.width - width) < 0.001)
        }
        // The whole page, at the bitmap's scale, with nothing beside it.
        #expect(curl.beneathLayers.left?.frame == curl.bounds)
        #expect(curl.beneathLayers.right == nil)
        #expect(curl.stripFaces.allSatisfy { $0.front.contentsScale == 2 })
    }

    @Test func aSinglePagesBackIsBlank() throws {
        let page = try spread(width: 2000, left: red, right: red)
        curl.beginPage(.forward, front: page, beneath: page, blank: blue)
        for (front, back) in curl.stripFaces {
            #expect((front.contents as! CGImage) === page)
            #expect(back.contents == nil)
            #expect(back.backgroundColor == blue)
        }
    }

    @Test func aSinglePageFadesOverTheLastThirtyPercentAndCastsNothing() throws {
        #expect(CurlView.pageOpacity(t: 0) == 1)
        #expect(CurlView.pageOpacity(t: 0.7) == 1)
        #expect(abs(CurlView.pageOpacity(t: 0.85) - 0.5) < 0.0001)
        #expect(CurlView.pageOpacity(t: 1) == 0)

        let page = try spread(width: 2000, left: red, right: red)
        curl.beginPage(.forward, front: page, beneath: page, blank: blue)
        curl.setProgress(0.5)
        #expect(try #require(curl.stageLayer).opacity == 1)
        #expect(try #require(curl.castLayer).opacity == 0)
        curl.setProgress(0.85)
        #expect(abs(Double(try #require(curl.stageLayer).opacity) - 0.5) < 0.0001)
        // The curl keeps the angles of a spread's page.
        let angles = CurlView.drawnAngles(t: 0.85)
        #expect(abs(relativeRotation(of: try #require(curl.stripLayers.first)) - angles[0]) < 0.01)
    }

    /// A spread after a single page has the spread's curl, shadow and all.
    @Test func aSpreadAfterASinglePageIsUnchanged() throws {
        let page = try spread(width: 2000, left: red, right: red)
        curl.beginPage(.forward, front: page, beneath: page, blank: blue)
        _ = try preparedCurl()
        #expect(!curl.isSinglePage)
        #expect(abs(try #require(curl.stripLayers.first).position.x - 500) < 0.001)
        curl.setProgress(0.5)
        #expect(abs(Double(try #require(curl.castLayer).opacity) - 1) < 0.001)
        #expect(try #require(curl.stageLayer).opacity == 1)
    }

    @Test func aSinglePageLandsOnTheRightPage() throws {
        let leaving = try spread(width: 2000, left: red, right: red)
        let next = try spread(width: 2000, left: green, right: green)
        curl.beginPage(.forward, front: leaving, beneath: next, blank: blue)
        curl.play(from: 0, to: 1) {}
        curl.snapToEnd()
        #expect(curl.stripLayers.isEmpty)
        #expect((curl.beneathLayers.left?.contents as! CGImage) === next)

        // Going back, the page coming back turns over the one being left, and lies on it.
        let previous = try spread(width: 2000, left: yellow, right: yellow)
        curl.beginPage(.backward, front: previous, beneath: next, blank: blue)
        #expect(try #require(curl.stageLayer).opacity == 0)
        curl.play(from: 1, to: 0) {}
        curl.snapToEnd()
        #expect((curl.beneathLayers.left?.contents as! CGImage) === previous)
    }

    @Test func singlePagePiecesTakeWholeImages() throws {
        let current = try spread(left: red, right: red)
        let target = try spread(left: green, right: green)
        guard case let .page(front, beneath) = try #require(
            CurlPieces(.forward, current: current, target: target, isSinglePage: true))
        else { Issue.record("Expected a single page"); return }
        #expect(front === current && beneath === target)
        guard case let .page(backFront, backBeneath) = try #require(
            CurlPieces(.backward, current: current, target: target, isSinglePage: true))
        else { Issue.record("Expected a single page"); return }
        #expect(backFront === target && backBeneath === current)
        guard case .spread = try #require(CurlPieces(.forward, current: current, target: target, isSinglePage: false))
        else { Issue.record("Expected a spread"); return }
    }

    // MARK: Cropping

    @Test func forwardImagesComeFromTheRightHalves() throws {
        let current = try spread(left: red, right: green)
        let next = try spread(left: blue, right: yellow)
        let pieces = try #require(TurnImages(.forward, current: current, target: next))
        #expect(colour(of: pieces.front) == [0, 255, 0])
        #expect(colour(of: pieces.back) == [0, 0, 255])
        #expect(colour(of: pieces.beneathLeft) == [255, 0, 0])
        #expect(colour(of: pieces.beneathRight) == [255, 255, 0])
    }

    @Test func backwardImagesAreTheReverse() throws {
        let current = try spread(left: red, right: green)
        let previous = try spread(left: blue, right: yellow)
        let pieces = try #require(TurnImages(.backward, current: current, target: previous))
        #expect(colour(of: pieces.front) == [255, 255, 0])
        #expect(colour(of: pieces.back) == [255, 0, 0])
        #expect(colour(of: pieces.beneathLeft) == [0, 0, 255])
        #expect(colour(of: pieces.beneathRight) == [0, 255, 0])
    }

    @Test func halvesCoverAnOddWidth() throws {
        let image = try spread(width: 1001, left: red, right: green)
        let pieces = try #require(TurnImages(.forward, current: image, target: image))
        #expect(pieces.beneathLeft.width + pieces.front.width == 1001)
    }

    // MARK: Turning: required by the plan

    @Test func noTurnPastEnds() async throws {
        let start = try await view.open(fixture("no-cover.epub"), at: nil)
        await cache.refresh(around: start)
        let turns = coordinator()
        turns.turn(.backward)
        #expect(!turns.isTurning)
        #expect(curl.stripLayers.isEmpty)
        try await Task.sleep(for: .milliseconds(100))
        #expect(view.currentLocation?.cfi == start.cfi)

        let end = try #require(await view.go(toFraction: 1))
        #expect(end.isAtEnd)
        await cache.refresh(around: end)
        turns.turn(.forward)
        #expect(!turns.isTurning)
        #expect(curl.stripLayers.isEmpty)
        try await Task.sleep(for: .milliseconds(100))
        #expect(view.currentLocation?.cfi == end.cfi)
    }

    @Test func reduceMotionCrossfades() async throws {
        let start = try await view.open(fixture("long.epub"), at: nil)
        await cache.refresh(around: start)
        let turns = coordinator(reduceMotion: true)
        turns.turn(.forward)
        #expect(turns.isTurning)
        #expect(curl.isCrossfading)
        #expect(curl.stripLayers.isEmpty)
        try await waitUntilDone(turns)
        #expect(view.currentLocation?.cfi != start.cfi)
        #expect(!curl.isShowing)
    }

    /// Waits for the curl to start playing, or gives up after two seconds.
    private func curlPlays() async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(2)
        while !curl.isPlaying && !curl.isCrossfading {
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    /// A zoomed page's neighbours aren't in the cache's pictures, which are of whole pages at fit. A
    /// press turns it as one sheet across the view, from a picture of the view before the move and
    /// one after, whatever the columns: the spine may well be out of view.
    @Test func aZoomedTurnCurlsOneSheetFromTheViewAsShown() async throws {
        let start = try await view.open(fixture("long.epub"), at: nil)
        await cache.refresh(around: start)
        let turns = coordinator(instant: true)
        turns.turn(.forward)
        #expect(turns.isTurning)
        #expect(try await curlPlays())
        #expect(curl.isSinglePage)
        #expect(curl.stripLayers.count == CurlPose.strips)
        try await waitUntilDone(turns)
        #expect(view.currentLocation?.cfi != start.cfi)
        #expect(!curl.isShowing)
    }

    /// With the fold of a zoomed spread on show, a press turns the page over it, as at fit, rather
    /// than the whole view as one sheet.
    @Test(arguments: [TurnDirection.forward, .backward])
    func aZoomedSpreadTurnsItsPageOverTheFold(direction: TurnDirection) async throws {
        await view.applyStyles(css: "", columns: 2, theme: .paper)
        _ = try await view.open(fixture("pdf-book.pdf"), at: nil)
        _ = await view.next()
        if direction == .backward { _ = await view.next() }
        _ = try await view.call("await readmeBridge.setZoom('fit-width'); return true", as: Bool.self)
        let start = view.currentLocation?.cfi
        let turns = coordinator(instant: true)
        turns.turn(direction)
        #expect(try await curlPlays())
        #expect(!curl.isSinglePage)
        #expect(curl.stripLayers.count == CurlPose.strips)
        let stage = try #require(curl.stageLayer?.frame)
        #expect(abs(stage.midX - curl.bounds.width / 2) < 2)
        try await waitUntilDone(turns)
        #expect(view.currentLocation?.cfi != start)
        #expect(!curl.isShowing)
    }

    /// Panned across the pages, the fold is wherever the reader left it, and a new spread starts at its
    /// top left, with its fold somewhere else: the page still turns over the fold the reader sees.
    @Test func aPannedSpreadTurnsItsPageOverTheFoldWhereItIs() async throws {
        await view.applyStyles(css: "", columns: 2, theme: .paper)
        _ = try await view.open(fixture("pdf-book.pdf"), at: nil)
        _ = await view.next()
        let fold = try await view.call("""
            await readmeBridge.setZoom(2)
            const fxl = document.querySelector('foliate-view').renderer
            fxl.scrollLeft = 600
            fxl.scrollTop = 200
            await new Promise(resolve => setTimeout(resolve, 50))
            return readmeBridge.spreadOnShow().fold
            """, as: Double.self)
        let seen = try #require(fold)
        #expect(seen > 100 && seen < 900)
        let start = try #require(try await view.spreadOnShow())
        let turns = coordinator(instant: true)
        turns.turn(.forward)
        #expect(try await curlPlays())
        #expect(!curl.isSinglePage)
        let stage = try #require(curl.stageLayer?.frame)
        #expect(abs(stage.midX - seen) < 2)
        try await waitUntilDone(turns)
        #expect(!curl.isShowing)
        // Nothing jumps as the curl comes off: the new spread lies where the old one did, so the
        // pictures the page turned over are what the view shows.
        let landed = try #require(try await view.spreadOnShow())
        #expect(abs(landed.fold - seen) < 1)
        #expect(abs(landed.y - start.y) < 1 && abs(landed.height - start.height) < 1)
        #expect(Self.turnAreasMatch(start, landed))
    }

    private static func turnAreasMatch(_ a: BookWebView.SpreadOnShow, _ b: BookWebView.SpreadOnShow) -> Bool {
        guard let areas = TurnCoordinator.turnAreas(a, b, scale: 2) else { return false }
        return abs(areas.current.minX - areas.target.minX) < 1 && abs(areas.current.minY - areas.target.minY) < 1
    }

    /// The turn's pictures are cut from the view's own and laid back over it. Cut between pixels, the
    /// page would be redrawn blurred and shifted, and shimmer as the turn starts and ends.
    @Test(arguments: [1.0, 2.0])
    func aZoomedTurnIsCutOnWholePixels(scale: Double) throws {
        let before = BookWebView.SpreadOnShow(fold: 499.3, x: 0, y: 10.25, width: 1000, height: 689.75)
        let after = BookWebView.SpreadOnShow(fold: 499.3, x: 0.4, y: 10.25, width: 999.6, height: 689.75)
        let areas = try #require(TurnCoordinator.turnAreas(before, after, scale: scale))
        for area in [areas.current, areas.target] {
            for edge in [area.minX, area.minY, area.width, area.height] {
                #expect(abs(edge * scale - (edge * scale).rounded()) < 0.0001)
            }
            // Still covers the pages, and is hinged at the fold, to the pixel.
            #expect(area.minX <= 0 && area.maxX >= 1000)
            #expect(area.minY <= 10.25 && area.maxY >= 700)
            #expect(abs(area.midX - 499.3) <= 0.5 / scale)
        }
    }

    /// Cut on whole pixels, the pictures are the view's own pixels, not a redrawing of them.
    @Test func aCutIsTheViewsOwnPixels() throws {
        let width = 40, height = 20
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue))
        // A column of a different grey every pixel, which any resampling would blend.
        for x in 0..<width {
            context.setFillColor(CGColor(gray: CGFloat(x * 6) / 255, alpha: 1))
            context.fill(CGRect(x: x, y: 0, width: 1, height: height))
        }
        let picture = try #require(context.makeImage())
        let area = CGRect(x: 5, y: 2, width: 30, height: 10)
        let cut = try #require(TurnCoordinator.cut(
            picture, to: area, viewSize: CGSize(width: 20, height: 10), paper: CGColor(gray: 1, alpha: 1)))
        #expect(cut.width == 60 && cut.height == 20)
        let data = try #require(cut.dataProvider?.data as Data?)
        let source = try #require(picture.dataProvider?.data as Data?)
        // The cut's first column is the picture's tenth: 5 points in, at 2 pixels a point. Its second
        // row is the picture's sixth: 2 points down.
        func cutGrey(_ x: Int) -> UInt8 { data[2 * cut.bytesPerRow + x * 4 + 1] }
        func pictureGrey(_ x: Int) -> UInt8 { source[6 * picture.bytesPerRow + x * 4 + 1] }
        #expect(pictureGrey(10) != pictureGrey(11))
        for x in 0..<30 { #expect(cutGrey(x) == pictureGrey(x + 10)) }
        // Past the picture's right edge is paper.
        #expect(cutGrey(30) == 255)
    }

    @Test func aZoomedTurnBackCurlsToo() async throws {
        _ = try await view.open(fixture("long.epub"), at: nil)
        let second = try #require(await view.next())
        let turns = coordinator(instant: true)
        turns.turn(.backward)
        #expect(try await curlPlays())
        #expect(curl.isSinglePage)
        try await waitUntilDone(turns)
        #expect(view.currentLocation?.cfi != second.cfi)
        #expect(view.currentLocation?.isAtStart == true)
    }

    @Test func aZoomedTurnWithLessMotionCrossfades() async throws {
        let start = try await view.open(fixture("long.epub"), at: nil)
        let turns = coordinator(reduceMotion: true, instant: true)
        turns.turn(.forward)
        #expect(try await curlPlays())
        #expect(curl.isCrossfading)
        #expect(curl.stripLayers.isEmpty)
        try await waitUntilDone(turns)
        #expect(view.currentLocation?.cfi != start.cfi)
        #expect(!curl.isShowing)
    }

    /// With no pictures in the cache, a zoomed turn doesn't wait out its patience for them.
    @Test func aZoomedTurnDoesNotWaitForPictures() async throws {
        let start = try await view.open(fixture("long.epub"), at: nil)
        let turns = coordinator(instant: true, patience: .seconds(3))
        let pressed = ContinuousClock.now
        turns.turn(.forward)
        try await waitUntilDone(turns)
        #expect(view.currentLocation?.cfi != start.cfi)
        #expect(ContinuousClock.now - pressed < .milliseconds(1500))
    }

    /// Every press counts: one overtaking a zoomed turn ends its curl and moves on from where it lands.
    @Test func zoomedPressesInQuickSuccessionEachTurn() async throws {
        _ = try await view.open(fixture("long.epub"), at: nil)
        let expected = try await locationAfter(3)
        let turns = coordinator(instant: true)
        turns.turn(.forward)
        turns.turn(.forward)
        try await Task.sleep(for: .milliseconds(30))
        turns.turn(.forward)
        try await waitUntilDone(turns)
        #expect(view.currentLocation?.cfi == expected.cfi)
        #expect(!curl.isShowing)
    }

    /// The end of the book has nothing to turn to, and shows nothing.
    @Test func aZoomedTurnPastTheEndDoesNothing() async throws {
        let start = try await view.open(fixture("long.epub"), at: nil)
        let turns = coordinator(instant: true)
        turns.turn(.backward)
        #expect(!turns.isTurning)
        #expect(!curl.isShowing)
        #expect(view.currentLocation?.cfi == start.cfi)
    }

    // MARK: Turning

    @Test func aTurnCurlsThenLands() async throws {
        let start = try await view.open(fixture("long.epub"), at: nil)
        await cache.refresh(around: start)
        let turns = coordinator()
        turns.turn(.forward)
        #expect(turns.isTurning)
        #expect(curl.isPlaying)
        #expect(curl.stripLayers.count == CurlPose.strips)
        try await waitUntilDone(turns)
        #expect(view.currentLocation?.cfi != start.cfi)
        #expect(!curl.isShowing)
    }

    @Test func aBookOnePageAcrossTurnsOnePage() async throws {
        await view.applyStyles(css: "", columns: 1)
        let start = try await view.open(fixture("long.epub"), at: nil)
        await cache.refresh(around: start)
        let promised = try #require(cache.image(for: .next))
        let turns = coordinator()
        turns.turn(.forward)
        #expect(curl.isPlaying)
        #expect(curl.isSinglePage)
        #expect((curl.beneathLayers.left?.contents as! CGImage) === promised)
        try await waitUntilDone(turns)
        #expect(view.currentLocation?.cfi != start.cfi)
        #expect(!curl.isShowing)
    }

    /// The curl must cover the web view until that shows the page the curl landed on.
    @Test func theCurlStaysUntilTheLandedPageIsShowing() async throws {
        let start = try await view.open(fixture("long.epub"), at: nil)
        await cache.refresh(around: start)
        let promised = try #require(cache.image(for: .next))
        let turns = coordinator()
        turns.turn(.forward)
        curl.snapToEnd()
        while curl.isShowing {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(view.currentLocation?.cfi != start.cfi)
        let shown = try await snapshot()
        #expect(ImageDiff.fractionDifferent(shown, promised) < SpreadCacheTests.landingTolerance)
    }

    @Test func aKeypressDuringATurnSnapsItAndGoesOn() async throws {
        let start = try await view.open(fixture("long.epub"), at: nil)
        await cache.refresh(around: start)
        let turns = coordinator()
        turns.turn(.forward)
        #expect(curl.isPlaying)
        try await Task.sleep(for: .milliseconds(100))

        // Back is ready at once: going forward left the old spread in `previous`.
        turns.turn(.backward)
        try await waitUntilDone(turns)
        #expect(view.currentLocation?.cfi == start.cfi)
    }

    /// Long enough for a move to land, and well inside the curl it started.
    private static let midCurl: Duration = .milliseconds(200)

    @Test func aForwardPressDuringAForwardCurlStartsTheNextAtOnce() async throws {
        defer { window.orderOut(nil) }
        let expected = try await locationAfter(2)
        _ = try await openWithFullBuffer()
        let turns = coordinator()
        turns.turn(.forward)
        let first = try #require(curl.stripLayers.first)
        try await Task.sleep(for: Self.midCurl)
        #expect(curl.isPlaying)

        turns.turn(.forward)
        #expect(curl.isPlaying)
        #expect(curl.direction == .forward)
        #expect(curl.progress == 0)
        #expect(curl.stripLayers.count == CurlPose.strips)
        #expect(curl.stripLayers.first !== first)
        try await waitUntilDone(turns)
        #expect(view.currentLocation?.cfi == expected.cfi)
    }

    @Test func aBackwardPressDuringABackwardCurlStartsTheNextAtOnce() async throws {
        defer { window.orderOut(nil) }
        let start = try await openWithFullBuffer(at: 0.5)
        let turns = coordinator()
        turns.turn(.backward)
        let first = try #require(curl.stripLayers.first)
        try await Task.sleep(for: Self.midCurl)
        #expect(curl.isPlaying)

        turns.turn(.backward)
        #expect(curl.isPlaying)
        #expect(curl.direction == .backward)
        #expect(curl.progress == 1)
        #expect(curl.stripLayers.first !== first)
        try await waitUntilDone(turns)

        // Two forward turns should come straight back.
        _ = await view.next()
        let back = try #require(await view.next())
        #expect(back.cfi == start.cfi)
    }

    /// Before the first move has landed the slots can't be trusted, so this one can't curl yet.
    @Test func aSecondPressBeforeTheLandingStillCounts() async throws {
        defer { window.orderOut(nil) }
        let expected = try await locationAfter(2)
        _ = try await openWithFullBuffer()
        let turns = coordinator()
        turns.turn(.forward)
        turns.turn(.forward)
        // The first has snapped to its end, and lies flat over the book.
        #expect(!curl.isPlaying)
        #expect(curl.stripLayers.isEmpty)
        #expect(curl.isShowing)
        try await waitUntilDone(turns)
        #expect(view.currentLocation?.cfi == expected.cfi)
    }

    private func expectEveryPressCurls(every gap: Duration, turnCount: Int) async throws {
        defer { window.orderOut(nil) }
        let expected = try await locationAfter(turnCount)
        _ = try await openWithFullBuffer()
        let turns = coordinator()
        var curls = 0
        for index in 0..<turnCount {
            let pressed = ContinuousClock.now
            let promised = try #require(cache.image(for: .next), "No image ready for turn \(index)")
            turns.turn(.forward)
            if curl.isPlaying && curl.stripLayers.count == CurlPose.strips { curls += 1 }
            try await Task.sleep(until: pressed + Self.midCurl + .milliseconds(100))
            let shown = try await snapshot()
            let difference = ImageDiff.fractionDifferent(shown, promised)
            #expect(difference < SpreadCacheTests.landingTolerance, "Turn \(index) landed \(difference) away")
            try await Task.sleep(until: pressed + gap)
        }
        #expect(curls == turnCount)
        try await waitUntilDone(turns)
        #expect(view.currentLocation?.cfi == expected.cfi)
    }

    @Test func aPressEveryPointFourSecondsAlwaysCurls() async throws {
        try await expectEveryPressCurls(every: .milliseconds(400), turnCount: 10)
    }

    @Test func aPressEverySecondAlwaysCurls() async throws {
        try await expectEveryPressCurls(every: .seconds(1), turnCount: 4)
    }

    /// A press must never look ignored, whatever the buffer has.
    @Test func aPressThatOutrunsTheBufferChangesThePageQuickly() async throws {
        defer { window.orderOut(nil) }
        window.orderFrontRegardless()
        let start = try await view.open(fixture("long.epub"), at: nil)
        let turns = coordinator()
        let pressed = ContinuousClock.now
        turns.turn(.forward)
        while view.currentLocation?.cfi == start.cfi {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(ContinuousClock.now - pressed < .milliseconds(250))
        #expect(curl.stripLayers.isEmpty)
    }

    /// A snapshot that never answers mustn't leave a curl lying over the book.
    @Test func theCurlComesOffIfThePageNeverReportsPainted() async throws {
        let start = try await view.open(fixture("long.epub"), at: nil)
        await cache.refresh(around: start)
        let turns = TurnCoordinator(
            book: view, cache: cache, curl: curl, reduceMotion: { false }, takeSnapshot: { _, _ in })
        turns.turn(.forward)
        curl.snapToEnd()
        #expect(curl.isShowing)
        let deadline = ContinuousClock.now + .seconds(5)
        while curl.isShowing && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!curl.isShowing)
        #expect(view.currentLocation?.cfi != start.cfi)
    }

    @Test func turningBackPlaysFromTheEnd() async throws {
        _ = try await view.open(fixture("long.epub"), at: nil)
        let there = try #require(await view.go(toFraction: 0.5))
        await cache.refresh(around: there)
        let turns = coordinator()
        turns.turn(.backward)
        #expect(curl.direction == .backward)
        #expect(curl.progress == 1)
        try await waitUntilDone(turns)
        #expect(view.currentLocation?.cfi != there.cfi)
    }

    /// Nothing's ready, so there's nothing right to curl with.
    @Test func aTurnWithoutImagesShowsNoCurlAndStillHappens() async throws {
        let start = try await view.open(fixture("long.epub"), at: nil)
        let turns = coordinator()
        turns.turn(.forward)
        #expect(turns.isTurning)
        #expect(curl.stripLayers.isEmpty)
        #expect(!curl.isShowing)
        try await waitUntilDone(turns)
        #expect(view.currentLocation?.cfi != start.cfi)
    }

    /// Given the patience to outlast a whole refresh, the turn waits for it and gets its curl.
    @Test func aTurnWaitsForNeighboursThatAreComing() async throws {
        let start = try await view.open(fixture("long.epub"), at: nil)
        let refresh = Task { await cache.refresh(around: start) }
        let turns = coordinator(patience: .seconds(30))
        turns.turn(.forward)
        #expect(curl.stripLayers.isEmpty)
        var curled = false
        while turns.isTurning {
            if !curl.stripLayers.isEmpty { curled = true }
            try await Task.sleep(for: .milliseconds(5))
        }
        await refresh.value
        #expect(curled)
        #expect(view.currentLocation?.cfi != start.cfi)
    }

    /// Every press counts, however few of them got a curl.
    @Test func aBurstLandsWhereItShould() async throws {
        let expected = try await locationAfter(8)

        let start = try await view.open(fixture("long.epub"), at: nil)
        await cache.refresh(around: start)
        let turns = coordinator()
        for _ in 0..<8 {
            turns.turn(.forward)
            try await Task.sleep(for: .milliseconds(50))
        }
        try await waitUntilDone(turns)
        #expect(view.currentLocation?.cfi == expected.cfi)
        #expect(!curl.isShowing)
    }

    /// The first press's landing is what shows the second has nowhere to go.
    @Test func aTurnPastTheEndAfterALandingDoesNothing() async throws {
        _ = try await view.open(fixture("no-cover.epub"), at: nil)
        let end = try #require(await view.go(toFraction: 1))
        let nearEnd = try #require(await view.previous())
        #expect(end.isAtEnd && !nearEnd.isAtEnd)
        await cache.refresh(around: nearEnd)
        let turns = coordinator()
        turns.turn(.forward)
        turns.turn(.forward)
        try await waitUntilDone(turns)
        #expect(view.currentLocation?.isAtEnd == true)
        #expect(!curl.isShowing)
    }

    private func snapshot() async throws -> CGImage {
        try await withCheckedThrowingContinuation { continuation in
            view.webView.takeSnapshot(with: nil) { image, error in
                if let cgImage = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    continuation.resume(returning: cgImage)
                } else {
                    continuation.resume(throwing: error ?? BookWebViewError.timedOut)
                }
            }
        }
    }
}
