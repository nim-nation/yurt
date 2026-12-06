## yurt/parse — a pragmatic YAML 1.2 reader.
##
## The subset is the one configuration files actually use: block mappings and
## sequences, single-line flow collections, plain/single/double-quoted
## scalars, literal and folded block scalars, comments, anchors/aliases,
## merge keys, multi-document streams and the YAML 1.2 core schema. Anything
## outside the subset fails with a precise error instead of being misread.
##
## The parser is line-oriented for blocks and character-oriented for flow
## collections. Nodes are built in a small mutable tree and emitted once into
## a `lattice.ValueNode`, keeping the NIF buffer append-only.

when defined(nimony):
  {.feature: "lenientnils".}

import std/[result, tables, parseutils, unicode, syncio, assertions, strutils]
import lattice
import yurt/error
import yurt/options

type
  NodeKind = enum
    nkNull, nkBool, nkInt, nkFloat, nkString, nkDate, nkBytes, nkSeq, nkMap

  Node = ref object
    line, col: int
    case kind: NodeKind
    of nkNull:
      discard
    of nkBool:
      b: bool
    of nkInt:
      i: int64
    of nkFloat:
      f: float64
    of nkString:
      s: string
    of nkDate:
      dt: Timestamp
    of nkBytes:
      bytes: string
    of nkSeq:
      items: seq[Node]
    of nkMap:
      values: Table[string, Node]
      order: seq[string]
      explicitKeys: Table[string, bool]

  YLine = object
    raw: string       # original line, no line break
    text: string      # comment stripped, right trimmed
    number: int

  Parser = object
    lines: seq[YLine]
    idx: int
    opts: YurtOptions
    anchors: Table[string, Node]
    aliasCount: int
    depth: int
    path: string
    err: YurtError

# ── Node helpers ───────────────────────────────────────────────────────────

proc newNull(line, col: int): Node =
  Node(kind: nkNull, line: line, col: col)

proc newBool(v: bool; line, col: int): Node =
  Node(kind: nkBool, b: v, line: line, col: col)

proc newInt(v: int64; line, col: int): Node =
  Node(kind: nkInt, i: v, line: line, col: col)

proc newFloat(v: float64; line, col: int): Node =
  Node(kind: nkFloat, f: v, line: line, col: col)

proc newString(v: string; line, col: int): Node =
  Node(kind: nkString, s: v, line: line, col: col)

proc newDate(v: Timestamp; line, col: int): Node =
  Node(kind: nkDate, dt: v, line: line, col: col)

proc newBytes(v: string; line, col: int): Node =
  Node(kind: nkBytes, bytes: v, line: line, col: col)

proc newSeqNode(line, col: int): Node =
  Node(kind: nkSeq, items: @[], line: line, col: col)

proc newMap(line, col: int): Node =
  Node(kind: nkMap, values: initTable[string, Node](), order: @[],
       explicitKeys: initTable[string, bool](), line: line, col: col)

proc mapHas(n: Node; key: string): bool =
  n.values.hasKey(key)

proc mapGet(n: Node; key: string): Node =
  if n.values.hasKey(key): n.values.getOrDefault(key) else: nil

proc mapSet(n: Node; key: string; v: Node) =
  if not n.values.hasKey(key):
    n.order.add key
  n.values[key] = v

# ── Errors and line helpers ────────────────────────────────────────────────

proc fail(p: var Parser; kind: YurtErrorKind; msg: string;
          line = -1; col = -1; offset = -1) =
  if p.err.kind != yeNone: return
  p.err = YurtError(kind: kind, message: msg,
                    line: (if line >= 0: line
                           elif p.idx < p.lines.len: p.lines[p.idx].number
                           else: 0),
                    col: (if col >= 0: col else: 1),
                    offset: (if offset >= 0: offset else: p.idx),
                    path: p.path)

func hasErr(p: Parser): bool {.inline.} = p.err.kind != yeNone

func atEnd(p: Parser): bool {.inline.} = p.idx >= p.lines.len

proc skipBlank(p: var Parser) =
  while p.idx < p.lines.len and p.lines[p.idx].text.len == 0:
    inc p.idx

func indentOf(s: string): int =
  result = 0
  while result < s.len and s[result] == ' ': inc result
  if result < s.len and s[result] == '\t': return -1

proc lineIndent(p: var Parser): int =
  if p.idx >= p.lines.len: return 0
  result = indentOf(p.lines[p.idx].text)
  if result < 0:
    fail(p, yeLex, "tab in indentation", p.lines[p.idx].number, 1)
    result = 0

proc trimRight(s: string): string =
  var last = s.len - 1
  while last >= 0 and (s[last] == ' ' or s[last] == '\t'): dec last
  result = ""
  if last >= 0:
    for i in 0..last: result.add s[i]

proc trimLeft(s: string): string =
  var first = 0
  while first < s.len and (s[first] == ' ' or s[first] == '\t'): inc first
  result = ""
  for i in first..<s.len: result.add s[i]

func prefixOf(s: string; stopAt: int): string =
  result = ""
  var i = 0
  while i < stopAt and i < s.len:
    result.add s[i]
    inc i

func fromIndex(s: string; start: int): string =
  result = ""
  var i = start
  while i < s.len:
    result.add s[i]
    inc i

