import Foundation

// One clock for cuts, score and shutter. All audio events keep sub-frame accuracy.
enum Cut {
    static let bpm = 128.0
    static let beat = 60.0 / bpm
    static let fps = 60
    static let sampleRate = 48_000
    static let count = frame(90)
    static let tests = 10.0
    static let zero = 19.0
    static let memory = 20.1875
    static let code = 25.0
    static let metrics = 28.0
    static let capture = 32.0
    static let race = 44.0
    static let longRace = 49.0
    static let faster = 54.0
    static let size = 56.0
    static let text = 62.0
    static let demo = 67.0
    static let finale = 80.0
    static let endTitle = 84.0
    static let clicks = [84, 216]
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
