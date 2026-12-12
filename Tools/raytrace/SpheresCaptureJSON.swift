import Foundation

private enum SpheresCaptureJSONError: Error {
    case duplicateKey, trailingComma
}

/// Foundation validates the input shape and field types but can silently discard
/// duplicate members and accept trailing commas. Check the original tokens too.
func decodeSpheresCaptureJSON<Value: Decodable>(_ type: Value.Type, from json: String) throws -> Value {
    let decoder = JSONDecoder()
    let decoded = try decoder.decode(type, from: Data(json.utf8))
    let tokens = #/"(?:[^"\\]|\\.)*"|[{}\[\]:,]|[^\s{}\[\]:,"]+/#.matchingSemantics(.unicodeScalar)
    var objectKeys: [Set<String>?] = []
    var previous: Substring?
    for match in json.matches(of: tokens) {
        let token = match.output
        switch token {
        case "{": objectKeys.append([])
        case "[": objectKeys.append(nil)
        case "}", "]":
            guard previous != "," else { throw SpheresCaptureJSONError.trailingComma }
            objectKeys.removeLast()
        default:
            if token.utf8.first == 0x22, previous == "{" || previous == ",",
                let level = objectKeys.indices.last, objectKeys[level] != nil
            {
                let key = try decoder.decode(String.self, from: Data(token.utf8))
                guard objectKeys[level]?.insert(key).inserted == true else {
                    throw SpheresCaptureJSONError.duplicateKey
                }
            }
        }
        previous = token
    }
    return decoded
}
