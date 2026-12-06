## yurt/write — render a value tree as YAML 1.2 (block style).
##
## The writer chooses block mappings and sequences, single-line plain or
## single/double-quoted scalars, literal blocks for multi-line strings, and
## `!!timestamp`/`!!binary` where the core schema would lose the type. It is
## deterministic and does not preserve comments or the original layout.

import std/[result, tables]
import lattice
import yurt/error

type
  YurtWriteOptions* = object
    indent*: int
      ## Spaces per level. Two is the conventional config width.

func defaultYurtWriteOptions*(): YurtWriteOptions =
  YurtWriteOptions(indent: 2)

func isPlainSafe(s: string): bool =
  if s.len == 0: return false
  if s[0] == ' ' or s[s.len-1] == ' ': return false
  let first = s[0]
  if first in {'-', '?', ':', ',', '[', ']', '{', '}', '#', '&', '*', '!',
               '|', '>', '\'', '"', '%', '@', '`'}: return false
  var i = 0
  while i < s.len:
    let c = s[i]
    if c == '\n' or c == '\r' or c == '\t': return false
    if uint8(c) < 0x20 or uint8(c) == 0x7F: return false
    if c == ':' and i + 1 < s.len and s[i+1] == ' ': return false
    if c == '#' and i > 0 and (s[i-1] == ' ' or s[i-1] == '\t'): return false
    inc i
  # Do not let a plain scalar look like a core-schema scalar of another type.
  if s in ["null", "Null", "NULL", "~", "true", "True", "TRUE",
           "false", "False", "FALSE", ".inf", ".Inf", ".INF",
           ".nan", ".NaN", ".NAN"]:
    return false
  if s[0] == '+' or s[0] == '-' or s[0] == '.':
    return false
  if s[0] >= '0' and s[0] <= '9':
    return false
  true

proc addDoubleQuoted(s: string; dest: var string) =
  dest.add '"'
  for c in s:
    case c
    of '"': dest.add "\\\""
    of '\\': dest.add "\\\\"
    of '\n': dest.add "\\n"
    of '\r': dest.add "\\r"
    of '\t': dest.add "\\t"
    else:
      let v = int(uint8(c))
      if v < 0x20 or v == 0x7F:
        const hex = "0123456789ABCDEF"
        dest.add "\\x"
        dest.add hex[(v shr 4) and 0xF]
        dest.add hex[v and 0xF]
      else:
        dest.add c
  dest.add '"'

proc addSingleQuoted(s: string; dest: var string) =
  dest.add '\''
  for c in s:
    if c == '\'':
      dest.add "''"
    else:
      dest.add c
  dest.add '\''

proc addScalarText(n: ValueNode; dest: var string) =
  # Multi-line strings are handled by the caller with `|`.
  case kind(n)
  of vkNull:
    dest.add "null"
  of vkBool:
    if n.getBool: dest.add "true" else: dest.add "false"
  of vkInt:
    dest.add $n.getInt
  of vkFloat:
    let f = n.getFloat
    if f != f: dest.add ".nan"
    elif f == Inf: dest.add ".inf"
    elif f == NegInf: dest.add "-.inf"
    else:
      let s = $f
      dest.add s
      if not (s.contains('.') or s.contains('e') or s.contains('E')):
        dest.add ".0"
  of vkString:
    let s = n.getStr
    if isPlainSafe(s): dest.add s
    elif s.contains('\n') or s.contains('\r'):
      addDoubleQuoted(s, dest)
    else:
      var safeSingle = true
      for c in s:
        let v = int(uint8(c))
        if v < 0x20 or v == 0x7F: safeSingle = false
      if safeSingle: addSingleQuoted(s, dest)
      else: addDoubleQuoted(s, dest)
  of vkDateTime:
    dest.add "!!timestamp "
    dest.add n.getDateTime
  of vkBytes:
    dest.add "!!binary "
    dest.add n.getBytes
  of vkObject, vkArray, vkMember:
    discard

