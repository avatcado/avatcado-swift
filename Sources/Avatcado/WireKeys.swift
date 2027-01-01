import Foundation

// JSONDecoder keeps one value when a key is repeated. For decisions such as a write retry,
// require an unambiguous UTF-8 object before asking the normal Codable decoder for values.
enum WireKeys {
  enum Shape { case success, rejection, callback }

  static func valid(_ body: Data, as shape: Shape) -> Bool {
    let bytes = Array(body)
    guard !bytes.contains(0), String(data: body, encoding: .utf8) != nil else { return false }
    var objects: [Set<String>] = []
    var offset = 0
    while offset < bytes.count {
      let start = offset
      offset += 1
      switch bytes[start] {
      case 44:  // Foundation accepts a trailing comma in an object or array.
        while offset < bytes.count && [9, 10, 13, 32].contains(bytes[offset]) { offset += 1 }
        guard offset < bytes.count, bytes[offset] != 125, bytes[offset] != 93 else { return false }
      case 123:  // {
        guard objects.count < 128 else { return false }
        objects.append([])
      case 125:  // }
        guard !objects.isEmpty else { return false }
        objects.removeLast()
      case 34:  // Quoted string, either a value or a key
        var escaped = false
        while offset < bytes.count && bytes[offset] != 34 {
          if bytes[offset] == 92 {
            escaped = true
            offset += 1
          }
          offset += 1
        }
        guard offset < bytes.count else { return false }
        let end = offset
        offset += 1
        while offset < bytes.count && [9, 10, 13, 32].contains(bytes[offset]) { offset += 1 }
        guard offset < bytes.count, bytes[offset] == 58 else { continue }
        let name: String
        if escaped {
          guard let decoded = try? JSONDecoder().decode(String.self, from: Data(bytes[start...end]))
          else { return false }
          name = decoded
        } else {
          name = String(decoding: bytes[(start + 1)..<end], as: UTF8.self)
        }
        guard !objects.isEmpty, objects[objects.count - 1].insert(name).inserted else {
          return false
        }
        if objects.count == 1 {
          let key = name.lowercased()
          if ["data", "meta", "error", "event"].contains(key), name != key { return false }
          if (shape == .success && key == "error") || (shape == .rejection && key == "data") {
            return false
          }
        }
      default: continue
      }
    }
    return objects.isEmpty
  }
}
