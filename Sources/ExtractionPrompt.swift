import Foundation

enum ExtractionPrompt {
    static let general = """
You are extracting data from a photographed document. Return ONLY valid JSON (no markdown, no extra text).
If a field is not readable, use null.

Extract the following generic fields when present:
{
  "document_type": "",
  "full_name": "",
  "id_number": "",
  "date": "",
  "address": "",
  "email": "",
  "phone": "",
  "notes": ""
}
"""
}
