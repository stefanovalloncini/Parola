import Testing
@testable import ParolaCore

@Suite("Tasks the parts of a recording repeat")
struct RepeatedTasksTests {
    @Test("the same task is kept once, in its fuller words, with the name and the date of either")
    func mergesRepeats() {
        #expect(RepeatedTasks.merged([
            "Fix the flaky test first thing", "Split translation into smaller tickets", "fix the flaky test in the recording suite first thing.",
        ]) == ["fix the flaky test in the recording suite first thing.", "Split translation into smaller tickets"])
        #expect(RepeatedTasks.merged([
            "Proporre l'installazione di una rastrelliera per le biciclette", "Proporre l'installazione della rastrelliera per le biciclette.",
        ]) == ["Proporre l'installazione di una rastrelliera per le biciclette"])
        #expect(RepeatedTasks.merged(["Anna: send the budget", "Send the budget (Friday)"]) == ["Anna: send the budget (Friday)"])
    }

    @Test("two different tasks both stay", arguments: [
        ["Call Anna", "Call Marco"], ["Anna: call the supplier", "Marco: call the supplier"], ["Send the budget (Friday)", "Send the budget (Monday)"],
        ["Send the report", "Send the report to Marco"], ["Avvisare il maestro", "Avvisare la maestra"],
        ["Order chairs for room 2", "Order chairs for room 3"], ["Send the signed contract today", "Send the signed contract without the annex today"],
        ["Ask Marco to call Anna", "Ask Anna to call Marco"], ["Fix the crash report window", "Fix the crash report window and write a test"],
        ["Check the final budget", "Send the check for the final budget"],
    ])
    func keepsDifferentTasks(_ tasks: [String]) {
        #expect(RepeatedTasks.merged(tasks) == tasks)
    }
}
