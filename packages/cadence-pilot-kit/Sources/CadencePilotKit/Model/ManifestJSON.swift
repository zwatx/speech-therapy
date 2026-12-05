import Foundation

/// Writes the manifest with keys in the schema's order. JSONEncoder does not keep property
/// order on every OS version, and a manifest that reads like the schema is easier for the
/// study team to check by eye. Decoding uses the Codable conformances; a test round-trips the
/// two so they cannot drift.
indirect enum JSONValue {
  case object([(String, JSONValue)])
  case array([JSONValue])
  case string(String)
  case int(Int)
  case double(Double)
  case bool(Bool)
  case null

  static func optional(_ s: String?) -> JSONValue { s.map(JSONValue.string) ?? .null }
  static func optional(_ d: Double?) -> JSONValue { d.map(JSONValue.double) ?? .null }
  static func strings(_ a: [String]) -> JSONValue { .array(a.map(JSONValue.string)) }

  func render(indent: Int = 0) -> String {
    let pad = String(repeating: "  ", count: indent), inner = String(repeating: "  ", count: indent + 1)
    switch self {
    case .object(let pairs):
      if pairs.isEmpty { return "{}" }
      return "{\n" + pairs.map { "\(inner)\(Self.quote($0.0)): \($0.1.render(indent: indent + 1))" }.joined(separator: ",\n") + "\n\(pad)}"
    case .array(let items):
      if items.isEmpty { return "[]" }
      if items.allSatisfy(\.isScalar) { return "[" + items.map { $0.render() }.joined(separator: ", ") + "]" }
      return "[\n" + items.map { inner + $0.render(indent: indent + 1) }.joined(separator: ",\n") + "\n\(pad)]"
    case .string(let s): return Self.quote(s)
    case .int(let i): return String(i)
    case .double(let d): return d.isFinite ? "\(d)" : "null"
    case .bool(let b): return b ? "true" : "false"
    case .null: return "null"
    }
  }

  private var isScalar: Bool {
    switch self {
    case .object, .array: false
    default: true
    }
  }

  static func quote(_ s: String) -> String {
    var out = "\""
    for scalar in s.unicodeScalars {
      switch scalar {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "\n": out += "\\n"
      case "\r": out += "\\r"
      case "\t": out += "\\t"
      case _ where scalar.value < 0x20: out += String(format: "\\u%04x", scalar.value)
      default: out.unicodeScalars.append(scalar)
      }
    }
    return out + "\""
  }
}

extension ExportManifest {
  var json: JSONValue {
    .object([
      ("schema", .string(schema)),
      ("study_id", .string(studyID)),
      ("participant_code", .string(participantCode)),
      ("visit", .int(visit)),
      ("stratum", .string(stratum.rawValue)),
      ("age_years", .int(ageYears)),
      ("age_band", .string(ageBand)),
      ("session_date", .string(sessionDate)),
      ("app_build", .string(appBuild)),
      ("device_model", .string(deviceModel)),
      ("wordlist_id", .string(wordlistID)),
      ("visit_plan_id", .string(visitPlanID)),
      ("consent", .object([
        ("parent_consent_version", .string(consent.parentConsentVersion)),
        ("child_assent", .bool(consent.childAssent)),
        ("administered_by", .string(consent.administeredBy.rawValue)),
      ])),
      ("blocks", .array(blocks.map(\.json))),
      ("guards", .array(guards.map(\.json))),
      ("anchors", .array(anchors.map(\.json))),
      ("notes", .string(notes)),
    ])
  }
}

extension Block {
  var json: JSONValue {
    .object([
      ("block_id", .string(blockID)),
      ("kind", .string(kind.rawValue)),
      ("word", .string(word)),
      ("pronunciation", .strings(pronunciation)),
      ("target_index", .int(targetIndex)),
      ("target_phone", .string(targetPhone)),
      ("position", .string(position)),
      ("status", .string(status.rawValue)),
      ("attempts", .array(attempts.map(\.json))),
    ])
  }
}

extension Attempt {
  var json: JSONValue {
    .object([
      ("attempt_id", .string(attemptID)),
      ("n", .int(n)),
      ("file", .optional(file)),
      ("duration_s", .optional(durationS)),
      ("status", .string(status.rawValue)),
    ])
  }
}

extension GuardTrial {
  var json: JSONValue {
    .object([
      ("guard_id", .string(guardID)),
      ("type", .string(type.rawValue)),
      ("prompted_word", .string(promptedWord)),
      ("pronunciation", .strings(pronunciation)),
      ("target_index", .int(targetIndex)),
      ("target_phone", .string(targetPhone)),
      ("spoken_word", .optional(spokenWord)),
      ("file", .optional(file)),
      ("status", .string(status.rawValue)),
    ])
  }
}
