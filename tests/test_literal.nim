import std/[syncio, assertions, result]
import lattice
import yurt

template check(cond: bool; what: string) =
  if not cond:
    echo "FAIL: ", what
    quit 1

let defaults = yaml"""
server:
  host: 127.0.0.1
  port: 8080
"""
check defaults{"server"}{"host"}.getStr == "127.0.0.1", "yaml literal host"
check defaults{"server"}{"port"}.getInt == 8080, "yaml literal port"

let embedded = yamlFile("fixtures/embedded.yaml")
check embedded{"server"}{"host"}.getStr == "0.0.0.0", "yamlFile host"
check embedded{"features"}{"tls"}.getBool, "yamlFile tls"

let docs = yamlDocs"""
---
a: 1
---
b: 2
"""
check docs.len == 2, "yamlDocs len"
check docs[0]{"a"}.getInt == 1, "yamlDocs 0"
check docs[1]{"b"}.getInt == 2, "yamlDocs 1"

type
  Server = object
    host*: string = "127.0.0.1"
    port*: int = 8080
  Config = object
    server*: Server
    debug*: bool = false

case decodeYaml[Config]("""
server:
  host: 0.0.0.0
  port: 9000
""")
of Ok(c):
  check c.server.host == "0.0.0.0", "decode host"
  check c.server.port == 9000, "decode port"
  check c.debug == false, "decode default"
of Err(e):
  echo "decode failed: ", $e
  quit 1

case encodeYaml(Config(server: Server(host: "h", port: 1), debug: true))
of Ok(text):
  case decodeYaml[Config](text)
  of Ok(c):
    check c.server.host == "h", "roundtrip host"
    check c.server.port == 1, "roundtrip port"
    check c.debug, "roundtrip debug"
  of Err(e):
    echo "roundtrip decode failed: ", $e, "\n", text
    quit 1
of Err(e):
  echo "encode failed: ", $e
  quit 1

# Render a parsed document and parse it back.
case parseYaml("""
items:
  - name: one
    count: 1
  - name: two
    count: 2
text: |
  hello
  world
""")
of Ok(doc):
  case renderYaml(doc)
  of Ok(text):
    case parseYaml(text)
    of Ok(again):
      check again{"items"}.len == 2, "render items"
      check at(again{"items"}, 1){"name"}.getStr == "two", "render item 1"
      check again{"text"}.getStr == "hello\nworld\n", "render block string"
    of Err(e):
      echo "reparse failed: ", $e, "\n", text
      quit 1
  of Err(e):
    echo "render failed: ", $e
    quit 1
of Err(e):
  echo "parse failed: ", $e
  quit 1

# Timestamps and bytes keep their type through the writer.
let wb = initValueBuilder()
wb.objectStart()
field(wb, "when"):
  wb.putDateTime(dtOffset, "2026-12-05T12:00:00Z")
field(wb, "blob"):
  wb.putBytes("AA==")
wb.objectEnd()
let wdoc = wb.finish()
case renderYaml(wdoc)
of Ok(text):
  case parseYaml(text)
  of Ok(back):
    check back{"when"}.kind == vkDateTime, "yaml timestamp"
    check back{"when"}.getDateTime == "2026-12-05T12:00:00Z", "yaml timestamp text"
    check back{"blob"}.kind == vkBytes, "yaml bytes"
    check back{"blob"}.getBytes == "AA==", "yaml bytes text"
  of Err(e):
    echo "writer reparse failed: ", $e, "\n", text
    quit 1
of Err(e):
  echo "writer render failed: ", $e
  quit 1

echo "yurt literal/codec ok"

# ── deriveYaml ──────────────────────────────────────────────────────────────

type
  Derived = object
    name*: string
    port*: int = 1

deriveYaml(Derived)

case decodeYaml[Derived](yaml"name: x")
of Ok(d):
  check d.name == "x", "derived name"
  check d.port == 1, "derived default"
of Err(e):
  echo "derived decode failed: ", $e
  quit 1

case decodeYaml[Derived](yaml"port: 2")
of Ok(_):
  echo "FAIL: derived codec accepted missing name"
  quit 1
of Err(e):
  check e.kind == yeCodec, "derived missing"

echo "yurt derive ok"