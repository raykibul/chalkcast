import CaptureKit
import Darwin
import Foundation

// Records synthetic input; needs no permissions.
//
//   CaptureKitProbe crash <folder> [still]    records until it is killed; "still": one picture and no sound
//   CaptureKitProbe soak <folder> <minutes>   records in real time and reports CPU, memory and dropped frames
//
// For a soak: swift run -c release --package-path Packages/CaptureKit CaptureKitProbe soak <folder> 10

struct Usage {
    let cpuSeconds: Double
    let footprint: Double

    init() {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let micros = Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec)
        cpuSeconds = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + micros / 1_000_000
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        footprint = Double(info.phys_footprint) / 1_048_576
    }
}

func say(_ text: String) {
    print(text)
    fflush(stdout)
}

/// CPU share of generating the input and passing it to nobody, to tell it from the cost of recording.
func generatorLoad(_ configuration: RecordingConfiguration) async throws -> Double {
    let source = SyntheticCaptureSource()
    let before = Usage()
    _ = try await source.start(configuration) { _ in }
    try await Task.sleep(for: .seconds(10))
    await source.stop()
    return (Usage().cpuSeconds - before.cpuSeconds) / 10
}

func soak(_ configuration: RecordingConfiguration, minutes: Double) async throws {
    let idle = try await generatorLoad(configuration)
    say(String(format: "generator alone: %.1f%% of one core", idle * 100))
    let session = RecordingSession(configuration: configuration, source: SyntheticCaptureSource())
    let events = Task {
        for await event in session.events {
            switch event {
            case .warning, .stopped: say("event: \(event)")
            default: break
            }
        }
    }
    try await session.prepare()
    try await session.beginWriting()
    let start = Usage()
    let clock = ContinuousClock.now
    var peak = start.footprint
    var settled: Double?
    let steps = max(1, Int(minutes * 2))
    for step in 1...steps {
        try await Task.sleep(until: clock + .seconds(minutes * 60 / Double(steps) * Double(step)))
        let usage = Usage()
        peak = max(peak, usage.footprint)
        if step == min(2, steps) { settled = usage.footprint }
        let wall = (ContinuousClock.now - clock) / .seconds(1)
        let statistics = await session.statistics
        say(
            String(
                format: "%5.0f s  cpu %.1f%%  memory %.1f MB  written %d  repeated %d  dropped %d",
                wall,
                (usage.cpuSeconds - start.cpuSeconds) / wall * 100,
                usage.footprint,
                statistics.framesWritten,
                statistics.framesRepeated,
                statistics.framesDropped
            )
        )
    }
    let end = Usage()
    let stopping = ContinuousClock.now
    let recording = try await session.stop()
    await events.value
    say(
        String(
            format: "stop took %.2f s; memory growth after the first minute %.1f MB, peak %.1f MB",
            (ContinuousClock.now - stopping) / .seconds(1),
            end.footprint - (settled ?? 0),
            peak
        )
    )
    say("\(recording)")
}

let arguments = CommandLine.arguments
guard arguments.count >= 3 else {
    say("usage: CaptureKitProbe crash <folder> [still] | soak <folder> <minutes>")
    exit(2)
}
var configuration = RecordingConfiguration(
    target: .display(0),
    capturesSystemAudio: true,
    outputFolder: URL(filePath: arguments[2]),
    title: arguments[1]
)

switch arguments[1] {
case "crash":
    configuration.preset = .small
    var script = SyntheticCaptureSource.Script()
    if arguments.last == "still" {
        configuration.capturesMicrophone = false
        configuration.capturesSystemAudio = false
        script.stillScreen = [0.02..<1000]
    }
    let session = RecordingSession(configuration: configuration, source: SyntheticCaptureSource(script: script))
    try await session.prepare()
    try await session.beginWriting()
    say("recording")
    // The killer never comes if the test died; do not outlive it for long.
    try await Task.sleep(for: .seconds(60))
    await session.cancel()
case "soak":
    try await soak(configuration, minutes: arguments.count > 3 ? Double(arguments[3]) ?? 10 : 10)
default:
    say("unknown command")
    exit(2)
}