func sliceRange(s: string; first, last: int): string =
  result = ""
  var i = first
  while i < last and i < s.len:
    result.add s[i]
    inc i

proc stripComment(raw: string): string =
  var i = 0
  var single = false
  var dbl = false
  var depth = 0
  while i < raw.len:
    let c = raw[i]
    if single:
      if c == '\'': single = false
    elif dbl:
      if c == '\\': inc i
      elif c == '"': dbl = false
    else:
      case c
      of '\'': single = true
      of '"': dbl = true
      of '[', '{': inc depth
      of ']', '}': (if depth > 0: dec depth)
      of '#':
        if i == 0 or raw[i-1] == ' ' or raw[i-1] == '\t':
          return trimRight(prefixOf(raw, i))
      else: discard
    inc i
  trimRight(raw)

proc splitLines(p: var Parser; text: string) =
  var i = 0
  var number = 1
  var start = 0
  while i < text.len:
    if text[i] == '\n' or text[i] == '\r':
      var lineText = ""
      var k = start
      while k < i:
        lineText.add text[k]
        inc k
      p.lines.add YLine(raw: lineText, text: stripComment(lineText),
                        number: number)
      if text[i] == '\r':
        if i + 1 < text.len and text[i+1] == '\n': inc i
        else:
          fail(p, yeLex, "bare carriage return", number, 1)
      inc i
      start = i
      inc number
    else:
      inc i
  if start < text.len:
    var lineText = ""
    var k = start
    while k < text.len:
      lineText.add text[k]
      inc k
    p.lines.add YLine(raw: lineText, text: stripComment(lineText),
                      number: number)

# ── Scalar resolution ──────────────────────────────────────────────────────

func isDigit(c: char): bool {.inline.} = c >= '0' and c <= '9'

func isHex(c: char): bool =
  (c >= '0' and c <= '9') or (c >= 'a' and c <= 'f') or (c >= 'A' and c <= 'F')

func isOct(c: char): bool = c >= '0' and c <= '7'

func parseYamlInt(s: string; value: var int64): bool =
  if s.len == 0: return false
  var i = 0
  var negative = false
  if s[0] == '+' or s[0] == '-':
    negative = s[0] == '-'
    inc i
  if i >= s.len: return false
  if i + 1 < s.len and s[i] == '0' and (s[i+1] == 'x' or s[i+1] == 'o'):
    let base = if s[i+1] == 'x': 16'u64 else: 8'u64
    i += 2
    if i >= s.len: return false
    var v: uint64 = 0
    while i < s.len:
      let c = s[i]
      let d =
        if isDigit(c): uint64(ord(c) - ord('0'))
        elif c >= 'a' and c <= 'f': uint64(ord(c) - ord('a') + 10)
        elif c >= 'A' and c <= 'F': uint64(ord(c) - ord('A') + 10)
        else: uint64(high(int))
      if (base == 16 and not isHex(c)) or (base == 8 and not isOct(c)):
        return false
      if v > (uint64(high(int64)) - d) div base: return false
      v = v * base + d
      inc i
    if negative: return false # YAML's prefixed forms are non-negative
    value = int64(v)
    return true
  var v: uint64 = 0
  while i < s.len:
    if not isDigit(s[i]): return false
    let d = uint64(ord(s[i]) - ord('0'))
    if v > (uint64(high(int64)) - d) div 10: return false
    v = v * 10 + d
    inc i
  if negative:
    value = -int64(v)
  else:
    value = int64(v)
  true

func isNullWord(s: string): bool =
  s == "null" or s == "Null" or s == "NULL" or s == "~" or s.len == 0

func isBoolWord(s: string; value: var bool): bool =
  case s
  of "true", "True", "TRUE": value = true; true
  of "false", "False", "FALSE": value = false; true
  else: false

func isFloatWord(s: string; value: var float64): bool =
  case s
  of ".inf", ".Inf", ".INF", "+.inf", "+.Inf", "+.INF": value = Inf; true
  of "-.inf", "-.Inf", "-.INF": value = NegInf; true
  of ".nan", ".NaN", ".NAN": value = NaN; true
  else:
    if s.len == 0: return false
    var hasDot = false
    var hasExp = false
    for c in s:
      if c == '.': hasDot = true
      elif c == 'e' or c == 'E': hasExp = true
    if not (hasDot or hasExp): return false
    var v = 0.0
    let n = parseFloat(s, v)
    if n <= 0 or n != s.len: return false
    value = v
    true

