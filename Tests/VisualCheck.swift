import Foundation
@testable import SkyfallSession

@main struct VisualCheck {
    static func main() {
        var n = 0
        func check(_ match: Bool, _ words: String) {
            if !match { print("Failed:",words); exit(1) }
            n += 1
        }
        func card(_ words: String) -> VisualAnswer? { VisualAnswer.parse(words) }

        // Feed natural phrases through the same segmentation and request
        // gates as the microphone. No live audio or GUI is needed here.
        for phrase in ["Inside the VM design a circuit board", "Review the latest project estimates",
            "Could we assemble a reading list", "Pull up the notes", "Using the browser, look for a canoe",
            "In the spreadsheet, sort the third column", "Show me a photograph of the ocean",
            "Design an enclosure", "Look for a new microphone"] {
            check(VisualAnswer.activityCandidate(phrase) && VisualAnswer.previewCandidate(phrase),
                  "early visual work " + phrase)
        }
        for phrase in ["In the office we review the report", "I look at this every day",
            "She said open the browser", "On our trip we found a shell", "Using it was fine",
            "In the spreadsheet I could sort that", "In Paris we should look for coffee"] {
            check(!VisualAnswer.activityCandidate(phrase),"no passive work prompt " + phrase)
        }
        let spoken = [
            "how far is it from Tokyo to Paris", "Tokyo to Paris",
            "how far is it from San Francisco to New York",
            "what time is it in Tokyo?", "how far is Tokyo from Paris", "how far is Seattle from Miami",
            "what is the distance between London and New York", "how far is Tokyo",
            "can you plot sine of x times cosine of y", "plot x squared plus y squared",
            "please draw me a fox", "draw a rocket", "sketch a panda", "show me the color blue",
            "show me sunset orange, but darker", "split a $184 dinner between four people with a twenty percent tip",
            "split one hundred and eighty four dollars between four people with a twenty percent tip",
            "split $75 between 3 with 20% tip", "split 250 dollars five ways with a 20% tip"
        ]
        for text in spoken {
            var tasks = SpokenTasks()
            let final = tasks.consume(text,final: true,live: true) ?? []
            check(final.count == 1, "one question " + text)
            let words = NaturalRequest.normalize(final[0])
            check(OwnerRequest.directed(words), "directed " + words)
            check(card(words) != nil || VisualBrief.subject(words) != nil, "visual " + words)
            check(ClockRequest(words) != nil || RealSession.selfContainedAnswer(words, in: "com.apple.finder") != nil,
                "local text fallback " + words)
        }
        func preview(_ text: String) -> VisualAnswer? { VisualAnswer.parse(text,preview:true) }
        for text in ["how far","how far is it","how far is it from","what's the distance between"] {
            check(VisualAnswer.previewCandidate(text) && preview(text) == .earth,"earth before city " + text)
            check(card(text) == nil,"partial only " + text)
        }
        for text in ["Tokyo","Tokyo to","how far is it from Tokyo to Pa","how far is it from Tokyo, to",
                     "what's the distance between Tokyo and"] {
            check(VisualAnswer.previewCandidate(text) && preview(text) == card("how far is Tokyo"),"origin " + text)
        }
        for text in ["Tokyo to Paris","Tokyo to London, actually, Paris","how far is it from Tokyo, to Paris?",
                     "how far is it from Tokyo, um, to Paris","what's the distance between Tokyo and Paris"] {
            check(card(text) == card("how far is Paris from Tokyo"),"same ordered route " + text)
        }
        for text in ["how far is it from Tokyo to P","Tokyo","Tokyo to","split $120","from Tokyo",
                     "search for Tokyo to Paris","Tokyo to Paris then open mail","Tokyo to Paris never mind"] {
            check(card(text) == nil,"do not submit " + text)
        }
        check(preview("split $120 between") == .subtotal("$120"),"amount before split count")
        check(card("how far is it from Portland to New York") == nil,"two cities in the same country stay ambiguous")
        check(card("San Francisco to New York")?.labels().1.contains("United States") == true,"qualify inferred location")
        check(preview("split $120 between three") == card("split $120 between three people"),"share count cue")
        if case .globe(let a, let b?) = card("how far is Tokyo from Paris") {
            check(a.name == "Paris" && b.name == "Tokyo", "route direction")
            check((9700...9740).contains(a.kilometers(to: b)), "great-circle distance")
        } else { exit(1) }
        if case .plot(_, let f) = card("plot sin(x) * cos(y)") {
            check(abs(f.value(.pi/2,.pi)+1) < 1e-8, "function")
        } else { exit(1) }
        if case .plot(_, let f) = card("plot -x^2 + y * 3") {
            check(f.value(2,1) == -1, "precedence")
        } else { exit(1) }
        check(VisualAnswer.parse("plot sin(x",preview: true) == card("plot sin(x)"), "partial")
        check(card("split $184 between 4 people")?.labels().0 == "$46", "even split")
        check(card("$184 dinner, 4")?.labels().0 == "$46", "typed")
        check(card("$184 dinner, 4 people, 20% tip")?.labels().0 == "$55.20", "tip")
        check(card("Split a$184 dinner between four people with a 20% tip.")?.labels().0 == "$55.20", "speech spacing")
        check(card("split the£ 80 bill among four people")?.labels().0 == "£20", "currency spacing")
        check(VisualAnswer.parse("how far is Tokyo from Par", preview: true) == card("how far is Tokyo"), "qualifier")
        check(card("how far is Tokyo from Par") == nil, "do not shorten finals")
        check(card("split £100 between three people")?.labels().0 == "£33.33", "rounding")
        check(card("draw a fox") == nil && VisualBrief.subject("draw a fox") == "fox", "a sketch uses the general 3D path")
        check(card("sunset orange, but darker") == .swatch(0xBF4B24,"sunset orange"), "darker")
        check(card("#c0ffee") == .swatch(0xC0FFEE,"Custom color"), "hex")
        check(!OwnerRequest.directed("sunset orange"), "ambient colors are not commands")
        for request in ["draw a spiral galaxy made of dots","illustrate a forest under a cloudy sky",
            "can you sketch a fruit bowl", "visualize a triangle next to a circle", "show me a diagram of the water cycle"] {
            check(VisualBrief.subject(request) != nil, "creative prompt " + request)
            check(OwnerRequest.directed(request), "spoken illustration " + request)
        }
        let byTrain = "Help me plan a train trip from Prague to Berlin next month."
        check(VisualAnswer.previewCandidate(byTrain), "travel while a longer task is spoken")
        check(VisualAnswer.travelIllustration("Compare rail fares between Berlin and Vienna for tomorrow")
            == card("Berlin to Vienna"), "fare illustration")
        check(VisualAnswer.travelIllustration(byTrain) == card("Prague to Berlin"), "travel illustration")
        check(card(byTrain) == nil, "an itinerary never becomes a distance answer")
        check(VisualAnswer.travelIllustration("Find flights from Tokyo to Paris, actually to Seattle")
            == card("Tokyo to Seattle"), "route correction")
        check(VisualAnswer.travelIllustration("look up a bus from Rome to") == card("how far is Rome"), "pending destination")
        check(VisualAnswer.travelIllustration("Copy a file from Seattle to Paris") == nil, "a transfer is not a trip")
        check(VisualAnswer.travelIllustration("Find trains from Rome to Milan, never mind") == nil, "withdrawn trip")
        check(VisualAnswer.travelIllustration("Look up rail tickets from nowhere to Paris") == nil, "unknown origin")

        for task in ["open Brave", "show my team calendar", "draw a fox then send it", "draw in Photoshop",
            "draw a box in Keynote", "draw a diagram of the selected document", "draw the line and open settings",
            "don't draw a map", "she said draw a house", "illustrate a train then click save"] {
            check(VisualBrief.subject(task) == nil, "do not intercept " + task)
            check(VisualAnswer.answer(task) == nil, "no drawing-only fallback for a workflow " + task)
        }
        for raw in ["open brave", "open the calendar", "show me my screen", "search youtube for draw a fox",
            "draw a fox and send it to Sam", "never mind", "draw a fox, no never mind", "send $60 to 4 people",
            "what time is it in Paris then open mail", "plot sin(x", "plot x / 0", "plot system(x)",
            "plot x); shell()", "draw a fox\nopen my notes", "plot -1", "split $30 between 0 people",
            "split $12 among 4 with a 210% tip", "split a bill", "how far is nowhere from Tokyo",
            "how far is London from London", "draw " + String(repeating:"a",count:4000),
            "show me sunset orange in photos", "he said draw a fox", "I just saw a blue car"] {
            check(card(raw) == nil, "should not consume " + String(raw.prefix(45)))
        }
        print("Passed \(n) visual answer checks")
    }
}
