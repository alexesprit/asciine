import Foundation

package let files = FileManager.default

package struct CommandError: LocalizedError {
    package let message: String
    package init(_ message: String) { self.message = message }
    package var errorDescription: String? { message }
}

package func launch(_ command: [String], directory: URL? = nil, output: Any? = nil, errors: Any? = nil) throws
    -> Process
{
    let process = Process()
    process.executableURL = URL(fileURLWithPath: command[0])
    process.arguments = Array(command.dropFirst())
    process.currentDirectoryURL = directory
    process.standardOutput = output
    process.standardError = errors
    try process.run()
    return process
}

package func commandOutput(_ command: [String], directory: URL? = nil, mergeErrors: Bool = false) throws -> (
    String, Int32
) {
    let pipe = Pipe()
    let process = try launch(command, directory: directory, output: pipe, errors: mergeErrors ? pipe : nil)
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (String(decoding: data, as: UTF8.self), process.terminationStatus)
}

package func capture(_ command: [String], directory: URL? = nil) throws -> String {
    let (output, status) = try commandOutput(command, directory: directory)
    guard status == 0 else {
        throw CommandError("\(command.joined(separator: " ")) exited with status \(status).")
    }
    return output
}

package func json(_ value: Any, pretty: Bool = true) throws -> Data {
    var options: JSONSerialization.WritingOptions = [.sortedKeys, .fragmentsAllowed]
    if pretty { options.insert(.prettyPrinted) }
    return try JSONSerialization.data(withJSONObject: value, options: options) + Data([10])
}

package func options(_ arguments: ArraySlice<String>, values: Set<String>, switches: Set<String> = []) throws
    -> [String:
    String]
{
    var pending = arguments
    var parsed: [String: String] = [:]
    while let option = pending.popFirst() {
        guard parsed[option] == nil else { throw CommandError("Repeated option \(option).") }
        if switches.contains(option) {
            parsed[option] = ""
        } else if values.contains(option), let value = pending.popFirst(), !value.hasPrefix("--") {
            parsed[option] = value
        } else {
            throw CommandError("Unknown option or missing value for \(option).")
        }
    }
    return parsed
}

package func matches(_ pattern: String, in text: String, options: NSRegularExpression.Options = []) -> [[String]] {
    let regex = try! NSRegularExpression(pattern: pattern, options: options)
    let source = text as NSString
    return regex.matches(in: text, range: NSRange(location: 0, length: source.length)).map { match in
        (0..<match.numberOfRanges).map { index in
            let range = match.range(at: index)
            return range.location == NSNotFound ? "" : source.substring(with: range)
        }
    }
}
