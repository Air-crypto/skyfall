import AppKit
import Foundation

@testable import SkyfallSession

@main struct ContextCheck {
    static func main() throws {
        _ = NSApplication.shared
        var passed = 0
        func check(_ ok: Bool, _ name: String) {
            guard ok else {
                print("FAIL", name)
                exit(1)
            }
            passed += 1
        }
        let file = URL(
            fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "../Fixtures/Studio"
        ).standardizedFileURL
        func load(_ path: String) -> DocumentInput? {
            guard let item = LocalFileIdentity(file.appendingPathComponent(path)), let rev = FileRevision(item)
            else { return nil }
            return DocumentInput.fromFile(rev)
        }
        let named = "Meet at South Gate at 8:25 AM on Sunday."
        let answer = Dialogue.Reply(named)
        check(MentionedSpan.find(.place, reply: answer, body: named) == "South Gate", "clock after location")
        check(MentionedSpan.find(.clock, reply: answer, body: named) == "8:25 AM", "clock after preposition")
        check(
            MentionedSpan.find(.place, reply: answer, body: named + "\nCheck South Gate.") == nil,
            "ambiguous repeated location")
        check(
            MentionedSpan.find(.clock, reply: answer, body: "Meet at South Gate at 8:35 AM.") == nil,
            "incompatible clock")
        check(
            WorkflowReasoner.fields(DocumentInput.plain(named, label: "Schedule")!).isEmpty, "do not split a clock")
        check(
            WorkflowReasoner.fields(DocumentInput.plain("Desk 2: Monday at 3:15 PM", label: "Schedule")!).first?
                .value == "Monday at 3:15 PM", "field retaining clock")
        // A bare field name should work through the same live-document
        // proof as "the field you mentioned". No stale or invented ranges.
        for (place, time) in [
            ("Sparrow Room", "8:16 AM"), ("Green Court", "12:05 PM"), ("Quay 16", "4:42 PM"), ("Room C", "6:00 PM"),
        ] {
            let doc =
                "Volunteer briefing\nMeet at " + place + " at " + time
                + ". The old location was West Arch.\nDoors open at 7:30 AM."
            let response = Dialogue.Reply("Meeting at " + place + " at " + time + ".")
            for request in [
                "Highlight the meeting place.", "Please select just the venue.",
                "Could you highlight that location?", "Select the meeting point.", "Now highlight the room.",
            ] {
                let kind = MentionedSpan.shortSelection(request)
                check(kind == .place, "short venue command")
                guard let kind else { exit(1) }
                check(MentionedSpan.find(kind, reply: response, body: doc) == place, "place from current answer")
                check(MentionedSpan.find(kind, reply: nil, body: doc) == nil, "absent answer")
                check(
                    MentionedSpan.find(kind, reply: response, body: doc + "\nReturn to " + place + ".") == nil,
                    "duplicate place")
                check(
                    MentionedSpan.find(
                        kind, reply: response, body: doc.replacingOccurrences(of: place, with: "Gallery")) == nil,
                    "changed venue")
                check(MentionedSpan.find(kind, reply: .init("West Arch"), body: doc) == nil, "old location")
            }
            for request in ["Highlight the meeting time.", "Select just that time", "Please highlight the time."] {
                let k = MentionedSpan.shortSelection(request)
                check(k == .clock, "short clock command")
                check(
                    k.flatMap { MentionedSpan.find($0, reply: response, body: doc) } == time,
                    "clock from current answer")
                check(
                    k.flatMap { MentionedSpan.find($0, reply: response, body: doc + "\nCall at " + time + ".") }
                        == nil, "duplicate time")
            }
        }
        for literal in [
            "Highlight “the meeting place”.", "Select the word venue", "Select the word time.",
            "Find the meeting place.", "Highlight the venue and email it", "Select the venue.txt", "Open the venue",
            "Select this file", "Select the venue\nand continue", "Select the next one", "Highlight all",
            "Select it", "Show the time", "Highlight that place or the time.",
        ] {
            check(MentionedSpan.shortSelection(literal) == nil, "literal or unrelated " + literal)
        }
        for (field, kind) in [
            ("contact", MentionedSpan.Role.person), ("total", .amount), ("date", .date),
            ("reference number", .identifier),
        ] {
            check(MentionedSpan.shortSelection("Highlight the " + field) == kind, "role " + field)
        }
        for (label, amount) in [
            ("Balance", "$812.00"), ("Total", "$45.50"), ("Price", "$19.99"), ("Amount", "$13.02"),
        ] {
            let body =
                "Proposal\nReference: DM-972\nPacking: $11.25\n" + label + ": " + amount + "\nDelivery day: Friday"
            let value = Dialogue.Reply(label + ": " + amount)
            for verb in ["Select the ", "Highlight the ", "Please select just the "] {
                let phrase = verb + label.lowercased() + "."
                check(MentionedSpan.editorSelection(phrase, app: "com.apple.TextEdit"), "select before doing math")
                check(
                    !MentionedSpan.editorSelection(phrase, app: "com.apple.finder"), "no editor routing in Finder")
                let kind = MentionedSpan.shortSelection(phrase)
                check(
                    kind.flatMap { MentionedSpan.find($0, reply: value, body: body) } == amount,
                    "select the exact amount")
                check(
                    kind.flatMap { MentionedSpan.find($0, reply: nil, body: body) } == nil, "no expired reference")
                check(
                    kind.flatMap { MentionedSpan.find($0, reply: value, body: body + "\nCopy: " + amount) } == nil,
                    "duplicate amounts")
            }
        }
        for q in [
            "What is the total?", "Read the balance", "Find the cheapest price", "Select everything and replace it",
            "What is my total plus tax?",
        ] {
            check(!MentionedSpan.editorSelection(q, app: "com.apple.TextEdit"), "preserve unrelated questions")
        }
        let duplicate = "Meet at West Arch at 9:35 AM.\nMeet at Cove Hall at 9:40 AM."
        check(
            MentionedSpan.find(.place, reply: .init("West Arch or Cove Hall"), body: duplicate) == nil,
            "don't infer which event")
        let fields = "Venue: Pine Barn\nLocation: Maple House"
        check(
            MentionedSpan.find(.place, reply: .init("Pine Barn and Maple House"), body: fields) == nil,
            "competing labels")
        let pdf = load("Cedar.pdf")
        check(pdf != nil, "PDF opens")
        check(pdf?.text.contains("CDR-3746") == true, "reference 1")
        check(pdf?.text.contains("Total: $528.00") == true, "amount 2")
        check(pdf?.text.contains("[Page 2]") == true, "page evidence")
        check(pdf?.scanned == false, "selectable text")
        let scan = load("Counter.png")
        print("Scan", scan?.text ?? "not extracted")
        check(scan?.scanned == true, "Vision")
        check(scan?.text.contains("WAVE-642") == true, "OCR reference")
        check(scan?.text.contains("4:20 PM") == true, "OCR time")
        check(scan?.text.contains("Bay 7") == true, "OCR location")
        let votes = DocumentInput.agreed([["Section A", "44"], ["Section A", "45"], ["Section A", "44"]])
        check(votes?.text == "Section A\n44" && votes?.uncertain == true, "majority reading")
        check(DocumentInput.agreed([["14"], ["16"]]) == nil, "no agreement")
        check(load("Juniper.txt")?.text.contains("COL-3846") == true, "UTF-8")
        check(load("Attendance.csv")?.table?.data.count == 8, "CSV")
        check(load("Notice.html") == nil, "no HTML file parsing")
        check(load("Missing.pdf") == nil, "doesn't invent files")
        check(DocumentInput.plain("secret key: something", label: "n.txt") == nil, "privacy")
        let r = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
            "skyfall-file-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: r, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: r) }
        let handoff = r.appendingPathComponent("Brief.txt")
        let phrase = "Meeting at Raven Creek at 9:15 AM.\nLower deck."
        try phrase.write(to: handoff, atomically: true, encoding: .utf8)
        func testInline(_ cmd: String) -> DocumentNavigation.InlineSelection? {
            guard let id = LocalFileIdentity(handoff),
                case .plan(let items) = LocalNavigation.route(cmd, inFinder: true), items.count == 2,
                case .item(let a) = items[0], a.hasPrefix("open "), case .item(let b) = items[1]
            else { return nil }
            return DocumentNavigation.inlineSelection(cmd, item: b, file: id)
        }
        for connector in [" and ", " and then ", ", then ", " then "] {
            for verb in ["highlight", "select"] {
                let cmd = "Open Brief.txt" + connector + verb + " Raven Creek."
                let match = testInline(cmd)
                check(match?.value == "Raven Creek", cmd)
                check(match?.matches(phrase) == true, "same revision")
                check(match?.matches(phrase + " More.") == false, "document edited")
            }
        }
        for bad in [
            "highlight Bay View", "select it", "delete Raven Creek", "highlight the venue",
            "highlight Raven Creek and delete the file", "highlight Brief.txt", "select all", "select next",
            "select it in Finder", "select the next folder", "highlight `Raven Creek`", "open Raven Creek",
            "find Raven Creek", "select Raven Creek and open it",
        ] {
            check(testInline("Open Brief.txt and " + bad) == nil, "no unverified handoff " + bad)
        }
        let matched = testInline("Open Brief.txt and highlight lower deck.")
        check(matched?.value == "Lower deck", "preserve case")
        try (phrase + "\nAlso Raven Creek.").write(to: handoff, atomically: true, encoding: .utf8)
        check(matched?.matches(phrase) == false, "changed on disk")
        check(testInline("Open Brief.txt and highlight Raven Creek.") == nil, "not unique")
        let a = r.appendingPathComponent("Plan.txt")
        try "Field exercise".write(to: a, atomically: true, encoding: .utf8)
        let rev = FileRevision(LocalFileIdentity(a)!)!
        check(DocumentInput.fromFile(rev, cancelled: { true }) == nil, "early cancel")
        check(rev.current, "unchanged")
        try "Change of plan for Friday".write(to: a, atomically: false, encoding: .utf8)
        check(!rev.current && rev.bytes() == nil, "modified")
        let b = r.appendingPathComponent("Plan 2.txt")
        try FileManager.default.createSymbolicLink(at: b, withDestinationURL: a)
        check(LocalFileIdentity(b) == nil, "alias")
        let c = r.appendingPathComponent("Plan 3.txt")
        try FileManager.default.linkItem(at: a, to: c)
        check(FileRevision(LocalFileIdentity(c)!) == nil, "multiple links")
        let x = r.appendingPathComponent("Small.txt")
        let y = r.appendingPathComponent("Large.txt")
        try "Total: $250".write(to: x, atomically: true, encoding: .utf8)
        try "Total: $500".write(to: y, atomically: true, encoding: .utf8)
        let group = [x, y].compactMap { LocalFileIdentity($0) }.compactMap { FileRevision($0) }
        let proof = SourceChoice.Proof(originals: group, selected: 0)
        check(proof.valid && proof.matches(visible: [y, x], selection: []), "unique visible candidates")
        check(!proof.matches(visible: [x], selection: []), "other comparison source not visible")
        check(!proof.matches(visible: [y, x], selection: [y.path]), "conflicting selection")
        check(!proof.matches(visible: [y, x, x], selection: [x.path]), "ambiguous row")
        check(proof.matches(visible: [x, y], selection: [x.path]), "matching selection")
        let held = r.appendingPathComponent("Unrelated.txt")
        try "Already selected".write(to: held, atomically: true, encoding: .utf8)
        let old = FileRevision(LocalFileIdentity(held)!)!
        let previous = SourceChoice.Proof(originals: group, selected: 0, initial: .one(old))
        let three = [x, held, y]
        check(previous.matches(visible: three, selection: [held.path]), "unrelated selection untouched")
        for list in [[], [x.path], [y.path], [x.path, held.path], [a.path]] {
            check(!previous.matches(visible: three, selection: Set(list)), "changed row or multi-select")
        }
        let blocked = SourceChoice.Proof(originals: group, selected: 0, initial: .one(group[1]))
        check(!blocked.matches(visible: three, selection: [y.path]), "existing conflict with other compared file")
        try "Replaced".write(to: held, atomically: true, encoding: .utf8)
        check(!previous.matches(visible: three, selection: [held.path]), "changed unrelated selection")
        try "Total: $200".write(to: y, atomically: true, encoding: .utf8)
        check(!proof.matches(visible: [y, x], selection: []) && !proof.valid, "replaced comparison source")
        print("Context checks passed:", passed)
    }
}