proc addIndent(dest: var string; count: int) =
  var i = 0
  while i < count:
    dest.add ' '
    inc i

proc addKey(key: string; dest: var string) =
  if isPlainSafe(key):
    dest.add key
  else:
    var safeSingle = true
    for c in key:
      if c == '\n' or c == '\r' or int(uint8(c)) < 0x20 or int(uint8(c)) == 0x7F:
        safeSingle = false
    if safeSingle: addSingleQuoted(key, dest)
    else: addDoubleQuoted(key, dest)

proc isMultilineString(n: ValueNode): bool =
  kind(n) == vkString and (n.getStr.contains('\n') or n.getStr.contains('\r'))

proc addBlockString(n: ValueNode; dest: var string; indent: int) =
  let s = n.getStr
  dest.add '|'
  if s.len == 0 or s[s.len-1] != '\n':
    dest.add '-'
  dest.add '\n'
  var i = 0
  while i < s.len:
    addIndent(dest, indent)
    while i < s.len and s[i] != '\n':
      dest.add s[i]
      inc i
    dest.add '\n'
    if i < s.len: inc i # the newline itself

proc emitNode(n: ValueNode; dest: var string; indent, step: int)

proc emitMap(n: ValueNode; dest: var string; indent, step: int) =
  for m in members(n):
    let key = m[0]
    let v = m[1]
    addIndent(dest, indent)
    addKey(key, dest)
    dest.add ":"
    if kind(v) == vkObject:
      if len(v) == 0:
        dest.add " {}\n"
      else:
        dest.add '\n'
        emitNode(v, dest, indent + step, step)
    elif kind(v) == vkArray:
      if len(v) == 0:
        dest.add " []\n"
      else:
        dest.add '\n'
        emitNode(v, dest, indent + step, step)
    elif isMultilineString(v):
      dest.add ' '
      addBlockString(v, dest, indent + step)
    else:
      dest.add ' '
      addScalarText(v, dest)
      dest.add '\n'

proc emitSeq(n: ValueNode; dest: var string; indent, step: int) =
  for el in elements(n):
    addIndent(dest, indent)
    dest.add "-"
    if kind(el) == vkObject:
      if len(el) == 0:
        dest.add " {}\n"
      else:
        dest.add '\n'
        emitNode(el, dest, indent + step, step)
    elif kind(el) == vkArray:
      if len(el) == 0:
        dest.add " []\n"
      else:
        dest.add '\n'
        emitNode(el, dest, indent + step, step)
    elif isMultilineString(el):
      dest.add ' '
      addBlockString(el, dest, indent + step)
    else:
      dest.add ' '
      addScalarText(el, dest)
      dest.add '\n'

proc emitNode(n: ValueNode; dest: var string; indent, step: int) =
  case kind(n)
  of vkObject:
    if len(n) == 0: dest.add "{}\n"
    else: emitMap(n, dest, indent, step)
  of vkArray:
    if len(n) == 0: dest.add "[]\n"
    else: emitSeq(n, dest, indent, step)
  of vkString:
    if isMultilineString(n):
      addBlockString(n, dest, indent)
    else:
      addIndent(dest, indent)
      addScalarText(n, dest)
      dest.add '\n'
  else:
    addIndent(dest, indent)
    addScalarText(n, dest)
    dest.add '\n'

proc renderYaml*(n: ValueNode; opts = defaultYurtWriteOptions()): Result[string, YurtError] =
  ## Render one document. The result always ends in a line break.
  var dest = ""
  emitNode(n, dest, 0, opts.indent)
  result = ok(dest)

proc renderYamlDocs*(docs: seq[ValueNode];
                     opts = defaultYurtWriteOptions()): Result[string, YurtError] =
  ## Render a stream with `---` separators.
  var dest = ""
  for doc in docs:
    dest.add "---\n"
    emitNode(doc, dest, 0, opts.indent)
  result = ok(dest)

proc encodeYaml*[T](x: T; opts = defaultYurtWriteOptions()): Result[string, YurtError] =
  let v = encode(x)
  renderYaml(v, opts)