proc resolvePlain(p: var Parser; text: string; tag: string;
                  line, col: int): Node =
  let s = trimLeft(trimRight(text))
  if s.len > p.opts.maxScalarLen:
    fail(p, yeLimit, "scalar is too long", line, col)
    return nil
  if tag.len > 0 and tag != "!":
    case tag
    of "!!str":
      return newString(s, line, col)
    of "!!int":
      var v = 0'i64
      if not parseYamlInt(s, v):
        fail(p, yeSemantic, "invalid !!int value: " & s, line, col)
        return nil
      return newInt(v, line, col)
    of "!!float":
      var v = 0.0
      if not isFloatWord(s, v):
        fail(p, yeSemantic, "invalid !!float value: " & s, line, col)
        return nil
      return newFloat(v, line, col)
    of "!!bool":
      var v = false
      if not isBoolWord(s, v):
        fail(p, yeSemantic, "invalid !!bool value: " & s, line, col)
        return nil
      return newBool(v, line, col)
    of "!!null":
      if not isNullWord(s):
        fail(p, yeSemantic, "invalid !!null value: " & s, line, col)
        return nil
      return newNull(line, col)
    of "!!timestamp":
      case parseTimestamp(s, tfYaml)
      of Ok(ts): return newDate(ts, line, col)
      of Err(e):
        fail(p, yeSemantic, e.message, line, col)
        return nil
    of "!!binary":
      if s.len == 0:
        fail(p, yeSemantic, "empty !!binary value", line, col)
        return nil
      return newBytes(s, line, col)
    else:
      fail(p, yeSemantic, "unsupported tag: " & tag, line, col)
      return nil
  if isNullWord(s): return newNull(line, col)
  var b = false
  if isBoolWord(s, b): return newBool(b, line, col)
  var f = 0.0
  if isFloatWord(s, f): return newFloat(f, line, col)
  var i = 0'i64
  if parseYamlInt(s, i): return newInt(i, line, col)
  newString(s, line, col)

# ── Quoted scalars ─────────────────────────────────────────────────────────

func hexVal(c: char): int =
  if isDigit(c): ord(c) - ord('0')
  elif c >= 'a' and c <= 'f': ord(c) - ord('a') + 10
  elif c >= 'A' and c <= 'F': ord(c) - ord('A') + 10
  else: -1

proc parseDoubleQuoted(p: var Parser; s: string; i: var int;
                       line, col: int): string =
  result = ""
  inc i
  while i < s.len:
    let c = s[i]
    if c == '"':
      inc i
      return
    if c == '\\':
      inc i
      if i >= s.len:
        fail(p, yeLex, "unterminated escape", line, col)
        return
      let e = s[i]
      case e
      of '0': result.add '\0'; inc i
      of 'a': result.add '\a'; inc i
      of 'b': result.add '\b'; inc i
      of 't', '\t': result.add '\t'; inc i
      of 'n': result.add '\n'; inc i
      of 'v': result.add '\v'; inc i
      of 'f': result.add '\f'; inc i
      of 'r': result.add '\r'; inc i
      of 'e': result.add '\e'; inc i
      of '"': result.add '"'; inc i
      of '/': result.add '/'; inc i
      of '\\': result.add '\\'; inc i
      of 'N': result.add "\u0085"; inc i
      of '_': result.add "\u00A0"; inc i
      of 'L': result.add "\u2028"; inc i
      of 'P': result.add "\u2029"; inc i
      of 'x', 'u', 'U':
        let count = if e == 'x': 2 elif e == 'u': 4 else: 8
        inc i
        var cp = 0
        for _ in 0..<count:
          if i >= s.len:
            fail(p, yeLex, "truncated Unicode escape", line, col)
            return
          let h = hexVal(s[i])
          if h < 0:
            fail(p, yeLex, "invalid Unicode escape", line, col)
            return
          cp = cp * 16 + h
          inc i
        if cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF):
          fail(p, yeLex, "Unicode escape is not a scalar value", line, col)
          return
        result.add Rune(cp).toUTF8
      else:
        fail(p, yeLex, "invalid escape sequence", line, col)
        return
    else:
      result.add c
      inc i
  fail(p, yeLex, "unterminated double-quoted scalar", line, col)

proc parseSingleQuoted(p: var Parser; s: string; i: var int;
                       line, col: int): string =
  result = ""
  inc i
  while i < s.len:
    let c = s[i]
    if c == '\'':
      if i + 1 < s.len and s[i+1] == '\'':
        result.add '\''
        i += 2
      else:
        inc i
        return
    else:
      result.add c
      inc i
  fail(p, yeLex, "unterminated single-quoted scalar", line, col)

proc parseQuotedAt(p: var Parser; s: string; i: var int;
                   line, col: int): Node =
  let quote = s[i]
  var value = ""
  if quote == '"':
    value = parseDoubleQuoted(p, s, i, line, col)
  else:
    value = parseSingleQuoted(p, s, i, line, col)
  if hasErr(p): return nil
  if value.len > p.opts.maxScalarLen:
    fail(p, yeLimit, "scalar is too long", line, col)
    return nil
  newString(value, line, col)

# ── Flow collections (single line) ─────────────────────────────────────────

proc skipFlowSpaces(s: string; i: var int) =
  while i < s.len and (s[i] == ' ' or s[i] == '\t'): inc i

proc parseFlowValue(p: var Parser; s: string; i: var int;
                    line, col: int): Node

proc parseFlowSeqInner(p: var Parser; s: string; i: var int;
                       line, col: int): Node =
  result = newSeqNode(line, col)
  inc i
  skipFlowSpaces(s, i)
  if i < s.len and s[i] == ']':
    inc i
    return
  while i < s.len:
    let v = parseFlowValue(p, s, i, line, col)
    if hasErr(p): return
    if v == nil:
      fail(p, yeParse, "expected a flow value", line, col)
      return
    result.items.add v
    skipFlowSpaces(s, i)
    if i < s.len and s[i] == ',':
      inc i
      skipFlowSpaces(s, i)
      if i < s.len and s[i] == ']':
        inc i
        return
    elif i < s.len and s[i] == ']':
      inc i
      return
    else:
      fail(p, yeParse, "expected ',' or ']' in flow sequence", line, col)
      return
  fail(p, yeParse, "unterminated flow sequence", line, col)

