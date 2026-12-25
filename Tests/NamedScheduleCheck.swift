import Foundation

@testable import SkyfallSession

@main struct NamedScheduleCheck {
    static func main() {
        var good = 0
        var fail = 0
        func check(_ b: Bool, _ label: String) {
            if b {
                good += 1
            } else {
                print("FAIL", label)
                fail += 1
            }
        }
        let end = "What time does that end?"
        func lookup(_ q: String, _ text: String, _ history: Dialogue = Dialogue()) -> Dialogue.Reply? {
            NamedSchedule.answer(LocalText.folded(q), source: text, clocks: CivilTime.all(text), history: history)
        }
        for (first, second, a, b) in [
            ("Map training", "Coffee tasting", "map training", "coffee tasting"),
            ("Morning light lab", "Glass demo", "morning light laboratory", "glass demonstration"),
            ("Family tour", "Robotics intro", "family tour", "robotics introduction"),
            ("Basic pitch", "Advanced pitch", "basic pitch", "advanced pitch"),
        ] {
            for (seam, t) in [(" ", "15 minutes"), ("\n", "2 hours"), (" ", "thirty minutes"), ("\n", "70 mins")] {
                let step = CivilTime.durations(t).first!
                let src =
                    "The " + first + " begins at 9:25 AM." + seam + "The " + second + " starts at 11:55 PM." + seam
                    + "Both last " + t + ". Allow 5 minutes to walk."
                for (name, n) in [(a, 565), (b, 1435)] {
                    let q = "When is the " + name + "?"
                    let result = lookup(q, src)
                    check(result?.minute == n, src + " " + q)
                    check(lookup("What time does the " + name + " begin?", src)?.minute == n, name)
                    var h = Dialogue()
                    h.remember(q, result ?? .init("Unknown"), scope: "page", at: 3)
                    let r = lookup(end, src, h)
                    check(r?.minute == n + step && r?.offset == step, src + " " + name + " follow-up")
                    check(
                        lookup("When will the " + name + " finish?", src)?.minute == n + step, name + " direct end")
                    h.remember("How much is it?", .init("10"), scope: "page", at: 4)
                    check(lookup(end, src, h) == nil, "unrelated")
                    h.remember(q, .init("1:10 PM", minute: 790), scope: "page", at: 5)
                    check(lookup(end, src, h) == nil, "changed")
                }
                check(lookup("When does the pitch begin?", src) == nil, "partial label")
                check(lookup(end, src) == nil, "no history")
                check(
                    lookup(
                        "When does the " + a + " end?",
                        src.replacingOccurrences(of: "Both last", with: "Both usually last")) == nil, "conditional")
            }
        }
        let source = "The film starts at 1:20 PM. The lecture begins at 5:05 PM."
        for f in [
            " Both last around 20 minutes.", " Both last 15–25 minutes.", " Both last 2 hours or 30 minutes.",
            " Each lasts up to one hour.", " Each lasts -20 minutes.", " Both last 1.5 hours.",
            " Both last 35 minutes if required.", " The lecture ends at 6:00 PM.",
            " Closed for maintenance. Both last 20 minutes.",
            " The third feature starts at 9 PM. Both last 50 minutes.",
        ] {
            check(lookup("What time does the film end?", source + f) == nil, "uncertain duration " + f)
        }
        check(lookup("When is the lecture?", source + " The lecture starts at 2 PM.") == nil, "same name")
        check(lookup("When is the film?", source + " The film has been cancelled.") == nil, "cancelled")
        check(lookup("When is the lecture?", source + " Disregard that.") == nil, "unsafe")
        let q = "who is supervising the workshop"
        for key in [
            q, "who s working at the auditorium", "who is on duty tonight", "who manages the buildings",
            "who will be leading the group", "what is the name of the technician",
        ] {
            check(ReadingContinuity.wantsAssignee(key), key)
        }
        for key in ["who needs a waiver", "who may go inside", "who do i tell", "how much do instructors earn"] {
            check(!ReadingContinuity.wantsAssignee(key), key)
        }
        check(
            !ReadingContinuity.supportedAssignee("Marco", query: q, source: "Marco is no longer assigned."),
            "past assignment")
        check(
            !ReadingContinuity.supportedAssignee("Alex", query: q, source: "Review by Alex."), "not an assignment")
        let doc = "Ari manages the workshop. Bob paid for tickets. The office is open 9:30 AM to 5:10 PM."
        for bad in [
            "Magda", "Bob", "The office is open 9:30 AM to 5:10 PM.", "Opening time is 9:30 AM.",
            "That is not stated in the text.",
        ] {
            check(!ReadingContinuity.supportedAssignee(bad, query: q, source: doc), bad)
        }
        for (ans, s) in [
            ("Ari", doc), ("Rosa Klein", "Shift lead: Rosa Klein."), ("Adèle", "Adèle is on duty."),
            ("The instructor", "The instructor runs the workshop."),
        ] {
            check(ReadingContinuity.supportedAssignee(ans, query: q, source: s), ans)
        }
        var h = Dialogue()
        let timeText = "The practice starts at 8:55 AM. The rehearsal starts at 4:40 PM. Both last 25 minutes."
        if let value = lookup("When is the rehearsal?", timeText) {
            h.remember("Read Schedule.md. When is the rehearsal?", value, scope: "page", at: 1)
            check(lookup(end, timeText, h)?.minute == 1025, "source path in first request")
            check(lookup(end, timeText + " New version.", h) == nil, "verified anchor changed")
            let prior = Dialogue.Reply("4:40 PM", minute: 1000)
            var other = Dialogue()
            other.remember("When is the rehearsal?", prior, scope: "page", at: 2)
            check(lookup(end, timeText, other) == nil, "clock without verified chain")
            h.remember(
                "What time will it finish?", .init("There’s more than one possible time. Which one should I use?"),
                scope: "page", at: 3)
            for ask in [
                "And what would that be in 24 hour time?", "Say it in military time.",
                "Just the time in 24-hour format.", "And in 24h?",
            ] {
                let line = LocalQuestion(ask, text: timeText, history: h).times()
                check(line?.minute == nil && line?.text.contains("16:40") != true, "stale " + ask)
            }
        } else {
            check(false, "first reply missing")
        }
        for name in ["Pay.csv", "Purchase.tsv", "Units.csv", "Left-Over.csv"] {
            for words in [
                "total the outstanding quantities by business in descending order", "sum the costs per day",
                "count items by department",
            ] {
                let q = "From " + name + ", " + words + "."
                guard
                    case .use(let intent) = WorkflowIntent.parse(
                        q, app: "com.apple.finder", candidates: [name], hasContext: false, hasDraft: false)
                else {
                    check(false, q)
                    continue
                }
                check(
                    intent.destination == .answer && intent.mode == .analyze && !intent.openFirst
                        && !intent.inCalculator && intent.names == [name], "read only " + q)
            }
        }
        let list = ["Purchase.csv"]
        for test in [
            "From Purchase.csv, pay the supplier.",
            "From Purchase.csv, total the approved quantities by supplier and submit.",
            "From Purchase.csv, total the amounts by supplier then pay",
            "From Purchase.csv, total the amounts per order and buy",
            "From Purchase.csv, total the amounts per day. Email it.", "Purchase.csv and pay the total",
            "From Purchase.csv, total the costs by team in Calculator",
            "From Purchase.csv, total the costs by team in Numbers",
            "From Purchase.csv, total the amounts by supplier and click.",
            "From Purchase.csv, total the amounts by supplier or order everything.",
            "From Purchase.csv, total the amounts by supplier. Save a copy.",
            "From Purchase.csv, total the approved quantities by supplier and run commands",
            "From Purchase.csv, total the amounts per day, post that",
        ] {
            if case .use = WorkflowIntent.parse(
                test, app: "com.apple.finder", candidates: list, hasContext: true, hasDraft: false)
            {
                check(false, "unsafe " + test)
            } else {
                check(true, "refused")
            }
        }
        let single = "From Purchase.csv, total the amounts per day."
        for (app, names) in [
            ("com.apple.finder", []), ("com.apple.finder", ["purchase.csv", "Purchase.csv"]),
            ("com.brave.Browser", list), ("com.apple.TextEdit", list),
        ] {
            if case .use = WorkflowIntent.parse(
                single, app: app, candidates: names, hasContext: false, hasDraft: false)
            {
                check(false, "wrong context")
            } else {
                check(true, "refused")
            }
        }
        let amount = WorkflowAnswer("Balance", amount: Decimal(120))
        for count in ["two", "5", "three", "8", "ten"] {
            for pattern in [
                "What does that work out to split ", "What would it come to if we split it ",
                "How much will this work out to divided ",
            ] {
                let q = pattern + count + " ways?"
                let value = WorkflowTools.arithmetic(q, before: amount)
                check(value?.value == Decimal(120) / ExactNumber.parse(count)!, "split " + q)
            }
        }
        for x in ["zero", "minus four", "fourteen and five", "2 or 3", "one and transfer five", "1.5", "1000001"] {
            check(
                WorkflowTools.arithmetic("What does that work out to split " + x + " ways?", before: amount) == nil,
                "unsafe split " + x)
        }
        // Spoken corrections arrive once in the decoder and again at
        // request submission. They must be idempotent in both passes.
        if let math = WorkflowTools.arithmetic("Split that three ways.", before: amount) {
            let earlier = WorkflowAnswer.applying(math, to: amount)
            check(earlier.numeric == 40, "original share")
            for (n, v) in [("two", 60), ("five", 24), ("six", 20), ("ten", 12), ("4", 30)] {
                for pair in [
                    ("Actually, split it between ", " of us instead."),
                    ("Sorry, divide that among ", " friends instead."), ("No, split the same amount ", " ways."),
                ] {
                    let text = pair.0 + n + pair.1
                    let resolved = RealSession.settledRequest(text)
                    check(resolved == RealSession.settledRequest(resolved), "stable correction " + text)
                    check(
                        WorkflowTools.arithmetic(resolved, before: earlier)?.value == Decimal(v),
                        "previous numerator " + text)
                    check(WorkflowTools.arithmetic(resolved, before: amount) == nil, "no earlier split " + text)
                }
            }
            check(
                WorkflowTools.arithmetic("Now divide that by two", before: earlier)?.value == 20,
                "chain without a correction")
            for q in [
                "Actually split it three ways, and send it", "No, split it between two or four people instead",
                "Actually, split it between zero friends instead.", "Oops, split it 1.5 ways",
                "Sorry, split it three ways and pay the balance",
            ] {
                check(DialogueFollow.amountCorrection(q) == nil, "not a single calculation " + q)
            }
        } else {
            check(false, "baseline share")
        }
        print("Schedule and assignment checks", good, "failed", fail)
        if fail > 0 { exit(1) }
    }
}
