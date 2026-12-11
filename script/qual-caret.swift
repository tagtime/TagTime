// Compiled ahead of the panel source so these checks run inside a mock popup.
DispatchQueue.main.async {
  let becameKey = Notification(name: NSWindow.didBecomeKeyNotification, object: panel)
  let draft = "tag 🎯"
  input.stringValue = draft
  precondition(panel.makeFirstResponder(tv))

  // Returning from the transcript should put the caret after the draft.
  actions.windowDidBecomeKey(becameKey)
  guard let editor = input.currentEditor() as? NSTextView else {
    print("FAIL: returning to the popup left the answer field without an editor")
    exit(1)
  }
  let end = NSRange(location: draft.utf16.count, length: 0)
  guard editor.selectedRange() == end else {
    print("FAIL: expected caret at \(end), got \(editor.selectedRange())")
    exit(1)
  }
  editor.insertText("s", replacementRange: editor.selectedRange())
  precondition(input.stringValue == draft + "s")

  // Returning during an existing edit should preserve a mid-answer caret or selection.
  for range in [NSRange(location: 1, length: 0), NSRange(location: 0, length: 3)] {
    editor.setSelectedRange(range)
    actions.windowDidBecomeKey(becameKey)
    precondition(editor.selectedRange() == range)
  }
  exit(0)
}
