import SwiftUI
import ThreadingRemoteKit
import XCTest
@testable import ThreadingMobile

@MainActor
final class MobileProjectChatPreviewTests: XCTestCase {
    func testPreviewCapsBeforeCreatingRowsAndFullViewPreservesOrder() {
        for count in [0, 1, 3, 4, 1_000] {
            let source = (0..<count).map { session(id: String($0)) }
            let compact = MobileProjectChatPreview(sessions: source, isExpanded: false, isLive: true)
            let full = MobileProjectChatPreview(sessions: source, isExpanded: true, isLive: true)
            XCTAssertEqual(compact.sessions.map(\.id), source.prefix(3).map(\.id))
            XCTAssertEqual(compact.hiddenCount, max(0, count - 3))
            XCTAssertEqual(compact.canExpand, count > 3)
            XCTAssertEqual(full.sessions.map(\.id), source.map(\.id))
            XCTAssertEqual(full.hiddenCount, 0)
        }
    }

    func testPinnedAndEqualDateOrderingIsStableAtThePreviewBoundary() {
        let source = [session(id: "z", pinned: true), session(id: "d"),
                      session(id: "c"), session(id: "b"), session(id: "a")]
        let ordered = MobileSessionOrdering.sorted(source, archived: false)
        let preview = MobileProjectChatPreview(sessions: ordered, isExpanded: false, isLive: true)
        XCTAssertEqual(preview.sessions.map(\.id), ["z", "a", "b"])
        XCTAssertEqual(MobileSessionOrdering.sorted(source.reversed(), archived: false).map(\.id),
                       ordered.map(\.id))
    }

    func testHiddenActivityUsesLiveFactsAndNeverCountsVisibleChats() {
        let source = [session(id: "a", state: .working), session(id: "b"), session(id: "c")]
            + [session(id: "d", state: .needsAttention), session(id: "e", state: .awaitingUser),
               session(id: "f", state: .working), session(id: "g", state: .limitReached),
               session(id: "h", state: .working, available: false),
               session(id: "i", state: .unknown("future"))]
        let preview = MobileProjectChatPreview(sessions: source, isExpanded: false, isLive: true)
        XCTAssertEqual(preview.attentionCount, 3)
        XCTAssertEqual(preview.workingCount, 1)
        for (expanded, live) in [(true, true), (false, false)] {
            let quiet = MobileProjectChatPreview(sessions: source, isExpanded: expanded, isLive: live)
            XCTAssertEqual(quiet.attentionCount, 0)
            XCTAssertEqual(quiet.workingCount, 0)
            XCTAssertTrue(quiet.activityDescription.isEmpty)
        }
    }

    func testPreviewStateSurvivesFoldingAndIsSeparateForEveryHost() {
        let name = "MobileProjectChatPreviewTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = MobileProjectDisclosureStore(defaults: defaults)
        let project = MobileProjectDisclosureStore.projectKey(id: "a", name: "Original")
        store.setChatPreviewStage(.firstBatch, hostID: "mac-a", projectKey: project)
        XCTAssertTrue(store.setExpanded(false, hostID: "mac-a", projectKey: project))
        XCTAssertTrue(store.setExpanded(true, hostID: "mac-a", projectKey: project))
        XCTAssertEqual(store.chatPreviewStage(hostID: "mac-a", projectKey:
            MobileProjectDisclosureStore.projectKey(id: "a", name: "Renamed")), .firstBatch)
        XCTAssertEqual(store.chatPreviewStage(hostID: "mac-b", projectKey: project), .compact)
        XCTAssertEqual(store.chatPreviewStage(hostID: "mac-a", projectKey: "other"), .compact)
        XCTAssertEqual(MobileProjectDisclosureStore(defaults: defaults)
            .chatPreviewStage(hostID: "mac-a", projectKey: project), .compact)
        store.setChatPreviewStage(.compact, hostID: "mac-a", projectKey: project)
        XCTAssertTrue(store.isExpanded(hostID: "mac-a", projectKey: project))
    }

    func testPreviewExpansionAndDeepCollapseUseTheShippingCollection() async {
        let metrics = await MobileDashboardChatPreviewProbe.exercise(rowCount: 1_000)
        XCTAssertEqual(metrics.itemCounts, [5, 1_002, 5]) // header + chats + disclosure
        XCTAssertLessThan(metrics.maximumMountedCells, 40)
        XCTAssertEqual(metrics.headerOffsetAfterCollapse, 0, accuracy: 1)
        XCTAssertEqual(metrics.expansionAnchorDelta, 0, accuracy: 1)
        print("Chat preview: \(metrics)")
    }

    func testStagedExpansionRevealsFiveTwiceThenRemainingAndResets() {
        for count in [4, 8, 9, 13, 14, 1_000] {
            let source = (0..<count).map { session(id: String($0), state: .working) }
            var stage = MobileProjectChatPreview.Stage.compact
            for limit in [3, 8, 13, count] {
                let preview = MobileProjectChatPreview(sessions: source, stage: stage, isLive: true)
                XCTAssertEqual(preview.sessions.map(\.id), source.prefix(limit).map(\.id))
                XCTAssertEqual(preview.workingCount, max(0, count - limit))
                if preview.isExpanded {
                    XCTAssertEqual(preview.nextStage, .compact)
                    break
                }
                XCTAssertEqual(preview.nextRevealCount, min(count, stage.next.limit) - min(count, limit))
                stage = preview.nextStage
            }
        }
    }

