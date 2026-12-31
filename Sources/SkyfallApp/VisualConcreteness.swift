import Accelerate
import NaturalLanguage

/// A direction in the local English embedding space. The seeds define
/// two broad meanings. Classifying a new word costs one dot product and
/// never requires the drawing model, a remote lookup or a list of apps.
struct VisualConcreteness {
    private let direction: [Double]
    private let center: Double

    init?(_ vectors: NLEmbedding?) {
        guard let vectors else { return nil }
        func mean(_ terms: String) -> [Double]? {
            var sum = [Double](repeating:0,count:vectors.dimension)
            var n = 0
            for word in terms.split(whereSeparator:\.isWhitespace) {
                guard let x = vectors.vector(for:String(word)), x.count == sum.count else { continue }
                let length = sqrt(vDSP.dot(x,x))
                guard length > 0 else { continue }
                sum = vDSP.add(sum,vDSP.multiply(1/length,x))
                n += 1
            }
            guard n >= 32 else { return nil }
            return vDSP.multiply(1/Double(n),sum)
        }
        guard let a = mean(Self.tangible), let b = mean(Self.abstract) else { return nil }
        direction = vDSP.subtract(a,b)
        center = 0.5*(vDSP.dot(a,a)-vDSP.dot(b,b))
    }

    /// Positive toward visible objects, negative toward abstract work.
    /// Unknown and near-neutral words leave both possibilities open.
    func score(_ unit: [Double]) -> Double {
        guard unit.count == direction.count else { return 0 }
        return vDSP.dot(unit,direction)-center
    }

    private static let tangible = """
        animal mammal bird reptile fish insect creature wildlife lizard raccoon seal cat dog kitten dolphin
        bear cow pony frog tiger rabbit fox shark eagle pigeon goose
        tree flower plant fruit vegetable branch seed forest bush shrub leaf root grass wood valley meadow
        garden park island river stream ocean lake mountain cloud waterfall
        bottle lid cup plate mug fork spoon bowl pot basket kettle pan brush knife rope candle blanket
        pillow shoe hat shirt jacket dress toy ball doll block compass drum key
        car vehicle truck tractor motor engine boat plane bicycle jet rocket train canoe bus wheel tire door
        seat windshield road track bridge tower building barn hotel castle house hut
        furniture armchair sofa desk cabinet bed stool shelf lamp mirror vase rug curtain ladder drawer
        bench flag pole statue wall brick fence stage window kitchen factory
        machine device instrument appliance gadget piano flute trumpet camera guitar keyboard microphone
        radio cable battery screwdriver drill wrench fan hammer robot switch plug telescope microscope
        body hand foot arm wing eye leg head skull face heart muscle hair feather tail blade metal stone
        plastic glass diamond iron rock sand sandpaper bead
        bread cheese food soup tomato apple egg lemon carrot salad cookie chocolate sandwich peach
        """
    private static let abstract = """
        idea concept possibility detail quality property characteristic type fact purpose ability knowledge
        theory history background information process explanation analysis behavior suggestion advice
        principle meaning topic requirement cause method practice progress change effect pattern result
        opinion experience
        business company customer client corporate provider service department supplier money cost expense
        purchase payment income profit sale transaction amount interest market value account price budget
        total investment product organization management marketing demand growth tax stock contract
        schedule reservation date day month time range meeting event availability appointment deadline
        moment task interview class hour trip journey arrival departure afternoon review agenda plan session
        email letter document message conversation file folder project webpage version website portal report
        draft invoice calendar article chapter paper paragraph title content collection presentation notes
        summary news source sheet spreadsheet table data metric request reminder assignment order policy
        subject
        number quantity format category size length comparison difference preference list option average
        area section rule test score rate example case condition model configuration system application
        software program setting page display interface browser network status connection
        work study job role skill law decision success support estimate issue answer question choice
        research reason instruction performance development outcome benefit point record distance field
        direction grade step solution language effort problem
        """
}
