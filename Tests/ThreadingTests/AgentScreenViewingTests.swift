import CoreGraphics
import ThreadingRemoteKit
import ThreadingScreenKit
import XCTest
@testable import Threading

/// `screen_view`: which screen the agent looks at, what it may see, and what it is told.
@MainActor
final class AgentScreenViewingTests: XCTestCase {
    private lazy var simulator = ScreenUnderTest(.simulator("11111111-2222-3333-4444-555555555555"), name: "iPhone 17 Pro")
    private lazy var android = ScreenUnderTest(.android("android-avd:Pixel_9"), name: "Pixel 9")
    private lazy var phone = ScreenUnderTest(.iPhone("00008140-000A1B2C3D4E5F60"), name: "David's iPhone", personal: true)

    // MARK: - Choosing the screen

    func testWithNoScreenInThePanelItSaysHowOneGetsThere() async {
        let log = SeeingLog()
        let result = await AgentScreenViewing.view(ScreenViewArguments(), among: [], seeing: seeing(log))

        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.text.contains("simulator_prepare"), result.text)
        XCTAssertTrue(log.looks.isEmpty)
    }

    func testTheOnlyScreenIsLookedAtWithoutNamingIt() async throws {
        let log = SeeingLog()
        let result = await AgentScreenViewing.view(ScreenViewArguments(), among: [simulator], seeing: seeing(log))

        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(log.looks, [simulator.shareScreenID?.rawValue])
        XCTAssertTrue(result.text.contains("iPhone 17 Pro (iOS Simulator), 400×800"), result.text)
        let wire = try WireToolResult.decode(result)
        XCTAssertEqual(wire.content.map(\.type), ["text", "image"])
        XCTAssertEqual(wire.content.last?.mimeType, "image/jpeg")
    }

    func testSeveralScreensAreListedForTheAgentToChooseFrom() async {
        let log = SeeingLog()
        let result = await AgentScreenViewing.view(ScreenViewArguments(), among: [simulator, android], seeing: seeing(log))

        XCTAssertFalse(result.isError, "A list is an answer, not a failure")
        XCTAssertTrue(log.looks.isEmpty)
        XCTAssertTrue(result.text.contains("- 11111111-2222-3333-4444-555555555555: iPhone 17 Pro (iOS Simulator), live"), result.text)
        XCTAssertTrue(result.text.contains("- android-avd:Pixel_9: Pixel 9 (Android device), live"), result.text)
    }

    func testANamedScreenIsLookedAt() async {
        let log = SeeingLog()
        let result = await AgentScreenViewing.view(
            ScreenViewArguments(screen: "android-avd:Pixel_9"), among: [simulator, android], seeing: seeing(log)
        )

        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(log.looks, ["android-avd:Pixel_9"])
    }

    func testAScreenThePanelDoesNotShowIsRefusedWithTheList() async {
        let log = SeeingLog()
        let result = await AgentScreenViewing.view(
            ScreenViewArguments(screen: "iphone:nope"), among: [simulator], seeing: seeing(log)
        )

        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.text.contains("No screen iphone:nope"), result.text)
        XCTAssertTrue(result.text.contains("11111111-2222-3333-4444-555555555555"), result.text)
        XCTAssertTrue(log.looks.isEmpty)
    }

    // MARK: - The person's own phone

    /// Not seen, and not asked for with a prompt: the agent is told which row the person chooses.
    func testThePersonsOwnPhoneIsNotShownUntilTheyAllowIt() async {
        let log = SeeingLog()
        let result = await AgentScreenViewing.view(ScreenViewArguments(), among: [phone], seeing: seeing(log))

        XCTAssertTrue(result.isError)
        XCTAssertTrue(log.looks.isEmpty, "Nothing of the phone is captured for the agent")
        XCTAssertTrue(result.text.contains("Let the Agent See This Screen"), result.text)
        XCTAssertTrue(result.text.contains("not shown to you until the person allows it"), result.text)
    }

    func testANamedPhoneIsRefusedTooUntilAllowed() async {
        let log = SeeingLog()
        let result = await AgentScreenViewing.view(
            ScreenViewArguments(screen: "iphone:00008140-000A1B2C3D4E5F60"), among: [simulator, phone], seeing: seeing(log)
        )

        XCTAssertTrue(result.isError)
        XCTAssertTrue(log.looks.isEmpty)
    }

    /// With a Simulator beside a phone nobody allowed, the Simulator is the only screen to look at.
    func testThePhoneNobodyAllowedDoesNotCountAsAChoice() async {
        let log = SeeingLog()
        let result = await AgentScreenViewing.view(ScreenViewArguments(), among: [simulator, phone], seeing: seeing(log))

        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(log.looks, [simulator.shareScreenID?.rawValue])
    }

    func testAllowingThePhoneShowsItAndTurningItOffEndsItAtTheNextLook() async {
        let log = SeeingLog()
        phone.toggleAgentView()
        let allowed = await AgentScreenViewing.view(ScreenViewArguments(), among: [phone], seeing: seeing(log))
        XCTAssertFalse(allowed.isError, allowed.text)
        XCTAssertTrue(allowed.text.contains("David's iPhone (the person's own iPhone)"), allowed.text)

        phone.toggleAgentView()
        let revoked = await AgentScreenViewing.view(ScreenViewArguments(), among: [phone], seeing: seeing(log))
        XCTAssertTrue(revoked.isError)
        XCTAssertEqual(log.looks.count, 1)
    }

    /// The permission names one phone: a tab switched to another phone is not allowed by it.
    func testThePermissionIsForThePhoneItWasGivenFor() {
        phone.agentViewGrant = .iPhone("00008140-OTHER")
        XCTAssertFalse(AgentScreenView.mayView(phone))
        XCTAssertTrue(AgentScreenView.mayView(simulator), "A Simulator is the agent's already")
    }

    // MARK: - Looking back

    func testLookingBackNeedsTheLastSecondsKept() async {
        let log = SeeingLog()
        let result = await AgentScreenViewing.view(
            ScreenViewArguments(seconds: 10), among: [simulator], seeing: seeing(log)
        )

        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.text.contains("Keep the Last 30 Seconds"), result.text)
        XCTAssertTrue(log.sheets.isEmpty)
    }

    func testLookingBackReadsTheKeptSecondsAsASheet() async throws {
        let log = SeeingLog()
        let result = await AgentScreenViewing.view(
            ScreenViewArguments(seconds: 10), among: [simulator],
            seeing: seeing(log, keeping: [simulator.shareScreenID?.rawValue ?? ""])
        )

        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual(log.sheets.map(\.seconds), [10])
        XCTAssertTrue(result.text.contains("iPhone 17 Pro (iOS Simulator), the last 10 seconds"), result.text)
        XCTAssertTrue(result.text.contains("Cell times"), result.text)
        XCTAssertEqual(try WireToolResult.decode(result).content.last?.mimeType, "image/png")
    }

    func testLookingBackFurtherThanTheRingKeepsIsRefused() async {
        let log = SeeingLog()
        for seconds in [0, -1, 31, .nan] as [Double] {
            let result = await AgentScreenViewing.view(
                ScreenViewArguments(seconds: seconds), among: [simulator],
                seeing: seeing(log, keeping: [simulator.shareScreenID?.rawValue ?? ""])
            )
            XCTAssertTrue(result.isError, "\(seconds)")
        }
        XCTAssertTrue(log.sheets.isEmpty)
    }

    // MARK: - What the agent is told

    func testAnOldPictureSaysHowOldItIs() {
        let now = SharedScreenTime(uptimeNanoseconds: 100_000_000_000)
        XCTAssertEqual(
            AgentScreenViewing.age(of: SharedScreenTime(uptimeNanoseconds: 99_900_000_000), now: now),
            "the picture on screen just now."
        )
        XCTAssertTrue(
            AgentScreenViewing.age(of: SharedScreenTime(uptimeNanoseconds: 60_000_000_000), now: now)
                .contains("shown 40 seconds ago")
        )
    }

    func testAPictureThatNeverCameSaysWhatTheScreenIsDoing() async {
        let log = SeeingLog()
        log.lookResult = .failure(.noPicture)
        let starting = ScreenUnderTest(.simulator("22222222-2222-3333-4444-555555555555"), name: "iPad", status: .connecting)

        let result = await AgentScreenViewing.view(ScreenViewArguments(), among: [starting], seeing: seeing(log))

        XCTAssertTrue(result.isError)
        XCTAssertTrue(result.text.contains("No picture of iPad arrived within 5 seconds; it is starting"), result.text)
    }

    // MARK: - Fixture

    private func seeing(_ log: SeeingLog, keeping kept: Set<String> = []) -> AgentScreenViewing.Seeing {
        AgentScreenViewing.Seeing(
            look: { source in
                log.looks.append(source.shareScreenID?.rawValue)
                return log.lookResult
            },
            keepsLastSeconds: { kept.contains($0.shareScreenID?.rawValue ?? "") },
            lastSeconds: { source, seconds in
                log.sheets.append((source.shareScreenID?.rawValue, seconds))
                return .success(Self.sheet)
            }
        )
    }

    private static let sheet = VideoFrameSheetResult(
        pngData: Data([0x89, 0x50, 0x4e, 0x47]),
        source: VideoFrameSource(
            url: URL(fileURLWithPath: "/tmp/kept.mp4"), duration: 30, frameRate: 30,
            pixelWidth: 400, pixelHeight: 800, hasAudio: false
        ),
        timestamps: [20, 25, 30],
        columns: 3,
        rows: 1,
        cellPixelWidth: 300,
        cellPixelHeight: 600,
        sheetPixelWidth: 900,
        sheetPixelHeight: 600,
        windowStart: 20,
        windowEnd: 30,
        deliveredCellWidth: 300,
        cropRect: nil
    )
}