    func testShowFewerStandsBesideMoreBetweenTheFirstPageAndTheLast() {
        // Each walk runs from the first page to the one where the whole row has become Show fewer.
        let walks: [(count: Int, besideMore: [Bool])] = [
            (4, [false, false]),               // 3, then all four
            (9, [false, true, false]),         // 3, 8 of 9, then all
            (14, [false, true, true, false]),  // 3, 8, 13 of 14, then all
        ]
        for walk in walks {
            let source = (0..<walk.count).map { session(id: String($0)) }
            var stage = MobileProjectChatPreview.Stage.compact
            var observed: [Bool] = []
            for _ in 0...MobileProjectChatPreview.Stage.all.rawValue {
                let preview = MobileProjectChatPreview(sessions: source, stage: stage, isLive: true)
                observed.append(preview.showsFewerBesideMore)
                if preview.isExpanded { break }
                stage = preview.nextStage
            }
            XCTAssertEqual(observed, walk.besideMore, "\(walk.count) chats")
        }
    }

    func testShowFewerFromTheSecondPageLeavesAnOnScreenHeaderWhereItStands() async {
        let metrics = await MobileDashboardChatPreviewProbe.exerciseFoldFromSecondPage(rowCount: 40)
        // The header started well inside the viewport, under chrome the fold has no reason to move.
        XCTAssertGreaterThan(metrics.headerOffsetBeforeFold, MobileDesign.Size.minimumTapTarget)
        XCTAssertEqual(metrics.headerOffsetAfterFold, metrics.headerOffsetBeforeFold, accuracy: 1)
    }

    /// The row at each stage, light and dark, at the default size and at an accessibility size
    /// where Show fewer has to give up its words. The pictures land in `THREADING_RENDER_OUT`
    /// when it names a folder; the trailing quarter is asserted from their ink.
    func testRendersShowFewerAtTheTrailingEdgeOnlyBetweenTheFirstPageAndTheLast() throws {
        let quiet = (0..<20).map { session(id: String($0)) }
        // Two of the chats past the second page are busy, so its row also carries the activity line.
        let busy = Array(quiet.prefix(10)) + [session(id: "attention", state: .needsAttention),
                                              session(id: "working", state: .working)]
            + Array(quiet.dropFirst(10))
        let states: [(name: String, preview: MobileProjectChatPreview, trailingInk: Bool)] = [
            ("first-page", .init(sessions: quiet, stage: .compact, isLive: true), false),
            ("second-page", .init(sessions: quiet, stage: .firstBatch, isLive: true), true),
            ("second-page-activity", .init(sessions: busy, stage: .firstBatch, isLive: true), true),
            ("last-page", .init(sessions: quiet, stage: .all, isLive: true), false),
        ]
        let sizes: [(name: String, size: DynamicTypeSize, category: UIContentSizeCategory)] = [
            ("default", .large, .large),
            ("accessibility", .accessibility3, .accessibilityExtraLarge),
        ]
        for (theme, dto) in [("light", RemoteAppModel.demoLightTheme), ("dark", RemoteAppModel.demoTheme)] {
            let palette = RemoteThemePalette(dto)
            for size in sizes {
                for state in states {
                    let name = "project-chat-disclosure-\(state.name)-\(size.name)-\(theme)"
                    let height = DashboardRowMetrics.height(
                        compatibleWith: UITraitCollection(preferredContentSizeCategory: size.category),
                        dividerWidth: palette.borderWidth
                    )
                    let renderer = ImageRenderer(content: MobileProjectChatDisclosure(
                        preview: state.preview, projectTitle: "Probe", move: { _ in }
                    )
                    .frame(width: Self.plateWidth, height: height)
                    .background(palette.panel)
                    .background(palette.ground)
                    .environment(\.dynamicTypeSize, size.size)
                    .mobileTheme(palette))
                    renderer.scale = Self.renderScale
                    let image = try XCTUnwrap(renderer.uiImage, name)
                    try save(image, named: name)
                    let ink = try accentPixels(in: image, accent: palette.uiAccent,
                                               fromFraction: Self.trailingQuarter)
                    if state.trailingInk {
                        XCTAssertGreaterThan(ink, Self.minimumGlyphPixels, name)
                    } else {
                        XCTAssertEqual(ink, 0, name)
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    /// A 402-point iPhone less the plate's insets on both sides.
    private static let plateWidth: CGFloat = 402 - 2 * MobileDesign.Spacing.large
    private static let renderScale: CGFloat = 3
    private static let trailingQuarter: CGFloat = 0.75
    /// Well under one glyph's solid ink at three times scale, well over stray antialiasing.
    private static let minimumGlyphPixels = 40
    private static let accentTolerance = 24

    /// Pixels in the accent colour from `fraction` of the width to the trailing edge.
    private func accentPixels(in image: UIImage, accent: UIColor, fromFraction fraction: CGFloat) throws -> Int {
        let cgImage = try XCTUnwrap(image.cgImage)
        let width = cgImage.width
        let height = cgImage.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        accent.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        let target = [red, green, blue].map { Int(($0 * 255).rounded()) }
        var count = 0
        for y in 0..<height {
            for x in Int(CGFloat(width) * fraction)..<width {
                let offset = (y * width + x) * 4
                if (0..<3).allSatisfy({ abs(Int(bytes[offset + $0]) - target[$0]) <= Self.accentTolerance }) {
                    count += 1
                }
            }
        }
        return count
    }

    private func save(_ image: UIImage, named name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["THREADING_RENDER_OUT"],
              !folder.isEmpty else { return }
        let directory = URL(fileURLWithPath: folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try XCTUnwrap(image.pngData()).write(to: directory.appendingPathComponent("\(name).png"))
    }

    private func session(id: String, state: RemoteSessionActivity = .idle,
                         available: Bool = true, pinned: Bool = false) -> RemoteSessionSummaryDTO {
        .init(id: id, title: id, agentKind: "codex", surface: .conversation, state: state,
              projectName: "Project", isAvailable: available, lastActiveAt: 10, isPinned: pinned)
    }
}
