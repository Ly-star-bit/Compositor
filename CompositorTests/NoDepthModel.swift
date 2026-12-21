import Foundation
@testable import Compositor

/// For tests that open Volumetric Light or Lighting Effects without the depth model: while any of them runs, the model
/// is looked for in a folder that doesn't exist, so nothing is downloaded. Counted, rather than each test putting back
/// what it found, as their runs overlap: one finishing first would otherwise put the real address back while another
/// is still opening its panel, and that one would download the model.
@MainActor enum NoDepthModel {
    private static var users = 0
    private static var original: URL?

    static func begin() {
        if users == 0 {
            original = DepthModel.source
            DepthModel.source = FileManager.default.temporaryDirectory.appendingPathComponent("no-depth-model-\(UUID().uuidString)/")
        }
        users += 1
    }

    static func end() {
        users -= 1
        if users == 0, let original { DepthModel.source = original }
    }
}
