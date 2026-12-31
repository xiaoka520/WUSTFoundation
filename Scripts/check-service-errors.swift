// Run via Scripts/check-service-errors.sh with Xcode's host SwiftSyntax.
import Foundation
import SwiftParser
import SwiftSyntax

final class Audit: SyntaxVisitor {
    var file = ""
    var count = 0
    var uncovered = [String]()

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        guard node.modifiers.contains(where: { $0.name.text == "public" }),
              node.signature.effectSpecifiers?.throwsClause != nil, let body = node.body else { return .skipChildren }
        // Value arithmetic, Codable and host-provided key storage have separate contracts.
        guard node.name.text != "encode", !file.contains("/Authentication/OTP/"),
              !file.contains("/Timetable/Models/") else { return .skipChildren }
        let source = body.trimmedDescription
        count += 1
        let readSession = file.hasSuffix("/CampusCardReadSession.swift") &&
            (source.contains("try await read(") || node.name.text == "replacement")
        if !readSession && !source.contains(".outward(error)") && !source.contains("trace.run {") &&
            !source.contains("trace.map(error)") {
            uncovered.append("\(file) \(node.name.text)")
        }
        return .skipChildren
    }
}

let audit = Audit(viewMode: .sourceAccurate)
for path in CommandLine.arguments.dropFirst() {
    audit.file = path
    audit.walk(Parser.parse(source: try String(contentsOfFile: path, encoding: .utf8)))
}
print("Public throwing service methods: \(audit.count)")
for entry in audit.uncovered { print("Check error handling: \(entry)") }
if audit.count == 0 || !audit.uncovered.isEmpty { exit(1) }