proc parseFlowMapInner(p: var Parser; s: string; i: var int;
                       line, col: int): Node =
  result = newMap(line, col)
  inc i
  skipFlowSpaces(s, i)
  if i < s.len and s[i] == '}':
    inc i
    return
  while i < s.len:
    var key: string = ""
    if i < s.len and (s[i] == '\'' or s[i] == '"'):
      let k = parseQuotedAt(p, s, i, line, col)
      if hasErr(p): return
      key = k.s
    else:
      var start = i
      while i < s.len and s[i] != ':' and s[i] != ',' and s[i] != '}':
        inc i
      key = trimRight(sliceRange(s, start, i))
    if key.len == 0:
      fail(p, yeParse, "empty key in flow mapping", line, col)
      return
    if key[0] == '&' or key[0] == '*' or key[0] == '!':
      fail(p, yeSemantic, "node properties in flow mapping keys are not supported",
           line, col)
      return
    skipFlowSpaces(s, i)
    if i >= s.len or s[i] != ':':
      fail(p, yeParse, "expected ':' in flow mapping", line, col)
      return
    inc i
    skipFlowSpaces(s, i)
    let v = parseFlowValue(p, s, i, line, col)
    if hasErr(p): return
    if key == "<<" and p.opts.mergeKeys:
      # Merge at flow level.
      let merges = if v.kind == nkSeq: v.items else: @[v]
      var mi = 0
      while mi < merges.len:
        let m = merges[mi]
        if m.kind != nkMap:
          fail(p, yeSemantic, "merge value must be a mapping", line, col)
          return
        var si = 0
        while si < m.order.len:
          let sk = m.order[si]
          if not result.mapHas(sk):
            result.mapSet(sk, m.values.getOrDefault(sk))
          inc si
        inc mi
    else:
      if result.explicitKeys.hasKey(key) and not p.opts.allowDuplicateKeys:
        fail(p, yeSemantic, "duplicate key: " & key, line, col)
        return
      result.explicitKeys[key] = true
      result.mapSet(key, v)
    skipFlowSpaces(s, i)
    if i < s.len and s[i] == ',':
      inc i
      skipFlowSpaces(s, i)
      if i < s.len and s[i] == '}':
        inc i
        return
    elif i < s.len and s[i] == '}':
      inc i
      return
    else:
      fail(p, yeParse, "expected ',' or '}' in flow mapping", line, col)
      return
  fail(p, yeParse, "unterminated flow mapping", line, col)

proc parseFlowSeq(p: var Parser; s: string; i: var int;
                  line, col: int): Node =
  if p.depth >= p.opts.maxDepth:
    fail(p, yeLimit, "flow nesting is too deep", line, col)
    return nil
  inc p.depth
  result = parseFlowSeqInner(p, s, i, line, col)
  dec p.depth

proc parseFlowMap(p: var Parser; s: string; i: var int;
                  line, col: int): Node =
  if p.depth >= p.opts.maxDepth:
    fail(p, yeLimit, "flow nesting is too deep", line, col)
    return nil
  inc p.depth
  result = parseFlowMapInner(p, s, i, line, col)
  dec p.depth

proc parseFlowValue(p: var Parser; s: string; i: var int;
                    line, col: int): Node =
  skipFlowSpaces(s, i)
  if i >= s.len:
    fail(p, yeParse, "expected a flow value", line, col)
    return nil
  if s[i] == '[':
    return parseFlowSeq(p, s, i, line, col)
  if s[i] == '{':
    return parseFlowMap(p, s, i, line, col)
  if s[i] == '\'' or s[i] == '"':
    return parseQuotedAt(p, s, i, line, col)
  if s[i] == '!' or s[i] == '&':
    fail(p, yeSemantic, "node properties in flow collections are not supported",
         line, col)
    return nil
  if s[i] == '*':
    inc i
    var name = ""
    while i < s.len and s[i] != ',' and s[i] != ']' and s[i] != '}':
      name.add s[i]
      inc i
    let anchored = p.anchors.getOrDefault(trimRight(name))
    if anchored == nil:
      fail(p, yeSemantic, "unknown alias: " & name, line, col)
      return nil
    return cloneNode(p, anchored, 0)
  var start = i
  while i < s.len and s[i] != ',' and s[i] != ']' and s[i] != '}':
    inc i
  let text = trimRight(sliceRange(s, start, i))
  resolvePlain(p, text, "", line, col)

proc parseInlineNode(p: var Parser; text: string; line, col: int;
                     parentIndent: int): Node

# ── Block scalars ──────────────────────────────────────────────────────────

