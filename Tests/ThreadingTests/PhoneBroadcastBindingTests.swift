@testable import Threading
import ThreadingRemoteKit
import XCTest

/// Which iPhone a broadcast is: the live-video rule applied to a phone that names only its model
/// and iOS version. Every doubt is a refusal in words, never another phone's tab.
final class PhoneBroadcastBindingTests: XCTestCase {
    private func phone(_ udid: String, model: String = "iPhone17,1", version: String = "27.0.1",
                       name: String = "David’s 16 Pro") -> PhysicalDevice {
        PhysicalDevice(
            id: PhysicalDeviceID(udid)!, coreDeviceIdentifier: UUID(), name: name,
            productType: model, osVersion: version, connection: .localNetwork,
            developerModeEnabled: true, developerServicesAvailable: true
        )
    }

    private func resolve(
        _ machine: String = "iPhone17,1",
        _ version: String = "27.0.1",
        among catalogue: [PhysicalDevice],
        remembered: PhysicalDeviceID? = nil
    ) -> Result<PhysicalDevice, RemoteBroadcastRefusal> {
        PhoneBroadcastBinding.resolve(machine: machine, osVersion: version, catalogue: catalogue, remembered: remembered)
    }

    func testTheOneIPhoneWithTheModelAndVersionIsTheBroadcast() {
        let broadcasting = phone("00008140-000C208C1108801C")
        let older = phone("00008120-001C0C2C02EB401E", model: "iPhone15,2", name: "Linas iPhone")
        let behind = phone("00008130-0004C8A21E40001C", version: "26.6.2", name: "Test phone")
        XCTAssertEqual(resolve(among: [older, broadcasting, behind]), .success(broadcasting))
    }

    func testAPhoneThisMacDoesNotKnowIsRefused() {
        XCTAssertEqual(resolve(among: []), .failure(.phoneUnknown))
        let older = phone("00008120-001C0C2C02EB401E", model: "iPhone15,2")
        XCTAssertEqual(resolve(among: [older]), .failure(.phoneUnknown))
        let behind = phone("00008140-000C208C1108801C", version: "26.6.2")
        XCTAssertEqual(resolve(among: [behind]), .failure(.phoneUnknown), "the model alone does not bind")
    }

    func testTwoIdenticalPhonesAreAmbiguousWhateverTheirNames() {
        let mine = phone("00008140-000C208C1108801C", name: "David’s 16 Pro")
        let twin = phone("00008140-001A2B3C4D5E601C", name: "Office test phone")
        XCTAssertEqual(resolve(among: [mine, twin]), .failure(.phoneAmbiguous))
    }

    func testARememberedPhoneThatUpdatedIOSKeepsItsBinding() {
        let remembered = phone("00008140-000C208C1108801C", version: "27.1")
        let twin = phone("00008140-001A2B3C4D5E601C", version: "27.1", name: "Office test phone")
        XCTAssertEqual(resolve("iPhone17,1", "27.1", among: [remembered, twin], remembered: remembered.id),
                       .success(remembered), "the binding settles two identical phones")
        XCTAssertEqual(resolve("iPhone17,1", "27.2", among: [remembered], remembered: remembered.id),
                       .success(remembered), "the catalogue has not caught up with the phone's update yet")
    }

    func testARememberedIDNowReportingAnotherModelIsNotTakenOnTrust() {
        let remembered = phone("00008140-000C208C1108801C", model: "iPhone15,2")
        XCTAssertEqual(resolve(among: [remembered], remembered: remembered.id), .failure(.phoneUnknown))
        let other = phone("00008150-0011223344556601C")
        XCTAssertEqual(resolve(among: [remembered, other], remembered: remembered.id), .success(other),
                       "the rule for a phone never seen before decides instead")
    }

    func testARememberedPhoneThatLeftTheCatalogueIsNotUsed() {
        let gone = PhysicalDeviceID("00008140-000C208C1108801C")!
        let other = phone("00008150-0011223344556601C")
        XCTAssertEqual(resolve(among: [other], remembered: gone), .success(other))
        XCTAssertEqual(resolve(among: [], remembered: gone), .failure(.phoneUnknown))
    }

    func testAnEmptyWordNeverMatches() {
        let unnamed = phone("00008140-000C208C1108801C", version: "")
        XCTAssertEqual(resolve("iPhone17,1", "", among: [unnamed]), .failure(.phoneUnknown))
        XCTAssertEqual(resolve("", "27.0.1", among: [phone("00008150-0011223344556601C")]), .failure(.phoneUnknown))
    }
}
