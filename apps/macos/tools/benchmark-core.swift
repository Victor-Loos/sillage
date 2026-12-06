// Compile with the project sources, in release mode, to measure portable work:
// swiftc -O -whole-module-optimization -parse-as-library Sources/SillageCore/*.swift tools/benchmark-core.swift -o .cache/benchmark-core
// .cache/benchmark-core > .cache/performance-core.json
// No timing is a CI assertion or a measurement of AppKit/Metal.
import Foundation

@main
struct CorePerformanceBenchmark {
    static func main() throws {
        let arguments = CommandLine.arguments
        let repetitions = arguments.firstIndex(of: "--repeat").flatMap { index in
            index + 1 < arguments.count ? Int(arguments[index + 1]) : nil
        } ?? 5
        guard (1...30).contains(repetitions) else {
            throw NSError(domain: "SillageBenchmark", code: 1, userInfo: [NSLocalizedDescriptionKey: "--repeat doit être compris entre 1 et 30."])
        }
        var cases: [[String: Any]] = []
        var sink = 0
        for count in [1_000, 5_000, 15_000] {
            let line = "Élodie e\u{301}crit 😀 un texte.\n"
            let length = line.utf16.count
            let text = String(repeating: line, count: count)
            let spans = (0..<count).map { index in
                DocumentStyleSpan(start: index * length, length: length, style: .init(
                    bold: index.isMultiple(of: 2), italic: !index.isMultiple(of: 2),
                    fontFamily: "Georgia", fontSize: 14, foregroundColor: "#246C50"))
            }
            var paragraphs = (0..<count).map { index in
                DocumentParagraph(start: index * length, length: length, alignment: .left,
                                  headingLevel: index.isMultiple(of: 40) ? 2 : nil)
            }
            paragraphs.append(.init(start: text.utf16.count, length: 0, alignment: .right, headingLevel: 3))
            let formatting = DocumentFormatting(sourceText: text, spans: spans, paragraphs: paragraphs)
            let offset = count / 2 * length + 2
            let edits = (0..<20).map { index in
                TextReplacement(range: .init(start: index * (count / 20) * length + 2, length: 1), replacement: "XYZ")
            }
            let operations = ["validate", "edit"] + (arguments.contains("--bulk") && count == 5_000 ? ["bulk-20"] : [])
            for operation in operations {
                var times: [Double] = []
                var final: DocumentFormatting?
                for iteration in 0...repetitions {
                    let start = DispatchTime.now().uptimeNanoseconds
                    let result: DocumentFormatting
                    if operation == "validate" { result = try formatting.validated(for: text) }
                    else if operation == "edit" { result = try formatting.replacingCharacters(in: NSRange(location: offset, length: 1), with: "XYZ") }
                    else {
                        #if PERF_BASELINE
                        var sequential = formatting
                        for edit in edits.reversed() {
                            sequential = try sequential.replacingCharacters(in: NSRange(location: edit.range.start, length: edit.range.length), with: edit.replacement)
                        }
                        result = sequential
                        #else
                        result = try formatting.replacingAll(edits)
                        #endif
                    }
                    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                    sink &+= result.spans.count + result.paragraphs.count
                    if iteration > 0 { times.append(elapsed) }
                    final = result
                }
                let result = final!
                var fingerprint: UInt64 = 14_695_981_039_346_656_037
                func add(_ value: Int) { fingerprint = (fingerprint ^ UInt64(value)) &* 1_099_511_628_211 }
                for unit in result.sourceText.utf16 { add(Int(unit)) }
                for span in result.spans {
                    add(span.start); add(span.length); add(span.style.bold == true ? 1 : 0); add(span.style.italic == true ? 1 : 0)
                }
                for paragraph in result.paragraphs { add(paragraph.start); add(paragraph.length); add(paragraph.headingLevel ?? 0) }
                let sorted = times.sorted()
                cases.append(["operation": operation, "utf16Units": text.utf16.count, "spans": spans.count,
                              "paragraphs": paragraphs.count, "repetitions": repetitions,
                              "medianMilliseconds": sorted[sorted.count / 2], "minimumMilliseconds": sorted[0],
                              "maximumMilliseconds": sorted[sorted.count - 1], "fingerprint": String(fingerprint)])
            }
        }
        let report: [String: Any] = ["platform": ProcessInfo.processInfo.operatingSystemVersionString,
            "note": "Portable release benchmark; excludes AppKit, Metal and file I/O. One warm-up per case. Compare only on the same host.",
            "sink": sink, "cases": cases]
        FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]))
        FileHandle.standardOutput.write(Data([10]))
    }
}
