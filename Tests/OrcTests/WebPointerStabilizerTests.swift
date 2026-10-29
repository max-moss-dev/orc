import JavaScriptCore
import Testing
@testable import Orc

@Suite struct WebPointerStabilizerTests {
    @Test func scriptParsesAsJavaScript() throws {
        let context = try #require(JSContext())
        var failure: String?
        context.exceptionHandler = { _, value in failure = value?.toString() }
        context.setObject(WebPointerStabilizer.script, forKeyedSubscript: "src" as NSString)
        context.evaluateScript("new Function(src)")
        #expect(failure == nil)
    }

    @Test func scriptTargetsInteractiveElementsAndHostHandler() {
        let script = WebPointerStabilizer.script
        #expect(script.contains("cursor:pointer"))
        #expect(script.contains("messageHandlers.\(WebPointerStabilizer.handlerName)"))
        #expect(script.contains("MutationObserver"))
        #expect(script.contains("pointer-events:none"))
        #expect(script.contains("data-orc-pointer-root"))
    }
}

@Suite struct WebBackgroundTrackerTests {
    @Test func parsesOpaqueColours() {
        let color = WebBackgroundTracker.parse("rgb(15, 20, 32)")
        #expect(color != nil)
        #expect(Int((color?.redComponent ?? 0) * 255 + 0.5) == 15)
        #expect(WebBackgroundTracker.parse("rgba(15, 20, 32, 1)") != nil)
    }

    @Test func ignoresTransparentAndUnreadableValues() {
        #expect(WebBackgroundTracker.parse("rgba(0, 0, 0, 0)") == nil)
        #expect(WebBackgroundTracker.parse("transparent") == nil)
        #expect(WebBackgroundTracker.parse("") == nil)
    }
}
