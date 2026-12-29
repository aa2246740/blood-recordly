import Foundation

// One clock for cuts, score and shutter. All audio events keep sub-frame accuracy.
enum Cut {
    static let bpm = 120.0
    static let beat = 60.0 / bpm
    static let fps = 60
    static let sampleRate = 48_000

    static let launch = 10.0
    static let picker = 17.0
    static let editor = 24.0
    static let inspector = 27.5
    static let playback = 31.0
    static let capture = 46.0
    static let demoFrames = frame(capture) - frame(playback)
    static let clicks = [84, 216]
    static let result = 50.0
    static let race = 58.0
    static let faster = 66.0
    static let platforms = 70.0
    static let size = 78.0
    static let text = 86.0
    static let silicon = 94.0
    static let finale = 104.0
    static let card = 1.5
    static let endTitle = finale + 4 * card
    static let end = 116.0
    static let count = frame(end)
    static func frame(_ b: Double) -> Int { Int((b * beat * Double(fps)).rounded()) }
    static func sample(_ b: Double) -> Int { Int((b * beat * Double(sampleRate)).rounded()) }
    static func elapsed(_ frame: Int) -> Double { Double(frame) / Double(fps) / beat }
}

func sat(_ x: Double) -> Double { max(0, min(1, x)) }
func ramp(_ x: Double, _ lo: Double, _ hi: Double) -> Double { sat((x - lo) / (hi - lo)) }
func ease(_ x: Double, _ lo: Double = 0, _ hi: Double = 1) -> Double {
    let t = ramp(x, lo, hi)
    return t * t * (3 - 2 * t)
}
func spring(_ t: Double) -> Double {
    let u = max(0, t)
    return 1 - exp(-6.3 * u) * (cos(9.2 * u) + 0.685 * sin(9.2 * u))
}
func mix(_ x: Double, _ y: Double, _ f: Double) -> Double { x + f * (y - x) }
func fract(_ x: Double) -> Double { x - floor(x) }
func hash(_ n: Int) -> Double { fract(sin(Double(n) * 654.817) * 65482.431) }
struct StudioError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
func logStudio(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

// Wall-clock measurements and musical timing stay coupled across picture and sound.
struct ExportRace {
    static let short = ExportRace(ours: 0.99, recordly: 6.74)
    let ours, recordly: Double
    var launch: Double { Cut.race + 0.24 }
    var span: Double { Cut.faster - launch - 0.86 }
    var firstLock: Double { launch + span * ours/recordly }
    var secondLock: Double { launch + span }
    func elapsed(_ b: Double) -> Double { max(0, b-launch)/span * recordly }
}
