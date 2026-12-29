import Foundation

private let tau = 2 * Double.pi
private let rate = Double(Cut.sampleRate)
private let length = Cut.count * Cut.sampleRate / Cut.fps
private typealias Stereo = SIMD2<Double>

private func hz(_ midi: Int) -> Double { 440 * exp2((Double(midi)-69)/12) }
private func env(_ t: Double, _ attack: Double, _ release: Double) -> Double {
    ease(t,0,attack) * exp(-t/release)
}
private struct Noise {
    var state: UInt64 = 1423528
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double(state >> 32) / 2147483648.0 - 1
    }
}

final class AudioSynth {
    private var music = [Stereo](repeating:.zero,count:length)
    private var transients = [Stereo](repeating:.zero,count:length)
    private var noise = Noise()

    // The short release on every voice also covers deliberately truncated tails.
    private func voice(_ beat: Double, duration: Double, level: Double, pan: Double = 0,
                       dry: Bool = false, make: (Double) -> Double) {
        let start = Cut.sample(beat)
        let n = min(length-start, Int(duration*rate))
        if n <= 0 { return }
        let gain = level*Stereo(sqrt(1-pan),sqrt(1+pan))
        for j in 0..<n {
            let x = Double(j)/rate
            let release = ease(Double(n-j),0,196)
            let v = gain * (make(x)*release)
            if dry { transients[j+start] += v } else { music[j+start] += v }
        }
    }

    private func kick(_ beat: Double, _ weight: Double = 1) {
        voice(beat,duration:0.45,level:0.67*weight,dry:true) { t in
            let cycles = 46*t + 2.7*(1-exp(-t*62)) + 1.2*(1-exp(-t*14))
            let thump = tanh(1.64*sin(tau*cycles)) * env(t,0.001,0.111)
            return thump + noise.next()*0.19*env(t,0.0005,0.004)
        }
    }
    private func snare(_ beat: Double, _ level: Double) {
        var low = 0.0
        voice(beat,duration:0.32,level:level,pan:0.07,dry:true) { t in
            let n = noise.next()
            low += 0.35*(n-low)
            let body = sin(tau*(185*t+0.88*(1-exp(-52*t))))*env(t,0.001,0.049)
            let tail = (n-low)*env(t,0.001,0.074)
            let flam = t < 0.014 ? 0 : (n-low)*env(t-0.014,0.001,0.025)
            return body+tail*1.14+flam*0.57
        }
    }
    private func tick(_ beat: Double, _ pan: Double, _ level: Double, _ decay: Double) {
        var smooth = 0.0
        voice(beat,duration:decay*6,level:level,pan:pan,dry:true) { t in
            let n = noise.next()
            smooth += 0.67*(n-smooth)
            return (n-smooth+0.09*sin(tau*8437*t))*env(t,0.00042,decay)
        }
    }
    private func relay(_ beat: Double, _ level: Double = 0.27, _ pan: Double = 0.0) {
        for (j, pitch) in [1330.0, 812.0].enumerated() {
            voice(beat+Double(j)*0.041,duration:0.129,level:level,pan:pan,dry:true) { t in
                let steel = sin(tau*pitch*t)+0.48*sin(tau*2.47*pitch*t)
                let pin = sin(tau*311*t)*0.53 + noise.next()
                return (0.47*steel+pin)*env(t,0.00045,j == 0 ? 0.006 : 0.011)
            }
        }
    }
    private func sweep(_ beat: Double, _ beats: Double, _ level: Double, rising: Bool) {
        let duration = beats*Cut.beat
        for pan in [-0.73,0.73] {
            var low = 0.0, high = 0.0, phase = 0.0
            voice(beat,duration:duration,level:level,pan:pan,dry:true) { t in
                let x = t/duration
                let u = rising ? x : 1-x
                low += (0.04+0.6*pow(u,3))*(noise.next()-low)
                high += 0.054*(low-high)
                phase += (133+1850*pow(u,3)+pan*13)/rate
                let whine = (sin(tau*phase)+0.26*sin(tau*phase*2.41))*0.115
                return (low-high+whine) * pow(u,1.6) * ease(x,0,0.04) * ease(x,1,0.96)
            }
        }
    }
    private func impact(_ beat: Double, _ level: Double) {
        voice(beat,duration:1.73,level:level,dry:true) { t in
            let phase = tau*(36.4*t+4.33*(1-exp(-t*16)))
            return tanh(sin(phase)+0.36*sin(phase*2))*env(t,0.003,0.49)
        }
        sweep(beat,1.59,0.29,rising:false)
        relay(beat,0.31,-0.19)
    }

