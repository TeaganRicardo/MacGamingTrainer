"""Exercise native text-field teardown without opening or activating a window."""

MGT_PLATFORM = "macos"

import os
from pathlib import Path
import tempfile

from macos_fixture_policy import launch_fixture
from swift_test_compiler import compile_swift_test

ROOT = Path(__file__).resolve().parents[1]

HARNESS = r"""
import AppKit
import SwiftUI

@main struct TextFieldLifecycle {
    @MainActor static func main() {
        _ = NSApplication.shared

        var text = "observed"
        var focused: String?
        var editingChanges: [Bool] = []
        var commits = 0
        var dismantling = false
        let trackEditing = TrainerTextField.editingTracker(Binding(get: { focused }, set: { focused = $0 }),
                                                          equals: "shared-key")
        let field = TrainerTextField(
            title: "Lifecycle fixture",
            text: Binding(get: { text }, set: { text = $0 }),
            onEditingChanged: { editing in
                precondition(!dismantling, "teardown synchronously notified its editing owner")
                trackEditing(editing)
                editingChanges.append(editing)
            },
            onCommit: { completion in
                commits += 1
                return completion.text
            }
        )

        let old = field.makeCoordinator()
        let oldView = NSTextField(string: "abandoned")
        oldView.delegate = old
        old.begin()
        dismantling = true
        TrainerTextField.dismantleNSView(oldView, coordinator: old)
        TrainerTextField.dismantleNSView(oldView, coordinator: old)
        dismantling = false
        precondition(old.edit == nil && oldView.delegate == nil && editingChanges == [true] && commits == 0,
                     "teardown committed or synchronously notified its abandoned edit")

        // A replacement can take focus before the old end notification is drained.
        let replacement = field.makeCoordinator()
        let replacementView = NSTextField(string: "completed")
        replacementView.delegate = replacement
        replacement.begin()
        precondition(editingChanges == [true, false, true] && focused == "shared-key",
                     "the previous edit did not end before the replacement began")
        drainMainQueue()
        precondition(editingChanges == [true, false, true] && focused == "shared-key" && commits == 0,
                     "a delayed old end cleared the replacement's focus or duplicated an end")
        replacement.controlTextDidEndEditing(
            Notification(name: NSControl.textDidEndEditingNotification, object: replacementView))
        precondition(editingChanges == [true, false, true, false] && focused == nil && commits == 1 && text == "completed",
                     "normal completion must notify the editing owner synchronously")

        let removed = field.makeCoordinator()
        let removedView = NSTextField()
        removedView.delegate = removed
        removed.begin()
        dismantling = true
        TrainerTextField.dismantleNSView(removedView, coordinator: removed)
        dismantling = false
        precondition(focused == "shared-key", "teardown ended editing before leaving SwiftUI's update")
        drainMainQueue()
        precondition(focused == nil && editingChanges == [true, false, true, false, true, false] && commits == 1,
                     "a removed editor retained focus or delivered an extra notification")
    }

    @MainActor static func drainMainQueue() {
        var drained = false
        DispatchQueue.main.async { drained = true }
        while !drained {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
        }
    }
}
"""

with tempfile.TemporaryDirectory(prefix="mgt-text-field-lifecycle-") as temporary:
    folder = Path(temporary)
    fixture_home = folder / "home"
    fixture_home.mkdir()
    source = folder / "TextFieldLifecycle.swift"
    binary = folder / "text-field-lifecycle"
    source.write_text(HARNESS, encoding="utf-8")
    compile_swift_test(harness_sources=[source], output=binary, cwd=ROOT)
    environment = {**os.environ, "HOME": str(fixture_home), "CFFIXED_USER_HOME": str(fixture_home)}
    launch_fixture([str(binary)], journey="native.trainer_text_field_lifecycle", provisional=True,
                   cwd=folder, env=environment, check=True)

print("trainer_text_field_lifecycle_ok")
