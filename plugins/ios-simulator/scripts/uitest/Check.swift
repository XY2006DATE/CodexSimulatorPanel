import XCTest

final class PanelCheck: XCTestCase {
    struct Plan: Decodable {
        let id: String
        let bundle_id: String
        let steps: [Step]
    }
    struct Step: Decodable {
        let action: String
        let element: String?
        let x, y, ex, ey, duration, timeout: Double?
    }

    // Only emit fixed status codes. Never include labels or app content.
    private func report(_ id: String, _ step: Int, _ status: String) {
        print("PanelCheck/\(id)/\(step)/\(status)")
        fflush(stdout)
    }

    @MainActor func testSelectedApp() throws {
        continueAfterFailure = false
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "plan", withExtension: "json"))
        let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: file))
        let app = XCUIApplication(bundleIdentifier: plan.bundle_id)
        app.activate()
        guard app.wait(for: .runningForeground, timeout: 8) else {
            report(plan.id, 0, "background")
            return XCTFail("目标应用未进入前台")
        }
        for (index, step) in plan.steps.enumerated() {
            try XCTContext.runActivity(named: "Step \(index + 1) · \(step.action)") { _ in
                report(plan.id, index + 1, "start")
                func fail(_ code: String) {
                    report(plan.id, index + 1, code)
                    XCTFail(code)
                }
                guard app.state == .runningForeground else { return fail("background") }
                switch step.action {
                case "expect", "tapElement":
                    let name = try XCTUnwrap(step.element)
                    let matches = app.descendants(matching: .any).matching(identifier: name)
                    let limit = ProcessInfo.processInfo.systemUptime + (step.timeout ?? 6)
                    while true {
                        let count = matches.count
                        guard app.state == .runningForeground else { return fail("background") }
                        if count > 0 {
                            if step.action == "expect" { return }
                            guard count == 1 else { return fail("ambiguous") }
                            let element = matches.element
                            if element.isEnabled && element.isHittable {
                                guard app.state == .runningForeground else { return fail("background") }
                                element.tap()
                                return
                            }
                        }
                        let remaining = limit - ProcessInfo.processInfo.systemUptime
                        guard remaining > 0 else { return fail(count == 0 ? "missing" : "blocked") }
                        RunLoop.current.run(until: Date(timeIntervalSinceNow: min(remaining, 0.15)))
                    }
                case "tap", "drag":
                    let from = app.coordinate(withNormalizedOffset: CGVector(dx: try XCTUnwrap(step.x), dy: try XCTUnwrap(step.y)))
                    if step.action == "drag" {
                        let to = app.coordinate(withNormalizedOffset: CGVector(dx: try XCTUnwrap(step.ex), dy: try XCTUnwrap(step.ey)))
                        from.press(forDuration: 0.05, thenDragTo: to)
                    } else if let duration = step.duration {
                        from.press(forDuration: duration)
                    } else { from.tap() }
                default: XCTFail("不支持的测试步骤")
                }
            }
        }
        XCTAssertEqual(app.state, .runningForeground)
    }
}