@MainActor
private final class SeeingLog {
    var looks: [String?] = []
    var sheets: [(screen: String?, seconds: Double)] = []
    var lookResult: Result<ScreenLook.Picture, ScreenLook.Failure> = .success(
        ScreenLook.Picture(jpeg: Data([0xff, 0xd8, 0xff]), pixelWidth: 400, pixelHeight: 800, time: .now)
    )
}

/// A screen in the chat's panel, made for the work or the person's own.
@MainActor
private final class ScreenUnderTest: AgentScreenViewTab {
    let shareScreenID: SharedScreenID?
    let shareScreenName: String
    let shareRuntimeName: String? = nil
    let shareStatus: SharedScreenStatus
    let shareTraits: SharedScreenTraits
    let shareTouchOwner: SharedScreenTouchOwner? = nil
    var agentViewGrant: SharedScreenID?

    init(_ id: SharedScreenID, name: String, personal: Bool = false, status: SharedScreenStatus = .live) {
        shareScreenID = id
        shareScreenName = name
        shareStatus = status
        shareTraits = SharedScreenTraits(input: personal ? .none : .oneFinger, isPersonal: personal)
    }

    func addShareConsumer(_ id: SharedScreenConsumerID, consumer: any SharedScreenConsumer) {}
    func removeShareConsumer(_ id: SharedScreenConsumerID) {}

    func shareTap(
        at point: CGPoint,
        from viewer: SharedScreenConsumerID,
        completion: @escaping @MainActor (SharedScreenInputOutcome) -> Void
    ) {
        completion(.ignored)
    }

    func shareTouch(
        _ phase: RemoteSimulatorTouchPhase,
        at point: CGPoint,
        from viewer: SharedScreenConsumerID
    ) -> SharedScreenInputOutcome {
        .ignored
    }
}

/// The result as an agent's client reads it off the wire.
private struct WireToolResult: Decodable {
    struct Content: Decodable {
        let type: String
        let text: String?
        let mimeType: String?
    }

    let content: [Content]

    static func decode(_ result: MCPToolResult) throws -> WireToolResult {
        try JSONDecoder().decode(WireToolResult.self, from: JSONEncoder().encode(result))
    }
}