    private func drone(_ b: Double, _ chord: [Int], bars: Double, gain: Double) {
        let duration = 4*bars*Cut.beat+0.57
        for (j,note) in chord.enumerated() {
            for side in [-1.0,1.0] {
                let f = hz(note)*(1+side*0.0019)
                let start = b+Double(j)*0.021
                voice(start,duration:duration,level:gain,pan:side*0.74) { t in
                    let x = tau*f*t+sin(2*t+Double(j))*0.24
                    let waves = sin(x)+0.24*sin(2*x)+0.09*sin(3*x)
                    return waves*ease(t,0,0.24)*ease(t,duration,duration-0.77)
                }
            }
        }
    }
    private func bass(_ b: Double, _ root: Int, _ accent: Double) {
        let f = hz(root)
        var lp = 0.0
        voice(b,duration:0.41,level:accent) { t in
            let x = t*f
            let triangle = 4*abs(fract(x+0.25)-0.5)-1
            var saw = 0.0
            for n in 1...10 { saw += sin(tau*x*Double(n))/Double(n) }
            let raw = 0.59*sin(tau*x)+0.28*triangle+0.34*saw
            lp += (0.043+0.19*exp(-16*t))*(raw-lp)
            return tanh(lp*1.23)*env(t,0.009,0.36)*ease(t,0.41,0.311)
        }
    }
    private func pluck(_ b: Double, _ midi: Int, _ gain: Double, _ pan: Double) {
        let f = hz(midi)
        voice(b,duration:0.61,level:gain,pan:pan) { t in
            let angle = tau*f*t
            let fm = sin(angle*2.01)*1.65*exp(-24*t)
            let body = sin(angle+fm)+sin(2*angle+0.3)*exp(-12*t)*0.37
            return body*env(t,0.002,0.116)
        }
    }

    private func score() {
        let chords = [[52,59,62,66],[48,55,59,64],[50,57,62,64],[47,54,59,62]]
        let roots = [28,24,26,23]
        let route = [0,0,1,1,3,0, 0,1,2,1,3, 0,2,3, 0,0,1,3, 0,1,2,0, 1,2,1,3]
        let order = [0,1,3,2,1,0,2,3,0,3,1,2,3,2,0,1]
        for bar in 0..<route.count {
            let key = route[bar], chord = chords[key]
            let barStart = Double(bar)*4
            drone(barStart,chord,bars:1,gain:bar < 2 ? 0.021 : 0.028)
            for j in 0..<16 {
                let b = barStart+Double(j)/4
                let showcase = b >= Cut.editor && b < Cut.capture
                let build = (b >= Cut.editor-3 && b < Cut.editor) || (b >= Cut.faster-3 && b < Cut.faster)
                if b < 3 || (Cut.editor-0.5..<Cut.editor+1).contains(b)
                    || (Cut.faster-0.5..<Cut.faster+1).contains(b) || b > Cut.finale-0.5 { continue }
                if j.isMultiple(of:4) {
                    bass(b,roots[key] + (j == 12 && bar%2 == 1 ? 12 : 0),showcase ? 0.174 : 0.255)
                    if b >= 8 && (!showcase || j.isMultiple(of:8)) { kick(b,showcase ? 0.73 : 1) }
                    if b >= 10 && j%8 == 4 && !showcase { snare(b,0.26) }
                }
                if b >= 10 && (j%2 == 0 || build || (bar%2 == 1 && j>=13)) {
                    let open = j%4 == 2
                    tick(b,0.71*sin(Double(j)*3.23),open ? 0.147 : 0.081,open ? 0.043 : 0.016)
                }
                let full = b >= Cut.capture && b < Cut.silicon
                if (j%4 == 2 || j%8 == 0 || (full && [3,5,9,15].contains(j)) || build) {
                    let step = order[(j+bar*3)%16]
                    let octave = (j == 5 || j == 15 || build) ? 24 : 12
                    let note = chord[step]+octave
                    let pan = sin(Double(j+bar)*1.23)*0.62
                    pluck(b,note,(full ? 0.099 : 0.066)*(j%4 == 2 ? 1 : 0.79),pan)
                }
            }
        }
        for b in [1.0,2,Cut.launch,Cut.picker,Cut.editor,Cut.playback,Cut.capture,Cut.result,
                  Cut.race,Cut.faster,Cut.platforms,Cut.size,Cut.text,Cut.silicon,Cut.endTitle] {
            impact(b,[2,Cut.editor,Cut.faster,Cut.endTitle].contains(b) ? 0.67 : 0.34)
        }
        for b in [Cut.editor,Cut.faster,Cut.finale,Cut.endTitle] {
            sweep(b-2,2,0.42,rising:true)
            if b != Cut.finale { kick(b,1.18) }
        }
        sweep(0.04,1.14,0.36,rising:true)
        sweep(1.18,1.22,0.31,rising:false)
        for b in [0.46,2.43,Cut.launch+0.72,Cut.inspector,Cut.size+1.7,Cut.size+2.1,
                  Cut.text+0.45,Cut.silicon+0.44,Cut.silicon+0.88,Cut.silicon+1.32] {
            relay(b)
        }
        for b in [Cut.picker,Cut.inspector,Cut.playback,Cut.platforms] {
            sweep(b-0.72,0.72,0.22,rising:true)
        }
        relay(ExportRace.short.firstLock,0.43,0.23)
        relay(ExportRace.short.secondLock,0.32,0.55)
        for (b,beats) in [(Cut.result-0.82,0.82),(Cut.silicon+1.9,2.7)] {
            let span = beats*Cut.beat
            voice(b,duration:span,level:0.071,pan:0.39,dry:true) { t in
                let chirp = 1455*t-560*t*t/span
                return sin(tau*chirp)*env(t,0.039,0.71)*ease(t,span,span-0.14)
            }
        }
        // The lens starts to move before each pointer lands. Keep the mechanical
        // tick on the exact source frame, even between beats.
        for frame in Cut.clicks {
            let b = Cut.elapsed(Cut.frame(Cut.playback)+frame)
            sweep(b-1.5,1.26,0.105,rising:true)
            relay(b,0.43,frame == Cut.clicks.first ? -0.57 : 0.54)
        }
        sweep(Cut.playback+11.65,1.5,0.12,rising:false)
        for (i,n) in [52,59,62,66].enumerated() {
            let b = Cut.finale+Double(i)*Cut.card
            impact(b,0.36)
            kick(b)
            pluck(b,n,0.19,0)
            bass(b,28,0.26)
        }
        drone(Cut.endTitle,[40,47,56,59,66],bars:1.33,gain:0.053)
        for (i,n) in [52,59,64,68,78].enumerated() {
            let f = hz(n)
            voice(Cut.endTitle+0.043*Double(i),duration:2.66,level:0.086,pan:Double(i-2)*0.34) { t in
                let phase = tau*f*t
                return (sin(phase)+0.35*sin(phase*2.017)*exp(-3*t))*env(t,0.006,0.89)
            }
        }
        relay(Cut.end-0.57,0.4)
    }
}

