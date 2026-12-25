import Foundation

@testable import SkyfallSession

@main struct ReferenceCheck {
    static func main() throws {
        var checks = 0
        var errors = 0
        func check(_ ok: Bool, _ label: String) {
            checks += 1
            if !ok {
                print("FAIL", label)
                errors += 1
            }
        }
        for thing in ["the file Agenda.txt", "the folder Workshop", "Notes.md", "Tasks.pdf"] {
            for ending in [" without opening it", ", but don't open it", ", do not open the file"] {
                let line = "Please select " + thing + " in Finder" + ending + "."
                let route = LocalNavigation.route(line, inFinder: true)
                guard case .plan([.item("select " + thing.lowercased())]) = route else {
                    check(false, line + " " + String(describing: route))
                    continue
                }
                check(true, line)
            }
        }
        let original = "Project lead: Carol Lin\nTraining coordinator: Lee Ray\nTeam manager: Johanna Eden"
        for (label, name) in [
            ("project lead", "Carol Lin"), ("training coordinator", "Lee Ray"), ("team manager", "Johanna Eden"),
        ] {
            let mention = MentionedSpan.role("Show me the name of the \(label) you found.")
            check(mention != nil, label)
            if let mention {
                check(
                    MentionedSpan.find(mention, reply: .init("It's \(name)."), body: original) == name,
                    label + " previous mention")
                check(
                    MentionedSpan.find(mention, reply: .init("Other"), body: original) == nil,
                    label + " not mentioned")
                check(
                    MentionedSpan.find(mention, reply: .init(name), body: original + "\nThe trainer is " + name)
                        == nil, label + " duplicate")
            }
        }
        let role = MentionedSpan.role("Select the name of the project lead you just mentioned.")
        check(
            role.flatMap { MentionedSpan.find($0, reply: .init("Lee Ray"), body: original) } == nil,
            "protect wrong role")
        check(SourceChoice.mention("Open the option that matches all the constraints.") == .qualified, "winner")
        check(
            SourceChoice.mention("Open the option that matches all the constraints and buy it.") == nil, "compound")
        let title = WorkflowIntent.edit(
            "Add the heading “Stock check” above the list of five inventory tasks in my TextEdit draft.")
        check(title == .prepend("Stock check"), "title")
        check(WorkflowIntent.back("return us to the source") != nil, "go back")
        for role in ["applicant", "volunteer", "visitor", "student"] {
            let one = "As a new \(role) from Wales, you must have a photo badge."
            let many = "New \(role)s from Wales must have a photo badge."
            check(FollowupText.checklistKey(one) == FollowupText.checklistKey(many), "checklist " + role)
            for pair in [
                ("must", "must not"), ("photo", "library"), ("Wales", "Scotland"), ("a photo", "two photo"),
            ] {
                check(
                    FollowupText.checklistKey(one)
                        != FollowupText.checklistKey(many.replacingOccurrences(of: pair.0, with: pair.1)),
                    role + " " + pair.0)
            }
        }
        for pair in [
            ("Send $4.", "Send £4."), ("ETA 10:10.", "ETA 10:11."), ("Label X-23", "Label X23"),
            ("05:00 UTC", "05:00 GMT"), ("Value −8", "Value 8"),
        ] {
            check(FollowupText.checklistKey(pair.0) != FollowupText.checklistKey(pair.1), pair.0)
        }
        let source = "Returns at the shop.\nOpening hours: 7 AM to 7 PM. Weekend hours: 11 AM to noon."
        for q in ["Can I return a toy when it rains?", "Check if I can return my order when they're closed."] {
            check(LocalQuestion(q, text: source, history: Dialogue()).times() == nil, q)
        }
        for i in 1...12 {
            let source =
                "The new dinner is at 8:00 PM. Allow \(i) minutes to cook and 21 minutes to plate before it.\nThe other dinner is at 9:45 PM. Cleanup takes 7 minutes."
            let q = "When should I start cooking and plating if they happen one after another?"
            let saved = Dialogue.Reply("Dinner is at 8 PM.")
            let value = try? SequentialTiming.start(q, text: source, previous: saved)
            check(value?.reply.minute == 1179 - i, "consecutive " + String(i))
            let wrong = try? SequentialTiming.start(q, text: source, previous: .init("Dinner is at 4 PM."))
            check(wrong == nil, "wrong anchor")
            for term in ["or", "and optionally", "and maybe", "or even"] {
                let s = source.replacingOccurrences(of: " and 21", with: " " + term + " 21")
                check((try? SequentialTiming.start(q, text: s, previous: saved)) == nil, "exclude " + term)
            }
            let sheet = Rows(
                headers: ["ID", "Branch", "Spent", "Planned"],
                data: [["X", "A", "\(2*i)", "\(i)"], ["Y", "B", "50", "50"], ["Z", "C", "1", "45"]])
            let analysis = RowAnalysis(sheet)
            let text = try? analysis.solve("Which branches spent more than planned and by how much?")
            check(text?.number == Decimal(i) && text?.rows.data.first?.first == "A", "variance")
        }
        print("Reference checks", checks, "failures", errors)
        if errors > 0 { exit(1) }
    }
}
