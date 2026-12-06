import std/[syncio, result, strutils, json]
import lattice
import lattice/json
import yurt/parse

proc matchValue(n: ValueNode; j: JsonNode): bool =
  case j.kind
  of JNull:
    n.kind == vkNull
  of JBool:
    n.kind == vkBool and n.getBool == j.getBool
  of JInt:
    n.kind == vkInt and n.getInt == j.getInt
  of JFloat:
    (n.kind == vkFloat or n.kind == vkInt) and n.getFloat == j.getFloat
  of JString:
    n.kind == vkString and n.getStr == j.getStr
  of JArray:
    if n.kind != vkArray or n.len != j.len: return false
    for i in 0..<j.len:
      if not matchValue(at(n, i), j.elem(i)): return false
    true
  of JObject:
    if n.kind != vkObject or n.len != j.len: return false
    for m in members(n):
      if not matchValue(m[1], j{m[0]}): return false
    true

proc readOptional(path: string; text: var string): bool =
  try:
    text = readFile(path)
    result = true
  except:
    result = false

proc main() =
  var manifest = ""
  if not readOptional("tests/vendor/yaml-test-suite/MANIFEST", manifest):
    echo "cannot read the yaml-test-suite manifest"
    quit 1
  var failures = 0
  var checks = 0
  for line in manifest.splitLines:
    let trimmed = line.strip
    if trimmed.len == 0 or trimmed[0] == '#': continue
    let parts = trimmed.splitWhitespace
    if parts.len < 2: continue
    let kind = parts[0]
    let id = parts[1]
    let dir = "tests/vendor/yaml-test-suite/" & id
    inc checks
    case parseYamlFile(dir & "/in.yaml")
    of Ok(doc):
      if kind == "invalid":
        echo "FAIL: accepted invalid ", id
        inc failures
      else:
        var expectedText = ""
        if readOptional(dir & "/in.json", expectedText):
          var expected = parseJson(expectedText)
          if not matchValue(doc, expected.root):
            echo "FAIL: value mismatch: ", id
            inc failures
    of Err(e):
      if kind == "valid":
        echo "FAIL: rejected valid ", id, ": ", $e
        inc failures
  if failures > 0:
    echo $failures & " of " & $checks & " yaml-test-suite fixtures failed"
    quit 1
  echo "yurt conformance ok (", checks, " fixtures)"

main()