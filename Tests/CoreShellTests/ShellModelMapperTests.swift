import CoreShell
import Foundation
import XCTest

final class ShellModelMapperTests: XCTestCase {

    private struct UserModel: ShellMappable, Equatable {
        struct Profile: ShellMappable, Equatable {
            let nickName: String
            let avatarUrl: URL?
        }

        @ShellLossless var userId: Int
        @ShellLossless var displayName: String
        @ShellLossless var isVip: Bool
        let createdAt: Date
        let profile: Profile
    }

    func testDictionaryToModelAndBackWithSnakeCaseAndLosslessTypes() throws {
        let now = Date(timeIntervalSince1970: 1_733_560_000)
        let dict: [String: Any] = [
            "user_id": "10086",
            "display_name": 9527,
            "is_vip": 1,
            "created_at": now,
            "profile": [
                "nick_name": "Yung",
                "avatar_url": URL(string: "https://example.com/a.png")!
            ]
        ]

        let model = try UserModel.from(dictionary: dict, strategy: .snakeCase)
        XCTAssertEqual(model.userId, 10086)
        XCTAssertEqual(model.displayName, "9527")
        XCTAssertTrue(model.isVip)
        XCTAssertEqual(model.createdAt, now)
        XCTAssertEqual(model.profile.nickName, "Yung")
        XCTAssertEqual(model.profile.avatarUrl?.absoluteString, "https://example.com/a.png")

        let encodedDict = try model.toDictionary(strategy: .snakeCase)
        XCTAssertEqual(encodedDict["user_id"] as? Int, 10086)
        XCTAssertEqual(encodedDict["display_name"] as? String, "9527")

        let roundTrip = try UserModel.from(dictionary: encodedDict, strategy: .snakeCase)
        XCTAssertEqual(roundTrip, model)
    }

    func testDictionaryArrayAndJSONStringConversion() throws {
        struct SimpleItem: ShellMappable, Equatable {
            let id: String
            let count: Int
        }

        let array: [[String: Any]] = [
            ["id": "a", "count": 1],
            ["id": "b", "count": 2]
        ]

        let models = try SimpleItem.from(array: array)
        XCTAssertEqual(models, [SimpleItem(id: "a", count: 1), SimpleItem(id: "b", count: 2)])

        let json = try models[0].toJSONString()
        let decoded = try SimpleItem.from(jsonString: json)
        XCTAssertEqual(decoded, models[0])
    }

    func testInvalidDictionaryThrowsShellDecodingError() {
        struct StrictModel: Codable {
            let requiredKey: String
        }

        XCTAssertThrowsError(try ShellModelMapper.decode(StrictModel.self, from: ["other": 123])) { error in
            guard case ShellError.decoding = error else {
                XCTFail("Expected ShellError.decoding, got \(error)")
                return
            }
        }
    }

    func testOptionalAnyStringValueAndBundleProxy() {
        let strAny: Any? = "  2.3.1  "
        let emptyAny: Any? = "   "
        let intAny: Any? = NSNumber(value: 42)
        let nilAny: Any? = nil

        XCTAssertEqual(strAny.stringValue, "2.3.1")
        XCTAssertNil(emptyAny.stringValue)
        XCTAssertEqual(emptyAny.stringValue(default: "1.0.0"), "1.0.0")
        XCTAssertEqual(intAny.stringValue, "42")
        XCTAssertEqual(nilAny.stringValue(default: "fallback"), "fallback")

        XCTAssertFalse(Bundle.main.shell.shortVersion(default: "1.0.0").isEmpty)
        XCTAssertEqual(Bundle.main.shell.string(forInfoKey: "NonExistentKey_XYZ", default: "defaultVal"), "defaultVal")
    }
}
