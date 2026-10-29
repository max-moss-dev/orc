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
