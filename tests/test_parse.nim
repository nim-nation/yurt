import std/[syncio, assertions, result]
import lattice
import yurt/parse
import yurt/options
import yurt/error

template check(cond: bool; what: string) =
  if not cond:
    echo "FAIL: ", what
    quit 1

proc mustParse(text: string): ValueNode =
  case parseYaml(text)
  of Ok(root): root
  of Err(e):
    echo "parse failed: ", $e
    quit 1

let text = """# a comment
name: demo
enabled: true
port: 8080
ratio: 0.5
tags:
  - alpha
  - beta
nested:
  key: value
  list: [1, 2, 3]
  point: {x: 1, y: 2}
multi: |
  line one
  line two
folded: >
  hello
  world
quoted: 'it''s'
double: "a\tb"
anchored: &base
  host: localhost
  port: 9000
aliased: *base
merged:
  <<: *base
  port: 9100
empty:
indentless:
- one
- two
people:
  - name: Ada
    age: 36
  - name: Bob
    age: 40
tagged: !!timestamp 2026-12-05T12:00:00Z
stringtag: !!str 123
"""

let root = mustParse(text)
check root{"name"}.getStr == "demo", "name"
check root{"enabled"}.getBool, "enabled"
check root{"port"}.getInt == 8080, "port"
check root{"ratio"}.getFloat == 0.5, "ratio"
check len(root{"tags"}) == 2, "tags"
check at(root{"tags"}, 0).getStr == "alpha", "tags[0]"
check root{"nested"}{"key"}.getStr == "value", "nested key"
check at(root{"nested"}{"list"}, 2).getInt == 3, "nested list"
check root{"nested"}{"point"}{"y"}.getInt == 2, "flow point"
check root{"multi"}.getStr == "line one\nline two\n", "literal block"
check root{"folded"}.getStr == "hello world\n", "folded block"
check root{"quoted"}.getStr == "it's", "single quote"
check root{"double"}.getStr == "a\tb", "double quote"
check root{"aliased"}{"host"}.getStr == "localhost", "alias"
check root{"merged"}{"host"}.getStr == "localhost", "merge host"
check root{"merged"}{"port"}.getInt == 9100, "merge override"
check root{"empty"}.kind == vkNull, "empty null"
check len(root{"indentless"}) == 2, "indentless seq"
check at(root{"people"}, 0){"name"}.getStr == "Ada", "people[0]"
check at(root{"people"}, 1){"age"}.getInt == 40, "people[1]"
check root{"tagged"}.kind == vkDateTime, "timestamp tag"
check root{"stringtag"}.getStr == "123", "str tag"

# Multi-document.
case parseYamlDocs("""---
a: 1
---
b: 2
""")
of Ok(docs):
  check docs.len == 2, "docs len"
  check docs[0]{"a"}.getInt == 1, "doc 0"
  check docs[1]{"b"}.getInt == 2, "doc 1"
of Err(e):
  echo "docs failed: ", $e
  quit 1

# Single-document API rejects a stream.
case parseYaml("---\na: 1\n---\nb: 2\n")
of Ok(_): echo "FAIL: parseYaml accepted a multi-doc stream"; quit 1
of Err(_): discard

# Invalid documents.
proc mustFail(text, what: string) =
  case parseYaml(text)
  of Ok(_):
    echo "FAIL: accepted invalid YAML: ", what
    quit 1
  of Err(_): discard

mustFail("a: 1\na: 2\n", "duplicate key")
mustFail("123: x\n", "non-string key")
mustFail("a: *missing\n", "unknown alias")
mustFail("a: !!unknown x\n", "unknown tag")
mustFail("a: [1, 2\n", "unclosed flow")
mustFail("a:\n\tb: 1\n", "tab indentation")

# Tags and anchors in the subset.
let taggedBlock = mustParse("text: !!str |\n  hello\n")
check taggedBlock{"text"}.getStr == "hello\n", "tagged block"
mustFail("!!str [a]\n", "tag on collection")
mustFail("! a: 1\n", "tag on key")
mustFail("&k key: value\n", "anchor on key")
mustFail("[!!str a]\n", "tag in flow")

# BOM and CRLF.
var bom = ""
bom.add char(0xEF)
bom.add char(0xBB)
bom.add char(0xBF)
bom.add "a: 1\n"
case parseYaml(bom)
of Ok(doc):
  check doc{"a"}.getInt == 1, "BOM"
of Err(e):
  echo "BOM failed: ", $e
  quit 1
let crlf = mustParse("a: 1\r\nb: 2\r\n")
check crlf{"b"}.getInt == 2, "CRLF"

# ── Limits ──────────────────────────────────────────────────────────────────

proc mustFailLimits(text, what: string; opts: YurtOptions) =
  case parseYaml(text, "", opts)
  of Ok(_):
    echo "FAIL: limit not enforced: ", what
    quit 1
  of Err(e):
    check e.kind == yeLimit, what & " kind"

var lim = defaultYurtOptions()
lim.maxBytes = 3
mustFailLimits("a: 1\n", "maxBytes", lim)
lim = defaultYurtOptions()
lim.maxScalarLen = 3
mustFailLimits("a: 12345\n", "maxScalarLen", lim)
lim = defaultYurtOptions()
lim.maxDepth = 2
mustFailLimits("a:\n  b:\n    c: 1\n", "maxDepth", lim)
lim = defaultYurtOptions()
lim.maxDocuments = 1
case parseYamlDocs("---\na: 1\n---\nb: 2\n", "", lim)
of Ok(_):
  echo "FAIL: maxDocuments not enforced"
  quit 1
of Err(e):
  check e.kind == yeLimit, "maxDocuments kind"
lim = defaultYurtOptions()
lim.maxAliasNodes = 1
mustFailLimits("base: &b\n  a: 1\n  c: 2\ncopy: *b\n", "maxAliasNodes", lim)

echo "yurt parse ok"