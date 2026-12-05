//
//  PerfTrace.swift
//  nmbTrialBeacon
//
//  In-app timing log for comparing changes. Steps record themselves; the
//  summary sheet is opened from Settings or Data Status. Times include any
//  wait for another query on the same database connection.
//

import Foundation
import SwiftUI
import UIKit

@MainActor
@Observable
final class PerfTrace {
    static let shared = PerfTrace()

    struct Sample: Identifiable {
        let id = UUID()
        let name: String
        let milliseconds: Double
        let detail: String
        let at: Date
    }

    private(set) var samples: [Sample] = []
    let sessionStart = Date()

    private let cap = 400

    private init() {}

    func mark() -> ContinuousClock.Instant {
        .now
    }

    func finish(_ name: String, since start: ContinuousClock.Instant, detail: String = "") {
        let elapsed = start.duration(to: .now)
        append(name: name, milliseconds: Self.milliseconds(elapsed), detail: detail)
    }

    @discardableResult
    func measure<T>(_ name: String, detail: String = "", _ work: () async throws -> T) async rethrows -> T {
        let start = mark()
        do {
            let value = try await work()
            finish(name, since: start, detail: detail)
            return value
        } catch {
            let note = detail.isEmpty ? "failed" : "\(detail) · failed"
            finish(name, since: start, detail: note)
            throw error
        }
    }

    /// Most recent sample of each step, slowest first.
    var latestByDuration: [Sample] {
        var latest: [String: Sample] = [:]
        for sample in samples {
            latest[sample.name] = sample
        }
        return latest.values.sorted {
            if $0.milliseconds != $1.milliseconds { return $0.milliseconds > $1.milliseconds }
            return $0.name < $1.name
        }
    }

    func clear() {
        samples.removeAll()
    }

    func report(schema: String, trials: Int) -> String {
        let stamp = sessionStart.formatted(date: .abbreviated, time: .standard)
        var lines = [
            "TrialBeacon timing summary",
            "Device: \(Self.deviceLine)",
            "Schema: \(schema)",
            "Trials: \(trials.formatted())",
            "Session start: \(stamp)",
            "Note: a time includes waiting for other work on the same database connection. Steps that run together do not add up.",
            "",
            "Latest run of each step (slowest first)"
        ]
        if latestByDuration.isEmpty {
            lines.append("(none yet)")
        } else {
            for sample in latestByDuration {
                lines.append(Self.line(sample))
            }
        }
        lines.append("")
        lines.append("Recent runs (newest first)")
        let recent = samples.suffix(80).reversed()
        if recent.isEmpty {
            lines.append("(none yet)")
        } else {
            for sample in recent {
                let offset = sample.at.timeIntervalSince(sessionStart)
                lines.append(String(format: "+%6.1fs  %@", offset, Self.line(sample)))
            }
        }
        return lines.joined(separator: "\n")
    }

    static func format(milliseconds: Double) -> String {
        if milliseconds < 10 {
            return String(format: "%.1f ms", milliseconds)
        }
        return "\(Int(milliseconds.rounded()).formatted()) ms"
    }

    static var deviceLine: String {
        let version = UIDevice.current.systemVersion
        return "\(machineIdentifier) · iOS \(version)"
    }

    private static var machineIdentifier: String {
        var system = utsname()
        uname(&system)
        return withUnsafePointer(to: &system.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(cString: $0)
            }
        }
    }

    private static func line(_ sample: Sample) -> String {
        let time = format(milliseconds: sample.milliseconds)
        if sample.detail.isEmpty { return "\(time)  \(sample.name)" }
        return "\(time)  \(sample.name)  \(sample.detail)"
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1_000_000_000_000_000
    }

    private func append(name: String, milliseconds: Double, detail: String) {
        samples.append(Sample(name: name, milliseconds: milliseconds, detail: detail, at: Date()))
        if samples.count > cap {
            samples.removeFirst(samples.count - cap)
        }
    }
}

struct TimingSummaryView: View {
    @Environment(TrialDataService.self) private var data
    @Environment(\.dismiss) private var dismiss
    @State private var trace = PerfTrace.shared
    @State private var copied = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Device", value: PerfTrace.deviceLine)
                    LabeledContent("Schema", value: schemaLabel)
                    LabeledContent("Trials", value: data.totalTrials.formatted())
                    LabeledContent("Session", value: trace.sessionStart.formatted(date: .omitted, time: .standard))
                } footer: {
                    Text("Times include waiting for other work on the same database connection. Steps that run together do not add up. Clear, then use the screens you care about, then copy.")
                }

                Section("Latest run, slowest first") {
                    if trace.latestByDuration.isEmpty {
                        Text("Nothing recorded yet. Leave this open or come back after Home, Discover, or a search.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(trace.latestByDuration) { sample in
                            sampleRow(sample)
                        }
                    }
                }

                Section("Recent runs") {
                    let recent = Array(trace.samples.suffix(40).reversed())
                    if recent.isEmpty {
                        Text("Recent steps will show up here as you move through the app.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(recent) { sample in
                            sampleRow(sample, showOffset: true)
                        }
                    }
                }
            }
            .navigationTitle("Timing summary")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Clear", role: .destructive) { trace.clear() }
                        .disabled(trace.samples.isEmpty)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        UIPasteboard.general.string = trace.report(schema: schemaLabel, trials: data.totalTrials)
                        copied = true
                    } label: {
                        Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .disabled(trace.samples.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sensoryFeedback(.success, trigger: copied)
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        }
    }

    private var schemaLabel: String {
        if let version = data.stats?.schemaVersion, version > 0 {
            return "v\(version)"
        }
        return data.isReady ? "open" : "not open"
    }

    private func sampleRow(_ sample: PerfTrace.Sample, showOffset: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(sample.name)
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                Text(PerfTrace.format(milliseconds: sample.milliseconds))
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(sample.milliseconds >= 300 ? Color.orange : Color.primary)
            }
            HStack {
                if showOffset {
                    Text(String(format: "+%.1fs", sample.at.timeIntervalSince(trace.sessionStart)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                if !sample.detail.isEmpty {
                    Text(sample.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
