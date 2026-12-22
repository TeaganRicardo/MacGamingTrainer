import XCTest

extension FixtureContracts {
    func testArchiveAcceptance() throws { try BuildVerifyChecks.run() }
    func testAssetCacheAndMetadata() throws { try BuildAssetsChecks.run() }
}