proc parseBlockScalar(p: var Parser; header: string; line: int;
                      parentIndent: int): Node =
  let style = if header.len > 0: header[0] else: '|'
  var chomp = ' '
  var indicator = 0
  var i = 1
  while i < header.len:
    let c = header[i]
    if c == '+' or c == '-': chomp = c
    elif c >= '1' and c <= '9': indicator = ord(c) - ord('0')
    elif c == ' ' or c == '\t': discard
    else:
      fail(p, yeLex, "invalid block scalar header", line, 1)
      return nil
    inc i
  var blockIndent = 0
  if indicator > 0:
    blockIndent = parentIndent + indicator
  else:
    blockIndent = -1
  var rawLines: seq[string] = @[]
  while p.idx < p.lines.len:
    let raw = p.lines[p.idx].raw
    # A blank line belongs to the block; a non-blank line must be indented.
    var onlySpace = true
    for c in raw:
      if c != ' ' and c != '\t': onlySpace = false
    if onlySpace:
      rawLines.add ""
      inc p.idx
      continue
    let ind = indentOf(raw)
    if ind < 0:
      fail(p, yeLex, "tab in block scalar indentation", p.lines[p.idx].number, 1)
      return nil
    if blockIndent < 0: blockIndent = ind
    if ind < blockIndent: break
    var content = ""
    var k = blockIndent
    while k < raw.len:
      content.add raw[k]
      inc k
    rawLines.add content
    inc p.idx
  if rawLines.len == 0:
    return newString("", line, 1)
  var value = ""
  if style == '|':
    for k in 0..<rawLines.len:
      value.add rawLines[k]
      value.add '\n'
  else:
    var prevContent = false
    for k in 0..<rawLines.len:
      let l = rawLines[k]
      if l.len == 0:
        value.add '\n'
        prevContent = false
      else:
        if prevContent: value.add ' '
        value.add l
        prevContent = true
    value.add '\n'
  if chomp == '-':
    while value.len > 0 and value[value.len-1] == '\n':
      value.setLen(value.len - 1)
  elif chomp == ' ':
    while value.len > 1 and value[value.len-1] == '\n' and value[value.len-2] == '\n':
      value.setLen(value.len - 1)
  if value.len > p.opts.maxScalarLen:
    fail(p, yeLimit, "block scalar is too long", line, 1)
    return nil
  newString(value, line, 1)

# ── Inline nodes: anchors, tags, aliases, scalars, flow ────────────────────

proc parseInlineNode(p: var Parser; text: string; line, col: int;
                     parentIndent: int): Node =
  var s = trimLeft(text)
  var anchor = ""
  var tag = ""
  while s.len > 0 and (s[0] == '&' or s[0] == '!'):
    let isAnchor = s[0] == '&'
    var i = (if isAnchor: 1 else: 0)
    var token = ""
    while i < s.len and s[i] != ' ' and s[i] != '\t':
      token.add s[i]
      inc i
    if token.len == 0:
      fail(p, yeParse, "empty anchor or tag", line, col)
      return nil
    if isAnchor: anchor = token
    else: tag = token
    s = trimLeft(fromIndex(s, i))
  if s.len == 0:
    fail(p, yeParse, "expected a value after the node properties", line, col)
    return nil
  var node: Node
  if s[0] == '*':
    var i = 1
    var name = ""
    while i < s.len and s[i] != ' ' and s[i] != '\t':
      name.add s[i]
      inc i
    if trimLeft(fromIndex(s, i)).len > 0:
      fail(p, yeParse, "trailing content after alias", line, col)
      return nil
    let anchored = p.anchors.getOrDefault(name)
    if anchored == nil:
      fail(p, yeSemantic, "unknown alias: " & name, line, col)
      return nil
    if tag.len > 0:
      fail(p, yeSemantic, "tags on aliases are not supported", line, col)
      return nil
    node = cloneNode(p, anchored, 0)
  elif s[0] == '|' or s[0] == '>':
    let blockNode = parseBlockScalar(p, s, line, parentIndent)
    if hasErr(p): return nil
    if tag.len > 0:
      node = resolvePlain(p, blockNode.s, tag, line, col)
    else:
      node = blockNode
  elif s[0] == '[':
    var i = 0
    node = parseFlowSeq(p, s, i, line, col)
    if hasErr(p): return nil
    if trimLeft(fromIndex(s, i)).len > 0:
      fail(p, yeParse, "trailing content after flow sequence", line, col)
      return nil
  elif s[0] == '{':
    var i = 0
    node = parseFlowMap(p, s, i, line, col)
    if hasErr(p): return nil
    if trimLeft(fromIndex(s, i)).len > 0:
      fail(p, yeParse, "trailing content after flow mapping", line, col)
      return nil
  elif s[0] == '\'' or s[0] == '"':
    var i = 0
    let quoted = parseQuotedAt(p, s, i, line, col)
    if hasErr(p): return nil
    if trimLeft(fromIndex(s, i)).len > 0:
      fail(p, yeParse, "trailing content after quoted scalar", line, col)
      return nil
    node = resolvePlain(p, quoted.s, tag, line, col)
  else:
    node = resolvePlain(p, s, tag, line, col)
  if hasErr(p): return nil
  if node == nil: return nil
  if tag.len > 0 and tag != "!" and (node.kind == nkMap or node.kind == nkSeq):
    fail(p, yeSemantic, "tags on collections are not supported", line, col)
    return nil
  if anchor.len > 0:
    p.anchors[anchor] = node
  node

