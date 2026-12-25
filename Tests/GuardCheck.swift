import Foundation

@testable import SkyfallCore
@testable import SkyfallSession

@main struct GuardCheck {
    static func main() throws {
        var checks = 0
        var failures = 0
        func check(_ ok: Bool, _ name: String) {
            checks += 1
            if !ok {
                failures += 1
                print("FAIL", name)
            }
        }
        for (task, want) in [
            (
                "Open Bench notes.txt and tell me the pickup code.",
                ["open bench notes.txt", "tell me the pickup code"]
            ),
            (
                "Open the results file, compare the two runs and tell me which had fewer lost packets.",
                ["open results", "compare the two runs and tell me which had fewer lost packets"]
            ),
            (
                "Open the file named Bench notes dot txt then read me the pickup code.",
                ["open the file named bench notes dot txt", "read me the pickup code"]
            ),
            (
                "Open the folder called Meeting prep then open Agenda.txt then summarize it.",
                ["open the folder called meeting prep", "open agenda.txt", "summarize it"]
            ),
            ("Go to Downloads and open Plan.txt.", ["open downloads", "open plan.txt"]),
            ("Open Calcium and Iron.txt", ["open calcium and iron.txt"]),
            ("Double-click the report file.", ["open report"]),
            ("Open that one", ["open it"]),
            ("Select Results.txt", ["select results.txt"]),
            ("Now open the file", ["open it"]),
            (
                "Find the agenda, then open it and tell me who is attending",
                ["find the agenda", "open it", "tell me who is attending"]
            ),
            (
                "In Finder, switch to list view, find Results.txt then open it and tell me how many packets arrived in the morning.",
                ["list", "find results.txt", "open it", "tell me how many packets arrived in the morning"]
            ),
        ] {
            let route = LocalNavigation.route(task, inFinder: true)
            guard case .plan(let p) = route else {
                check(false, task + String(describing: route))
                continue
            }
            let actual = p.map { step -> String in
                switch step {
                case .read(let s), .item(let s), .view(let s): return s
                case .finder: return "finder"
                }
            }
            check(actual == want, task + actual.description)
        }
        for action in [
            "Open Harbor plan.txt and tell me when we should start loading to finish by launch.",
            "Open the note and tell me when to leave by train.",
            "Open the file and summarize what to do before the event.",
        ] {
            let route = LocalNavigation.route(action, inFinder: true)
            if case .plan(let steps) = route { check(steps.count == 2, action) } else { check(false, action) }
        }
        for raw in [
            "Delete it", "send the document to everyone", "paste it", "open Books", "type hi", "switch to Notes",
            "close the window", "install it", "move the file", "run it",
        ] {
            let input = "Open Report.txt and tell me the total, then " + raw
            let plan = LocalNavigation.route(input, inFinder: true)
            check(plan == .decline, input + " " + String(describing: plan))
        }
        let notes = AppRef(bundleId: "com.apple.Notes", name: "Notes")
        let calc = AppRef(bundleId: "com.apple.calculator", name: "Calculator")
        let calendar = AppRef(bundleId: "com.apple.iCal", name: "Calendar")
        for request in [
            "open my calendar", "Open up my Calendar app for me.", "Could you pull up my calendar, please?",
            "Launch the Calendar application", "Can you please open my calendar?",
        ] {
            check(PersonalIntent.names(calendar, in: request), request)
        }
        for request in [
            "Open my Calendar.txt", "open my Calendar dot pdf", "open my calendar folder",
            "open my calendar file in Finder", "Open my calendar and erase it", "open my calendar invite",
            "I asked him to open my calendar", "read my Calendar", "open my cal",
        ] {
            check(PersonalIntent.app(request) == nil, "no implicit app " + request)
        }
        check(OwnerRequest.withoutAddress("Hey Skyfall, open Calendar.") == "open Calendar.", "addressed")
        check(OwnerRequest.withoutAddress("Type Skyfall, open Calendar.") == "Type Skyfall, open Calendar.",
              "literal text")
        for request in [
            "Open Bench notes.txt and tell me the pickup code.", "Open the file named Notes", "Find Notes on disk",
            "tell me about Notes", "Press Command O", "Switch to Bench Notes", "Open Notes.txt", "Read my Notes",
            "Show notes in this document", "Open Notes.html", "open the folder Notes",
        ] {
            check(!PersonalIntent.names(notes, in: request), request)
        }
        for request in [
            "Open Calculator", "Open Calculator and add 5 and 4", "Switch to Calculator",
            "please launch the Calculator app", "bring up calculator",
        ] {
            check(PersonalIntent.names(calc, in: request), request)
        }
        for ask in [
            "What time?", "Rewrite this in 3 bullets.", "Repeat that", "Can you summarize this?",
            "And in the morning?", "Give me one sentence with all the details.", "What about the second run?",
            "Just the code this time.", "Tell me which file I should open.", "Remind me what you just said",
            "Do the same for the other one.", "How would I open a file?", "Draft a sentence asking Pat to check.",
            "Write an email about the list.", "List my action items.", "Turn the above into a message.",
            "What should I click next?", "And in 24-hour format?", "Say that again", "One sentence please",
            "What's on screen?", "Do I need to install this?", "What is missing?",
            "How does this differ from the previous answer?", "Can you make it more formal?", "Walk me through it.",
            "Make a concise handoff for tomorrow", "Create a three point list with the facts.",
            "Prepare a short briefing about the schedule", "Give me a compact table.", "Generate a polite reply.",
            "Put together an agenda.", "Write a two sentence summary", "Build a step by step plan.",
        ] {
            check(PersonalIntent.contextual(ask), ask)
        }
        for s in [
            "Click the button", "Press Command O", "Open Safari", "Show me the report", "Open that one",
            "Go to Downloads", "Double-click the selected file", "Switch to list view", "Type a sentence",
            "Go back", "Find the file", "Delete the item", "Mute the sound",
        ] {
            check(!PersonalIntent.contextual(s), s)
        }
        for s in [
            "What is the password?", "My API key", "one time password", "passphrase", "Verification code", "2FA",
            "credit card", "access token", "recovery code", "secret key",
        ] { check(!Dialogue.safeForMemory(s), s) }
        for q in [
            "Which three files are in this folder?", "List the files in this folder.", "Show me the files",
            "What items do you see?", "What files are here?",
        ] { check(FinderDialogue.listRequest(q), q) }
        for (q, n) in [
            ("Open the second one", 1), ("Choose the first file", 0), ("Select the third", 2),
            ("Open item number 2", 1), ("Find the last one", -1),
        ] { check(FinderDialogue.ordinal(q)?.index == n, q) }
        for (task, expected) in [
            (
                "Open TextEdit and create a new document then type Morning checklist.",
                PersonalTextTask.Plan.newDocument("Morning checklist.")
            ),
            (
                "Open TextEdit, start a new blank document and write “Green sensor check”",
                .newDocument("Green sensor check")
            ),
            ("Create a new document and type Harbor review.", .newDocument("Harbor review.")),
            ("New document", .newDocument(nil)),
            ("Find the phrase spare battery pack in this document", .locate("spare battery pack", nil)),
            ("Select “pickup code”", .locate("pickup code", nil)),
            (
                "Find the word cabinet then tell me where the battery is",
                .locate("cabinet", "tell me where the battery is")
            ),
            ("Create a new document and type that", .refuse),
            ("Create a new document and save it", .refuse),
            ("Create a new document and type hello then send it", .refuse),
            ("Create a new document and type my password", .refuse),
            ("Create a new document and write a letter", .refuse),
            ("Open Notes and make a new note", .unrelated),
            ("Select all", .unrelated),
            ("Find valve then delete it", .refuse),
            ("Open Finder and select Bench notes.txt", .unrelated),
            (
                "Open TextEdit and create a new document and type “Skyfall local scratch 407”",
                .newDocument("Skyfall local scratch 407")
            ),
        ] {
            let got = PersonalTextTask.parse(task, inEditor: true)
            check(got == expected, task + " => " + String(describing: got))
        }
        check(
            PersonalTextTask.locate("cafe", in: "🌲 café cup") == NSRange(location: 3, length: 4),
            "Unicode search range")
        check(PersonalTextTask.locate("absent", in: "nothing here") == nil, "no ghost match")
        let tmp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(
            UUID().uuidString)
        let fs = FileManager.default
        try fs.createDirectory(at: tmp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fs.removeItem(at: tmp) }
        let drafts = tmp.appendingPathComponent(LocalDraft.folder)
        let elsewhere = tmp.appendingPathComponent("other")
        try fs.createDirectory(
            at: elsewhere, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fs.createSymbolicLink(at: drafts, withDestinationURL: elsewhere)
        check(LocalDraft.create(in: tmp) == nil, "no symlink draft root")
        try fs.removeItem(at: drafts)
        check(try fs.contentsOfDirectory(atPath: elsewhere.path).isEmpty, "link target untouched")
        try fs.createDirectory(
            at: drafts, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755])
        check(LocalDraft.create(in: tmp) == nil, "no shared draft root")
        try fs.setAttributes([.posixPermissions: 0o700], ofItemAtPath: drafts.path)
        let file = LocalDraft.create(in: tmp)
        check(file?.unchanged == true, "private draft created")
        if let file {
            check(
                file.file.pathExtension == "txt" && file.file.deletingLastPathComponent().path == drafts.path,
                "only local txt")
            let attrs = try fs.attributesOfItem(atPath: file.file.path)
            check(
                (attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600
                    && (attrs[.size] as? NSNumber)?.intValue == 0, "empty private file")
            let another = LocalDraft.create(in: tmp)
            check(another != nil && another != file && file.unchanged, "no overwrite")
        }
        for (s, r) in [
            ("Go back to the folder", DocumentNavigation.Route.reveal),
            ("Can you show this file in Finder?", .reveal),
            ("Reveal this document in Finder", .reveal),
            ("Open the folder containing this file.", .reveal),
            ("Return to the folder and list the files", .list),
            ("Go back to the folder and open Plan.txt", .open("plan.txt", nil)),
            (
                "Open the file named Plan dot txt in the same folder and tell me who's presenting.",
                .open("plan.txt", "tell me who's presenting")
            ),
            ("Open travel and meals.txt and summarize it", .open("travel and meals.txt", "summarize it")),
            ("Open the same one", .unrelated),
            ("Find Report.txt", .select("report.txt")),
            ("Do the same for Plan.txt", .repeatQuestion("plan.txt")),
            ("Now do that with Some other dot txt", .repeatQuestion("some other.txt")),
            ("What about schedule.csv?", .repeatQuestion("schedule.csv")),
            ("What about the afternoon?", .unrelated),
            ("Go back to the folder and delete that", .decline),
            ("Open ../Other.txt", .decline),
            ("Open Plan.txt and email it", .decline),
            ("Do the same for Plan.txt and send it", .decline),
            ("Open report.txt then open another.txt", .decline),
            ("Open Report.txt and tell me the code and then launch Mail", .decline),
            ("Open Report.app", .decline),
            ("Open Calculator", .unrelated),
            ("Tell me about Report.txt", .unrelated),
            ("Select the word pressure", .unrelated),
        ] {
            let x = DocumentNavigation.parse(s)
            check(x == r, s + " " + String(describing: x))
        }
        check(DocumentNavigation.repeatable("What is the code?"), "repeat question on next file")
        for s in [
            "Repeat that", "Just the code this time", "Delete the item", "What is my password?",
            "What did you just say?", "And the next one?", "Tell me the code then send it",
        ] {
            check(!DocumentNavigation.repeatable(s), "never copy this into next action " + s)
        }
        let picked = Dialogue.Reply("The code is BIRCH-487.", code: "BIRCH-487")
        check(
            DocumentNavigation.exactSpan(picked, in: "The code is BIRCH-487.") == "BIRCH-487", "locate exact code")
        check(DocumentNavigation.exactSpan(picked, in: "BIRCH-487 or BIRCH-487") == nil, "no duplicate span")
        check(DocumentNavigation.exactSpan(picked, in: "unrelated") == nil, "no selection without span")
        for q in [
            "What should I check next?", "What about the second run?", "What is the room?", "Make it shorter",
            "Give me the code", "Just the number", "Who is responsible?", "And tomorrow?",
        ] {
            check(DialogueFollow.safeQuestion(q), q)
        }
        for q in [
            "Open Calculator", "Buy the passes", "Tell me the code then send it", "What's my password?",
            "Delete it", "Click the first link", "Yes", "Submit", "Select the second file", "Clear my conversation",
            "What should I type?", "Why don't you open Mail?",
        ] {
            check(!DialogueFollow.safeQuestion(q), q)
        }
        for q in ["Open it", "Now open it.", "Open that one", "Please open that file."] {
            check(DialogueFollow.justOpen(q), q)
        }
        for q in [
            "open it then send it", "please open my email", "open the second one", "open", "yes",
            "open that and quit",
        ] { check(!DialogueFollow.justOpen(q), q) }
        for q in [
            "Open", "Open the", "Press command", "Multiply twelve by", "Find the document named", "Select a",
            "give me", "open Calculator and then",
        ] { check(DialogueFollow.unfinished(q), q) }
        for q in [
            "Open Calculator", "Tell me what the selected word is.", "And in the morning?",
            "Multiply twelve by four", "Open it.", "Go to Desktop", "Tell me the reservation code.",
            "Actually make that twenty dollars instead.",
        ] { check(!DialogueFollow.unfinished(q), q) }
        let v = PersonalSurface(TargetInfo(appName: "TextEdit", pid: 0, location: "Test"), fixture: true)
        let pending = DialogueFollow(intent: .read(v, "doc"), words: "Repeat that", at: 10, epoch: 0)
        check(
            pending.viable(20, epoch: 0) && !pending.viable(20, epoch: 1) && !pending.viable(22.1, epoch: 0),
            "bounded pending question")
        for phrase in [
            "Open my local drafts", "Show Skyfall drafts in Finder",
            "Go to my Skyfall Personal local drafts folder",
        ] { check(PersonalDrafts.request(phrase), phrase) }
        for phrase in [
            "Open my drafts", "Show Mail drafts", "Open the drafts folder", "Open local drafts and send them",
            "Open my local drafts.txt",
        ] { check(!PersonalDrafts.request(phrase), phrase) }
        var d = Dialogue()
        for i in 1...20 { d.remember("q\(i)", .init("a\(i)"), scope: "same", at: Double(i)) }
        check(d.turns.count == 8 && d.turns.first?.question == "q13", "eight-turn bound")
        d.observe("same", at: 321)
        check(d.turns.isEmpty, "inactivity")
        d.remember("q", .init("v"), scope: "a", at: 322)
        d.observe("b", at: 323)
        check(d.last == nil, "different scope")
        d.remember("q", .init("v"), scope: "a", at: 322)
        d.observe("a", at: 300)
        check(d.last == nil, "clock reversal")
        for bad in ["x=1", "23+17", "Current 5", "2.5.0", "Error", "NaN", "3\t4", "1e5", "1,2,3", "1+2=3"] {
            check(LocalDisplay.decode(bad) == nil, bad)
        }
        for (s, n) in [("95", 95), ("StandardInputView;value:225", 225), ("1,234", 1234), ("−3", -3)] {
            check(LocalDisplay.decode(s) == Decimal(n), s)
        }
        print("Guard checks", checks - failures, "of", checks)
        if failures > 0 { exit(1) }
    }
}
