#if os(macOS)
import Testing
@testable import Lostty

struct QuickMessagesConfigTests {
    @Test func readsTheMessageEachFunctionKeyTypes() {
        let text = "font-size = 14\nkeybind = f1=text:yes, continue, with recommend\\r\nkeybind = f2=new_window\n"
        #expect(QuickMessagesConfig.read(text) == ["f1": "yes, continue, with recommend"])
    }

    @Test func replacesAKeysLineInPlaceAndAddsNewOnesUnderItsHeader() {
        let text = "font-size = 14\nkeybind = f1=text:old\\r\nkeybind = cmd+t=new_tab\n"
        let written = QuickMessagesConfig.write(["f1": "new", "f3": "a \\ b"], into: text)
        #expect(written == """
            font-size = 14
            keybind = f1=text:new\\r
            keybind = cmd+t=new_tab

            \(QuickMessagesConfig.header)
            keybind = f3=text:a \\\\ b\\r

            """)
        #expect(QuickMessagesConfig.read(written) == ["f1": "new", "f3": "a \\ b"])
    }

    @Test func anEmptyMessageRemovesTheKeysLine() {
        let text = "keybind = f1=text:yes\\r\nkeybind = f2=text:no\\r\n"
        #expect(QuickMessagesConfig.write(["f2": "no"], into: text) == "keybind = f2=text:no\\r\n")
    }
}
#endif