proc nestedValue(p: var Parser; indent: int; lineNo: int): Node =
  skipBlank p
  if atEnd(p):
    return newNull(lineNo, indent + 1)
  let ni = lineIndent(p)
  if hasErr(p): return nil
  if ni == indent and isSeqLine(trimLeft(p.lines[p.idx].text)):
    return parseSequence(p, indent)
  if ni > indent:
    return parseNode(p, indent + 1)
  newNull(lineNo, indent + 1)

proc parseNodeValue(p: var Parser; text: string; lineNo, indent, parentIndent: int): Node =
  ## Parse an inline value, or a block value when the text carries only node
  ## properties (`&anchor`, `!tag`) and the content starts on the next line.
  var s = trimLeft(text)
  var anchor = ""
  var tag = ""
  while s.len > 0 and (s[0] == '&' or s[0] == '!'):
    let isAnchor = s[0] == '&'
    var i = (if isAnchor: 1 else: 0)
    var token = ""
    while i < s.len and s[i] != ' ' and s[i] != '\t':
      token.add s[i]
      inc i
    if token.len == 0:
      fail(p, yeParse, "empty anchor or tag", lineNo, indent + 1)
      return nil
    if isAnchor: anchor = token
    else: tag = token
    s = trimLeft(fromIndex(s, i))
  var value: Node
  if s.len == 0:
    value = nestedValue(p, indent, lineNo)
    if hasErr(p): return nil
    if tag.len > 0 and tag != "!":
      if value.kind == nkString:
        value = resolvePlain(p, value.s, tag, lineNo, indent + 1)
      else:
        fail(p, yeSemantic, "tags on block collections are not supported",
             lineNo, indent + 1)
        return nil
  else:
    value = parseInlineNode(p, text, lineNo, indent + 1, parentIndent)
    if hasErr(p): return nil
    return value
  if anchor.len > 0:
    p.anchors[anchor] = value
  value
# ── Block structure ────────────────────────────────────────────────────────

func findKeyColon(text: string): int =
  var i = 0
  var single = false
  var dbl = false
  var depth = 0
  while i < text.len:
    let c = text[i]
    if single:
      if c == '\'': single = false
    elif dbl:
      if c == '\\': inc i
      elif c == '"': dbl = false
    else:
      case c
      of '\'': single = true
      of '"': dbl = true
      of '[', '{': inc depth
      of ']', '}': (if depth > 0: dec depth)
      of ':':
        if depth == 0 and (i + 1 == text.len or text[i+1] == ' ' or text[i+1] == '\t'):
          return i
      else: discard
    inc i
  -1

func isSeqLine(text: string): bool =
  text == "-" or (text.len >= 2 and text[0] == '-' and text[1] == ' ')

proc parseKey(p: var Parser; text: string; line, col: int): string =
  result = ""
  let s = trimLeft(trimRight(text))
  if s.len == 0:
    fail(p, yeParse, "empty mapping key", line, col)
    return
  if s[0] == '&' or s[0] == '*' or s[0] == '!':
    fail(p, yeSemantic, "anchors and tags on mapping keys are not supported",
         line, col)
    return
  var keyNode: Node
  if s[0] == '\'' or s[0] == '"':
    var i = 0
    let q = parseQuotedAt(p, s, i, line, col)
    if hasErr(p): return
    if trimLeft(fromIndex(s, i)).len > 0:
      fail(p, yeParse, "trailing content in mapping key", line, col)
      return
    keyNode = q
  else:
    keyNode = resolvePlain(p, s, "", line, col)
  if hasErr(p): return
  if keyNode.kind != nkString:
    fail(p, yeSemantic, "non-string mapping key: " & s, line, col)
    return
  result = keyNode.s

proc cloneNode(p: var Parser; n: Node; depth: int): Node =
  if depth > p.opts.maxAliasDepth:
    fail(p, yeLimit, "alias nesting is too deep", n.line, n.col)
    return nil
  case n.kind
  of nkMap:
    let m = newMap(n.line, n.col)
    var k = 0
    while k < n.order.len:
      let key = n.order[k]
      p.aliasCount += 1
      if p.aliasCount > p.opts.maxAliasNodes:
        fail(p, yeLimit, "alias expansion exceeds maxAliasNodes", n.line, n.col)
        return nil
      m.mapSet(key, cloneNode(p, n.values.getOrDefault(key), depth + 1))
      if n.explicitKeys.hasKey(key): m.explicitKeys[key] = true
      inc k
    m
  of nkSeq:
    let s = newSeqNode(n.line, n.col)
    var k = 0
    while k < n.items.len:
      p.aliasCount += 1
      if p.aliasCount > p.opts.maxAliasNodes:
        fail(p, yeLimit, "alias expansion exceeds maxAliasNodes", n.line, n.col)
        return nil
      s.items.add cloneNode(p, n.items[k], depth + 1)
      inc k
    s
  else:
    n

proc mergeInto(p: var Parser; dest: Node; v: Node; line, col: int) =
  if v == nil:
    fail(p, yeSemantic, "merge value is missing", line, col)
    return
  if v.kind == nkMap:
    var k = 0
    while k < v.order.len:
      let key = v.order[k]
      if not dest.mapHas(key):
        dest.mapSet(key, v.values.getOrDefault(key))
      inc k
  elif v.kind == nkSeq:
    var k = 0
    while k < v.items.len:
      mergeInto(p, dest, v.items[k], line, col)
      inc k
  else:
    fail(p, yeSemantic, "merge value must be a mapping or a sequence of mappings",
         line, col)

