//
//  LexicalEntrySchema.swift
//  R-Flashcards
//
//  输出 JSON Schema（strict：所有字段都必须出现，可选字段用 null）。
//  与 `Scripts/lexical_entry.schema.json` 保持一致（有单元测试比对）；运行时不读脚本目录。
//

import Foundation

nonisolated enum LexicalEntrySchema {
    static let json = #"""
    {
      "type": "object", "additionalProperties": false,
      "required": ["language","lemma","pos","senses","examples","pronunciation","english","italian","morphology"],
      "properties": {
        "language": {"type": "string", "enum": ["en","it"]},
        "lemma": {"type": "string"},
        "pos": {"type": "string", "enum": ["noun","verb","adj","adv","prep","conj","pron","det","interj","phrase","other"]},
        "senses": {"type": "array", "items": {"type": "object", "additionalProperties": false,
          "required": ["definition","glossZh","register","frequency","matchesCapture"],
          "properties": {
            "definition": {"type": "string"}, "glossZh": {"type": "string"},
            "register": {"type": "string", "enum": ["neutral","formal","informal"]},
            "frequency": {"type": "string", "enum": ["common","uncommon","rare"]},
            "matchesCapture": {"type": "boolean"}}}},
        "examples": {"type": "array", "items": {"type": "object", "additionalProperties": false,
          "required": ["sentence","translationZh"],
          "properties": {"sentence": {"type": "string"}, "translationZh": {"type": ["string","null"]}}}},
        "pronunciation": {"type": "object", "additionalProperties": false,
          "required": ["ipaUS","ipaUK","syllabification","fromDictionary"],
          "properties": {"ipaUS": {"type": ["string","null"]}, "ipaUK": {"type": ["string","null"]},
            "syllabification": {"type": ["string","null"]},
            "fromDictionary": {"type": "boolean"}}},
        "english": {"anyOf": [{"type": "null"}, {"type": "object", "additionalProperties": false,
          "required": ["isPhrasalVerb","baseVerb","particle"],
          "properties": {"isPhrasalVerb": {"type": "boolean"}, "baseVerb": {"type": "string"}, "particle": {"type": "string"}}}]},
        "italian": {"anyOf": [{"type": "null"}, {"type": "object", "additionalProperties": false,
          "required": ["gender","number","pluralForm","verbNotes"],
          "properties": {"gender": {"type": ["string","null"], "enum": ["masculine","feminine",null]},
            "number": {"type": ["string","null"], "enum": ["singular","plural",null]},
            "pluralForm": {"type": ["string","null"]}, "verbNotes": {"type": ["string","null"]}}}]},
        "morphology": {"type": "object", "additionalProperties": false, "required": ["variants","notes"],
          "properties": {"variants": {"type": "array", "items": {"type": "string"}}, "notes": {"type": "string"}}}
      }
    }
    """#

    /// 解析后的 schema 对象（放进请求体）
    static func object() throws -> Any {
        try JSONSerialization.jsonObject(with: Data(json.utf8))
    }
}
