import Foundation

/// Other concrete nouns in a spoken spatial relation share the same
/// perspective, depth buffer and surface as the main subject. No object
/// catalogue is involved. The illustration never supplies an app target.
struct VisualNeighbor: Equatable, Sendable {
    let name: String
    let offset: SIMD3<Double>
    let peer: Bool
}

extension VisualInterpreter {
    func neighbors(in phrase: String,after focus: String,comparing: Bool) -> [VisualNeighbor] {
        let words = phrase.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard let head = focus.split(separator:" ").last.map(String.init),
              let first = words.firstIndex(where:{ $0 == head || $0 == head+"s" || $0 == head+"es" }),
              first+2 < words.count else { return [] }
        let join = Set(["beside","alongside","behind","beneath","under","below","above","over",
                        "with","using","near","versus","vs","next","toward","around","between"])
        let comparisonAt = words.firstIndex(where:{
            ["compare","comparing","comparison","between","difference","contrast"].contains($0)
        })
        var results = [VisualNeighbor]()
        var seen = Set([focus])
        for i in (first+1)..<(words.count-1) {
            let word = words[i]
            let compare = comparing && (comparisonAt ?? words.count)<i &&
                ["with","and","to","or","against","versus","vs"].contains(word)
            guard join.contains(word) || compare else { continue }
            var start = i+1
            if word == "next" {
                guard words[start] == "to" else { continue }
                start += 1
            }
            guard start < words.count else { continue }
            let article = ["a","an","the","two","another","some"].contains(words[start])
            if ["with","using","over","around"].contains(word) && !article && !compare { continue }
            if ["and","or"].contains(word) && !article && comparisonAt.map({ $0 > first }) == true { continue }
            if article { start += 1 }
            guard start < words.count else { continue }
            let stop = join.union(["or","and","in","on","to","for","that","which","when","then","as","from","compare"])
            // A trailing adverbial phrase describes the arrangement,
            // not the second object. Keep it out of the model prompt.
            var phrase = words[start...].indices.prefix(4).prefix { index in
                guard !stop.contains(words[index]) else { return false }
                return index+2 >= words.count || words[index+1] != "by" || words[index+2] != words[index]
            }.map { words[$0] }
            guard !phrase.isEmpty else { continue }
            if compare, phrase.count > 2, ["pair","set"].contains(phrase[0]), phrase[1] == "of" {
                phrase.removeFirst(2)
            }
            let fragment = phrase.joined(separator:" ")
            // A bare word can become a verb once its determiner is lost.
            // Preserve that context when tagging a second comparison term.
            let lead = compare && article ? "research "+words[start-1]+" " : "research "
            var item = interpret(lead+fragment,relations:false)
            guard let raw = phrase.last else { continue }
            if compare && article && item.caption(nil) == nil {
                // A modifier or product code can make the longer fragment
                // harder to tag. Retain a noun found in the bare phrase.
                let bare = interpret("research "+fragment,relations:false)
                if bare.caption(nil) != nil { item = bare }
            }
            var label = item.caption(nil)
            if compare && article {
                // A compound head can be mistagged as an adverb. Only
                // extend it when both words have physical meanings.
                if phrase.count == 2 && phrase.allSatisfy({ item.physicalHeads.contains($0) }) {
                    label = ParticleQuery.caption(fragment)
                } else if label == nil, phrase.count == 1, let lemma = item.nouns[raw],
                          comparablePlural(raw,lemma:lemma) {
                    label = ParticleQuery.caption(raw)
                }
            }
            guard let name = label, let noun = name.split(separator:" ").last.map(String.init) else { continue }
            let physical = item.physicalHeads.contains(noun)
            let grounded = item.nouns.values.contains(noun) || item.nouns.keys.contains(noun)
            let object = compare && (physical || (item.tangibleFocus && name.contains(" ")))
            guard grounded || (compare && physical),
                  !item.device, object || !item.workspace || !item.contains(.paper,.chart,.frame,.time,.letter,.stack,.grid),
                  !item.terms.contains("application"), !item.terms.contains("app"),
                  !item.terms.contains("browser"), seen.insert(name).inserted else { continue }
            let peer = compare || ["beside","alongside","versus","vs","next","between"].contains(word)
            let vector: SIMD3<Double>
            switch word {
            case "under","beneath","below": vector = .init(0.40,0.96,-0.43)
            case "over","above": vector = .init(0.52,-0.94,0.26)
            case "behind": vector = .init(0.48,-0.18,1.0)
            case "using": vector = .init(0.64,-0.32,0.76)
            case "near","around": vector = .init(0.86,0.08,-0.67)
            default: vector = .init(1,0,peer ? -0.12 : 0.26)
            }
            results.append(VisualNeighbor(name:name,offset:vector,peer:peer))
        }
        return results
    }
}