proc parseMappingEntryText(p: var Parser; text: string; lineNo, indent: int;
                           map: Node) =
  let colon = findKeyColon(text)
  if colon < 0:
    fail(p, yeParse, "expected ':' in mapping entry", lineNo, indent + 1)
    return
  let keyText = prefixOf(text, colon)
  let rest = trimLeft(fromIndex(text, colon + 1))
  let key = parseKey(p, keyText, lineNo, indent + 1)
  if hasErr(p): return
  if key == "<<" and p.opts.mergeKeys:
    if rest.len == 0:
      fail(p, yeParse, "merge key needs a value", lineNo, indent + 1)
      return
    let v = parseInlineNode(p, rest, lineNo, indent + 1, indent)
    if hasErr(p): return
    mergeInto(p, map, v, lineNo, indent + 1)
    return
  if map.explicitKeys.hasKey(key) and not p.opts.allowDuplicateKeys:
    fail(p, yeSemantic, "duplicate key: " & key, lineNo, indent + 1)
    return
  var value: Node
  if rest.len == 0:
    skipBlank p
    if atEnd(p):
      value = newNull(lineNo, indent + 1)
    else:
      let ni = lineIndent(p)
      if hasErr(p): return
      if ni == indent and isSeqLine(trimLeft(p.lines[p.idx].text)):
        value = parseSequence(p, indent)
      elif ni > indent:
        value = parseNode(p, indent + 1)
      else:
        value = newNull(lineNo, indent + 1)
  else:
    value = parseNodeValue(p, rest, lineNo, indent, indent)
  if hasErr(p): return
  map.explicitKeys[key] = true
  map.mapSet(key, value)

proc parseMapping(p: var Parser; indent: int): Node =
  result = newMap(p.lines[p.idx].number, indent + 1)
  while p.err.kind == yeNone:
    skipBlank p
    if atEnd(p): break
    let li = lineIndent(p)
    if hasErr(p): return
    if li != indent: break
    let text = p.lines[p.idx].text
    let body = trimLeft(text)
    if isSeqLine(body): break
    if findKeyColon(body) < 0: break
    let lineNo = p.lines[p.idx].number
    inc p.idx
    parseMappingEntryText(p, body, lineNo, indent, result)

proc parseSequence(p: var Parser; indent: int): Node =
  result = newSeqNode(p.lines[p.idx].number, indent + 1)
  while p.err.kind == yeNone:
    skipBlank p
    if atEnd(p): break
    let li = lineIndent(p)
    if hasErr(p): return
    if li != indent: break
    let text = p.lines[p.idx].text
    let body = trimLeft(text)
    if not isSeqLine(body): break
    let lineNo = p.lines[p.idx].number
    var k = 1
    while k < body.len and body[k] == ' ': inc k
    let contentIndent = indent + k
    let rest = fromIndex(body, k)
    inc p.idx
    var item: Node
    if rest.len == 0:
      item = parseNode(p, indent + 1)
      if item == nil: item = newNull(lineNo, indent + 1)
    elif isSeqLine(rest):
      fail(p, yeParse, "compact nested sequences are not supported", lineNo, 1)
      return
    elif findKeyColon(rest) >= 0:
      let m = newMap(lineNo, contentIndent + 1)
      parseMappingEntryText(p, rest, lineNo, contentIndent, m)
      if hasErr(p): return
      while p.err.kind == yeNone:
        skipBlank p
        if atEnd(p): break
        let ni = lineIndent(p)
        if hasErr(p): return
        if ni != contentIndent: break
        let t = trimLeft(p.lines[p.idx].text)
        if isSeqLine(t) or findKeyColon(t) < 0: break
        let nline = p.lines[p.idx].number
        inc p.idx
        parseMappingEntryText(p, t, nline, contentIndent, m)
      item = m
    else:
      item = parseNodeValue(p, rest, lineNo, indent, indent)
    if hasErr(p): return
    result.items.add item

proc parseNodeInner(p: var Parser; indent: int): Node =
  result = nil
  skipBlank p
  if atEnd(p): return nil
  let lineNo = p.lines[p.idx].number
  let li = lineIndent(p)
  if hasErr(p): return nil
  if li < indent: return nil
  let text = p.lines[p.idx].text
  let body = trimLeft(text)
  if isSeqLine(body):
    return parseSequence(p, li)
  if findKeyColon(body) >= 0:
    return parseMapping(p, li)
  inc p.idx
  parseInlineNode(p, body, lineNo, li + 1, li)

proc parseNode(p: var Parser; indent: int): Node =
  if p.depth >= p.opts.maxDepth:
    fail(p, yeLimit, "block nesting is too deep")
    return nil
  inc p.depth
  result = parseNodeInner(p, indent)
  dec p.depth

# ── Document stream and emission ───────────────────────────────────────────

proc parseDocument(p: var Parser): Node =
  result = parseNode(p, 0)
  if result == nil:
    result = newNull(0, 1)

proc isYaml12Directive(text: string): bool =
  text == "%YAML 1.2" or text == "%YAML 1.2\r"

