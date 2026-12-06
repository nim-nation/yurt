import std/[syncio, result, strutils]
import lattice
import yurt/parse

proc main() =
  var manifest = ""
  try:
    manifest = readFile("tests/vendor/yaml-test-suite/MANIFEST")
  except:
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
    let path = "tests/vendor/yaml-test-suite/" & id & "/in.yaml"
    inc checks
    case parseYamlFile(path)
    of Ok(_):
      if kind == "invalid":
        echo "FAIL: accepted invalid ", id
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