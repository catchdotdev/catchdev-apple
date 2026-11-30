import XCTest
@_spi(CatchDevTesting) import CatchDev

/// Undo (a shake, a three-finger swipe, ⌘Z) after the reporter put text in its note or its
/// contact field from code: a tab switch, `reset()` emptying the form, a draft restored after a
/// recording. The field's undo history described the text that was replaced, and undoing it
/// threw NSRangeException, which ended the app: in 0.1.5 after a plain Feedback to Bug switch,
/// and after `reset()` emptied a reporter the app had covered. The history now goes with the
/// text it was about: Undo has nothing to undo, and what is typed next undoes as usual.
final class UndoAfterTheNoteIsReplacedTests: ReporterTestCase {
    func testUndoAfterSwitchingTabsHasNothingToUndo() throws {
        let host = showHostScreen()
        let reporter = try openReporter(over: host)
        let note = try message(in: reporter)
        type("Feedback tab note", into: note)

        try tap(CatchDevReporterAccessibility.tabBug, in: reporter)

        XCTAssertEqual(note.text, "", "precondition: the Bug tab's note is empty")
        assertUndoDoesNothing(in: note, "the history was the Feedback tab's note")
        assertTypingUndoes("Bug note", in: note)
        try tap(CatchDevReporterAccessibility.tabFeedback, in: reporter)
        XCTAssertEqual(note.text, "Feedback tab note", "the Feedback tab keeps its note")
        assertUndoDoesNothing(in: note, "back on Feedback: the history was the Bug tab's note")
    }

    /// The app shows its sign-in over the reporter and calls `reset()`, which empties the
    /// reporter under it. Once the sign-in goes, the note has nothing to undo: the previous
    /// user's typing is not brought back, and Undo doesn't end the app.
    func testUndoInTheNoteAfterResetEmptiedTheReporterHasNothingToUndo() throws {
        let host = showHostScreen()
        let reporter = try openReporter(over: host)
        let note = try message(in: reporter)
        type("Alice's private note", into: note)

        let signIn = try showTheAppsSignIn()
        CatchDev.reset()
        spin(until: { note.text == "" })
        signIn.dismiss(animated: false)
        spin(until: { signIn.view.window == nil })

        XCTAssertEqual(note.text, "", "precondition: emptied")
        assertUndoDoesNothing(in: note, "the history was the previous user's note")
        assertTypingUndoes("Bob's note", in: note)
    }

    /// The same for the contact field. A text field that isn't being edited has no undo manager
    /// to empty, and gets its old one back when editing begins: that is when it is emptied.
    func testUndoInTheContactFieldAfterResetEmptiedTheReporterHasNothingToUndo() throws {
        let wasEnabled = CatchDev.isContactFieldEnabled
        CatchDev.isContactFieldEnabled = true
        addTeardownBlock { CatchDev.isContactFieldEnabled = wasEnabled }
        let host = showHostScreen()
        let reporter = try openReporter(over: host)
        let contact = try XCTUnwrap(find(CatchDevReporterAccessibility.contact, in: reporter.view) as? UITextField)
        type("alice@example.com", into: contact)

        let signIn = try showTheAppsSignIn()
        CatchDev.reset()
        spin(until: { contact.text == "" })
        signIn.dismiss(animated: false)
        spin(until: { signIn.view.window == nil })

        XCTAssertEqual(contact.text, "", "precondition: emptied")
        assertUndoDoesNothing(in: contact, "the history was the previous user's address")
        assertTypingUndoes("bob@example.com", in: contact)
    }

    /// The reporter that comes back from a recording is a new one, with the draft put in from
    /// code. Its note has no history to undo.
    func testUndoInADraftRestoredAfterARecordingHasNothingToUndo() throws {
        let host = showHostScreen()
        let reporter = try openReporter(over: host)
        type("Alice's note", into: try message(in: reporter))
        try tap(CatchDevReporterAccessibility.toolRecord, in: reporter)
        spin(until: { host.presentedViewController == nil && CatchDevReporterTesting.isRecordingScreen })
        try XCTUnwrap(stopControl(), "precondition: the screen is being recorded").sendActions(for: .touchUpInside)
        spin(until: {
            host.presentedViewController.map { self.find(CatchDevReporterAccessibility.attachment(1), in: $0.view) != nil } ?? false
        })
        spin(until: { host.presentedViewController?.isBeingPresented == false })
        let back = try XCTUnwrap(host.presentedViewController, "Stop should bring the reporter back")
        let note = try message(in: back)
        XCTAssertEqual(note.text, "Alice's note", "precondition: the draft is back")

        assertUndoDoesNothing(in: note, "the restored note has no history")
        assertTypingUndoes(" and more", in: note)
    }

    // MARK: - Helpers

    /// Type `text` into `field` as the keyboard does, which Undo can take back.
    private func type(_ text: String, into field: UIResponder & UIKeyInput, file: StaticString = #filePath, line: UInt = #line) {
        if !field.isFirstResponder {
            XCTAssertTrue(field.becomeFirstResponder(), "precondition: the field takes the keyboard", file: file, line: line)
        }
        field.insertText(text)
        spin(until: { false }, timeout: 0.3) // the typing's undo group closes at the end of the event
        XCTAssertEqual(field.undoManager?.canUndo, true, "precondition: the typing can be undone", file: file, line: line)
    }

    /// Undo in `field`, which a shake offers only while it is being edited: nothing to undo, and
    /// doing it changes nothing.
    private func assertUndoDoesNothing(
        in field: UIResponder & UIKeyInput, _ why: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        if !field.isFirstResponder { _ = field.becomeFirstResponder() }
        let before = text(of: field)
        guard let undo = field.undoManager else { return XCTFail("no undo manager", file: file, line: line) }
        XCTAssertFalse(undo.canUndo, "nothing to undo: \(why)", file: file, line: line)
        guard !undo.canUndo else { return } // undoing that history ends the app
        undo.undo()
        XCTAssertEqual(text(of: field), before, "Undo changes nothing", file: file, line: line)
    }

    /// What is typed next undoes as usual: back to the text the reporter put in, and no further.
    private func assertTypingUndoes(
        _ typed: String, in field: UIResponder & UIKeyInput, file: StaticString = #filePath, line: UInt = #line
    ) {
        let before = text(of: field)
        type(typed, into: field, file: file, line: line)
        field.undoManager?.undo()
        spin(until: { false }, timeout: 0.2)
        XCTAssertEqual(text(of: field), before, "Undo takes back what was typed", file: file, line: line)
        XCTAssertEqual(field.undoManager?.canUndo, false, "and nothing before it", file: file, line: line)
    }

    private func text(of field: UIResponder) -> String? {
        (field as? UITextView)?.text ?? (field as? UITextField)?.text
    }

    private func tap(_ id: String, in reporter: UIViewController, file: StaticString = #filePath, line: UInt = #line) throws {
        try XCTUnwrap(find(id, in: reporter.view) as? UIControl, "no \(id)", file: file, line: line)
            .sendActions(for: .touchUpInside)
        spin(until: { false }, timeout: 0.3)
    }
}
