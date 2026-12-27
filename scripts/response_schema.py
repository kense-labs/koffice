"""Assertions for the machine-readable schemas returned by the CLI."""
import re


def matches(rule, value, definitions=None):
    """Check the JSON Schema keywords used in KOffice response tests."""
    if definitions is None:
        definitions = rule.get("definitions", {}) if isinstance(rule, dict) else {}
    if isinstance(rule, bool):
        return rule
    known = {"type", "const", "enum", "minimum", "maximum", "minLength", "pattern", "required",
             "properties", "additionalProperties", "minItems", "maxItems", "items", "description",
             "allOf", "if", "then", "else", "oneOf", "definitions", "$ref", "maxLength"}
    if rule.keys() - known:
        raise AssertionError(f"Unchecked keywords {rule.keys() - known}")
    if "$ref" in rule:
        prefix = "#/definitions/"
        ref = rule["$ref"]
        if len(rule) != 1 or not ref.startswith(prefix):
            raise AssertionError(f"Unexpected reference {rule}")
        return matches(definitions[ref[len(prefix):]], value, definitions)
    if "oneOf" in rule and sum(matches(schema, value, definitions) for schema in rule["oneOf"]) != 1:
        return False
    if "type" in rule:
        types = {"boolean": bool, "integer": int, "string": str, "array": list, "object": dict, "null": type(None)}
        choices = rule["type"] if isinstance(rule["type"], list) else [rule["type"]]
        if not any(type(value) is types[kind] for kind in choices):
            return False
    if "const" in rule and rule["const"] != value or "enum" in rule and value not in rule["enum"]:
        return False
    if type(value) is int and not rule.get("minimum", value) <= value <= rule.get("maximum", value):
        return False
    if isinstance(value, str):
        if len(value) > rule.get("maxLength", len(value)):
            return False
        if len(value) < rule.get("minLength", 0) or "pattern" in rule and not re.search(rule["pattern"], value):
            return False
    if isinstance(value, list):
        if not rule.get("minItems", 0) <= len(value) <= rule.get("maxItems", len(value)):
            return False
        if not all(matches(rule.get("items", True), item, definitions) for item in value):
            return False
    if isinstance(value, dict):
        if set(rule.get("required", [])) - value.keys():
            return False
        for key, item in value.items():
            child = rule.get("properties", {}).get(key, rule.get("additionalProperties", True))
            if not matches(child, item, definitions):
                return False
    if "if" in rule and not matches(rule.get("then" if matches(rule["if"], value, definitions) else "else", True), value, definitions):
        return False
    return all(matches(part, value, definitions) for part in rule.get("allOf", []))
