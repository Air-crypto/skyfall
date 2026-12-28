import Foundation

@main struct MathCheck {
    static func main() {
        let pairs = [
            ("Add 37 and 58", "95"), ("Multiply 12 by 7", "84"), ("Multiply twelve by seven.", "84"),
            ("Open Calculator and add 126 and 89", "215"),
            ("Calculate what is eight times twelve.", "96"),
            ("Compute, how much is 15% of 240?", "36"),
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