extension AudioSynth {
    private func master() throws -> [Float] {
        func buildFilter(_ t: Double) -> Double { ease(t,-4,-0.09)*ease(t,0.08,-0.04) }
        var last = Stereo.zero, dc = Stereo.zero, filter = Stereo.zero
        var samples = [Float](repeating:0,count:length*2)
        let delay = Cut.sample(0.75)
        var mean = Stereo.zero
        for i in 0..<length {
            let b = Double(i)/Double(Cut.sample(1))
            let position = fract(b)
            let duck = 1-0.49*exp(-8*position)
            let a = max(buildFilter(b-Cut.editor), buildFilter(b-Cut.faster))
            if i >= delay {
                let tail = music[i-delay]
                music[i] += Stereo(tail.y,tail.x)*0.24
            }
            filter += (music[i]-filter)*(0.63-0.60*a)
            let mixdown = filter*duck+transients[i]
            dc = 0.9987*dc+mixdown-last
            last = mixdown
            let fade = ease(b,0,0.14)*ease(b,Cut.end-0.02,Cut.end-0.51)
            for ch in 0..<2 {
                let out = 0.759*tanh(dc[ch]*1.47)*fade
                guard out.isFinite else { throw StudioError("音频采样值无效") }
                samples[2*i+ch] = Float(out)
                mean[ch] += out
            }
        }
        mean /= Double(length)
        for i in 0..<length {
            samples[2*i] -= Float(mean.x)
            samples[2*i+1] -= Float(mean.y)
        }
        return samples
    }
    func write(to url: URL) throws {
        score()
        let samples = try master()
        var wav = Data()
        func fourCC(_ id: String) { wav.append(contentsOf:id.utf8) }
        func little<T: FixedWidthInteger>(_ value: T) {
            var v = value.littleEndian
            withUnsafeBytes(of:&v) { wav.append(contentsOf:$0) }
        }
        let bytes = UInt32(samples.count*4)
        fourCC("RIFF")
        little(bytes+36)
        fourCC("WAVE")
        fourCC("fmt ")
        little(UInt32(16))
        little(UInt16(3)) // WAVE_FORMAT_IEEE_FLOAT
        little(UInt16(2))
        little(UInt32(Cut.sampleRate))
        little(UInt32(Cut.sampleRate*8))
        little(UInt16(8))
        little(UInt16(32))
        fourCC("data")
        little(bytes)
        samples.withUnsafeBytes { wav.append(contentsOf:$0) }
        try wav.write(to:url)
    }
}