proc parseDocs(p: var Parser; nodes: var seq[Node]) =
  while p.err.kind == yeNone:
    skipBlank p
    if atEnd(p): break
    let text = p.lines[p.idx].text
    if text == "---" or text == "...":
      inc p.idx
      continue
    if text.startsWith("%YAML"):
      if not isYaml12Directive(text):
        fail(p, yeParse, "only %YAML 1.2 is supported", p.lines[p.idx].number, 1)
        return
      inc p.idx
      continue
    if text.startsWith("%"):
      fail(p, yeParse, "unsupported YAML directive: " & text,
           p.lines[p.idx].number, 1)
      return
    if nodes.len >= p.opts.maxDocuments:
      fail(p, yeLimit, "too many documents", p.lines[p.idx].number, 1)
      return
    let doc = parseDocument(p)
    if hasErr(p): return
    nodes.add doc
    skipBlank p
    if not atEnd(p):
      let nxt = p.lines[p.idx].text
      if nxt != "---" and nxt != "...":
        fail(p, yeParse, "unexpected content after a document",
             p.lines[p.idx].number, 1)
        return

proc emitNode(b: ValueBuilder; n: Node) =
  case n.kind
  of nkNull:
    b.putNull(n.line, n.col)
  of nkBool:
    b.put(n.b, n.line, n.col)
  of nkInt:
    b.put(n.i, n.line, n.col)
  of nkFloat:
    b.put(n.f, n.line, n.col)
  of nkString:
    b.put(n.s, n.line, n.col)
  of nkDate:
    b.putDateTime(timestampToDateTimeKind(n.dt.kind), $n.dt, n.line, n.col)
  of nkBytes:
    b.putBytes(n.bytes, n.line, n.col)
  of nkSeq:
    b.arrayStart(n.line, n.col)
    var i = 0
    while i < n.items.len:
      emitNode(b, n.items[i])
      inc i
    b.arrayEnd()
  of nkMap:
    b.objectStart(n.line, n.col)
    var i = 0
    while i < n.order.len:
      let key = n.order[i]
      let v = n.values.getOrDefault(key)
      b.keyStart(key, v.line, v.col)
      emitNode(b, v)
      b.keyEnd()
      inc i
    b.objectEnd()

proc parseYamlDocs*(text: string; filename = "";
                    opts = defaultYurtOptions()): Result[seq[ValueNode], YurtError] =
  ## Parse a YAML stream. Each document gets its own flat buffer and cursor.
  if text.len > opts.maxBytes:
    return err(yurtError(yeLimit, "input is larger than maxBytes (" &
                        $opts.maxBytes & " bytes)", offset = opts.maxBytes))
  let bad = validateUtf8(text)
  if bad >= 0:
    return err(yurtError(yeLex, "invalid UTF-8", offset = bad))
  var p = Parser(lines: @[], idx: 0, opts: opts,
                 anchors: initTable[string, Node](), aliasCount: 0,
                 depth: 0, path: "", err: YurtError())
  var body = text
  if body.len >= 3 and uint8(body[0]) == 0xEF and uint8(body[1]) == 0xBB and
     uint8(body[2]) == 0xBF:
    body = fromIndex(body, 3)
  splitLines(p, body)
  if hasErr(p): return err(p.err)
  var docs: seq[Node] = @[]
  parseDocs(p, docs)
  if hasErr(p): return err(p.err)
  var nodes: seq[ValueNode] = @[]
  for doc in docs:
    let b = initValueBuilder(opts.maxDepth, filename, opts.keepLineInfo)
    emitNode(b, doc)
    nodes.add b.finish()
  result = ok(nodes)

proc parseYaml*(text: string; filename = "";
                opts = defaultYurtOptions()): Result[ValueNode, YurtError] =
  ## Parse exactly one YAML document. Use `parseYamlDocs` for streams.
  case parseYamlDocs(text, filename, opts)
  of Ok(docs):
    if docs.len == 0:
      let b = initValueBuilder(opts.maxDepth, filename, opts.keepLineInfo)
      b.putNull(1, 1)
      return ok(b.finish())
    if docs.len > 1:
      return err(yurtError(yeSemantic,
        "the stream contains more than one document; use parseYamlDocs"))
    result = ok(docs[0])
  of Err(e):
    result = err(e)

proc parseYamlFile*(path: string;
                    opts = defaultYurtOptions()): Result[ValueNode, YurtError] =
  var text = ""
  try:
    text = readFile(path)
  except:
    return err(yurtError(yeIo, "cannot read " & path))
  parseYaml(text, path, opts)

proc parseYamlDocsFile*(path: string;
                        opts = defaultYurtOptions()): Result[seq[ValueNode], YurtError] =
  var text = ""
  try:
    text = readFile(path)
  except:
    return err(yurtError(yeIo, "cannot read " & path))
  parseYamlDocs(text, path, opts)

proc parseYamlDocsConst*(text: string): seq[ValueNode] =
  ## Runtime entry for the compile-time validated `yamlDocs"..."` literal.
  ## The text was accepted by the same parser during the build, so a failure
  ## here is a compiler/plugin bug, not an input error.
  case parseYamlDocs(text)
  of Ok(docs): result = docs
  of Err(e): raiseAssert("yurt: validated literal failed at runtime: " & $e)
