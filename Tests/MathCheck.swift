import Foundation

@main struct MathCheck {
    static func main() {
        // Regexes match code units. Swift String equality alone would
        // let one spelling of a word return another spelling's captures.
        let accent: StaticString = #"^(é)(?: +(\d+))?$"#
        let vowel: StaticString = #"([aeiou])"#
        LocalText.withAnalysis {
            for _ in 0..<2 {
                precondition(LocalText.has(accent, "é"))
                precondition(!LocalText.has(accent, "e\u{301}"))
                precondition(LocalText.match(accent, "é") == ["é", "é", ""])
                precondition(LocalText.match(accent, "e\u{301}") == nil)
                precondition(LocalText.match(accent, "é 20") == ["é 20", "é", "20"])
                let composed = LocalText.replace(vowel, "a", "é")
                let decomposed = LocalText.replace(vowel, "a", "e\u{301}")
                precondition(!composed.utf8.elementsEqual(decomposed.utf8))
                precondition(LocalText.replace(vowel, "a", "$1$1") == "aa")
                precondition(LocalText.withAnalysis { LocalText.replace(vowel, "a") }.isEmpty)
                precondition(LocalText.groups(vowel, "oak", limit: 2) == [["o", "o"], ["a", "a"]])
            }
        }
        DispatchQueue.concurrentPerform(iterations: 32) { n in
            LocalText.withAnalysis {
                let sample = "é \(n)"
                for _ in 0..<4 {
                    precondition(LocalText.match(accent, sample)?.last == String(n))
                    precondition(!LocalText.has(accent, sample + "a"))
                }
            }
        }
        // Keep all three entry points equivalent to Foundation's Unicode
        // behavior, even at the boundaries of the short ASCII fast path.
        let samples = (0..<128).map { " A" + String(UnicodeScalar($0)!) + "7!!Z \t" }
            + ["", " \t\n", "L’Été\u{a0}à Bogotá!", "Go\tto\u{3000}東京", "İstanbul IV",
               "ABc\u{301} + 49", "¡Sí! 🌅", String(repeating: "MiXeD words. ", count: 170)]
        for sample in samples {
            let base = sample.folding(options: [.diacriticInsensitive, .caseInsensitive],
                                      locale: Locale(identifier: "en_US_POSIX"))
                .replacingOccurrences(of: "’", with: "'")
                .replacingOccurrences(of: "\u{00a0}", with: " ")
            let clean = base.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let tokens = clean.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            precondition(LocalText.clean(sample) == clean)
            precondition(LocalText.tokens(sample) == tokens)
            precondition(LocalText.folded(sample) == tokens.joined(separator: " "))
        }
        print("Text normalization", samples.count, "inputs")
        let pairs = [
            ("Add 37 and 58", "95"), ("Multiply 12 by 7", "84"), ("Multiply twelve by seven.", "84"),
            ("Open Calculator and add 126 and 89", "215"),
            ("Calculate what is eight times twelve.", "96"),
            ("Compute, how much is 15% of 240?", "36"),
            ("Tell me, what's fifteen percent of eighty?", "12"),
            ("Could you tell me, what a hundred divided by five is?", "20"),
            ("How much is a hundred and fifty divided by two?", "75"),
            ("What is thirty two times six, please?", "192"),
            ("What is a thousand minus a hundred, for me?", "900"),
            ("What is 30, 2 times 6, please?", ""),
            ("What is a hundred items minus seven?", ""),
            ("What is thirty times six, please, if we win?", ""),
            ("Open Calculator and add 47 and 28, then multiply the result by 3.", "225"),
            ("Multiply the result by three.", "252"), ("add 10 to it", "94"), ("double that", "168"),
            ("split in half", ""), ("subtract 4 from that", "80"), ("what is 12.25 * 2?", "24.5"),
            ("Divide 10 by 2 then add four then triple the result", "27"), ("17 times 3", "51"),
            ("compute 9-5", "4"), ("12 + 3", "15"), ("add one hundred and four and two", "106"),
            ("increase that by ten percent", "92.4"), ("What is 15% of 250?", "37.5"), ("Multiply 2 by zero", "0"),
            ("Divide by 0", ""), ("add 2 and 2 and delete 3", ""),
            ("Open Calculator and multiply 2 by 3 then type 456", ""), ("Add an entry", ""),
            ("Add 5 and 2 and do something else", ""), ("Add -2 and 3", "1"), ("what is the 3:45 PM code?", ""),
            ("Open the file named Q4-2025.txt", ""), ("27 minus 5", "22"),
            ("Add 7 to 13 and multiply by four", "80"),
            ("And divide that by 7.", "12"), ("And multiply that by 3.", "252"),
            ("And halve that.", "42"), ("And subtract it from one hundred.", "16"),
            ("And add hours to my calendar.", ""), ("And double it if you can.", ""),
            ("What's 30 multiplied by 9 plus 100 divide that by 5. How much is 20% of that?", "14.8"),
            ("What's 30 multiplied by nine? Plus 100. Divide that by 5. How much is twenty percent of that?", "14.8"),
            ("How much is 21 times 15, and take that away from 400, now divide it by 5?", "17"),
            ("How much is twenty one times fifteen? And take that away from four hundred. Now divide it by five.", "17"),
            ("Take that away from one hundred", "16"), ("Subtract it from twelve", "-72"),
            ("Subtract twelve from it", "72"), ("Multiply 8 by 4 then subtract that from 7", "-25"),
            ("What is seven plus 3 then add 1 then add 2 then add 3 then add 4 then add 5 then add 6", "31"),
            ("What is 30 divided by five minus two?", "4"), ("What is 2 plus 3 times 4?", ""),
            ("What is three times four times five?", "60"), ("What is 3 × 4 × 5?", "60"),
            ("What's 12 and a half plus six?", "18.5"), ("What is 16 times two and a quarter?", "36"),
            ("What is three and three quarters plus one quarter?", "4"),
            ("What is 30 divided by five times two plus four minus one?", "15"),
            ("What is twelve and a half divided by 0?", ""), ("What is 48/2+3*4?", ""),
            ("What is 48 / 2 + 3 - 4?", "23"), ("What is 30 times 2 times three later?", ""),
            ("What is 123 minus 20 plus 6?", "109"), ("What is 3.5 and a half times 12?", ""),
            ("Take that away from him", ""), ("What is 17 times 30? How much is seven plus five?", ""),
            ("What is two times three and take that away from 7 later", ""),
            ("What is 3 plus 8 divide that by 0", ""),
            ("What is 3 plus 8 divide that by 2 and then text the answer", ""),
        ]
        var misses = 0
        for (question, want) in pairs {
            var got = ""
            let answer = LocalCalculation.parse(question, previousValue: 84, calculator: true)
            if case .plan(let p) = answer { got = p.display }
            if got != want {
                print("MISS", question, "expected", want, "actual", String(describing: answer))
                misses += 1
            }
        }
        print("Calculations", pairs.count - misses, "of", pairs.count)
        if misses > 0 { exit(1) }
    }
}
