## The yurt NIF plugin. One binary serves `yaml"..."`, `yamlDocs"..."` and
## `yamlFile`.
##
## Single-document literals and files expand to `ValueBuilder` calls, so the
## runtime does not parse them again. A multi-document stream has no single
## builder; it is validated at compile time and expanded to a
## `parseYamlDocsConst` call with the fixed text.

import plugins, nimparser
import std/[syncio, strutils, result]
import lattice
import yurt/parse
import yurt/options

const
  YurtPluginMaxBytes = 256 * 1024
  YurtPluginMaxDepth = 128

proc call0(dest: var NifBuilder; name: string; info: LineInfo; b: SymId) =
  dest.withTree CallX, info:
    dest.addIdent name
    dest.addSymUse b, info

proc callStr(dest: var NifBuilder; name: string; b: SymId; s: string) =
  dest.withTree CallX, NoLineInfo:
    dest.addIdent name
    dest.addSymUse b, NoLineInfo
    dest.addStrLit s

proc callStr2(dest: var NifBuilder; name: string; b: SymId; a1, a2: string) =
  dest.withTree CallX, NoLineInfo:
    dest.addIdent name
    dest.addSymUse b, NoLineInfo
    dest.addStrLit a1
    dest.addStrLit a2

proc callStrOnly(dest: var NifBuilder; name: string; s: string) =
  dest.withTree CallX, NoLineInfo:
    dest.addIdent name
    dest.addStrLit s

proc callInt(dest: var NifBuilder; name: string; b: SymId; i: int64) =
  dest.withTree CallX, NoLineInfo:
    dest.addIdent name
    dest.addSymUse b, NoLineInfo
    dest.addIntLit i

proc callFloat(dest: var NifBuilder; name: string; b: SymId; f: float64) =
  dest.withTree CallX, NoLineInfo:
    dest.addIdent name
    dest.addSymUse b, NoLineInfo
    dest.addFloatLit f

proc callBool(dest: var NifBuilder; name: string; b: SymId; v: bool) =
  dest.withTree CallX, NoLineInfo:
    dest.addIdent name
    dest.addSymUse b, NoLineInfo
    if v:
      dest.withTree TrueX, NoLineInfo:
        discard
    else:
      dest.withTree FalseX, NoLineInfo:
        discard

func dateTag(n: ValueNode): string =
  case dateTimeKind(n)
  of dtOffset: "odt"
  of dtLocalDateTime: "ldt"
  of dtDate: "ld"
  of dtTime: "lt"

proc emitValue(dest: var NifBuilder; b: SymId; n: ValueNode) =
  case kind(n)
  of vkObject:
    dest.call0("objectStart", NoLineInfo, b)
    for m in members(n):
      dest.callStr("keyStart", b, m[0])
      emitValue(dest, b, m[1])
      dest.call0("keyEnd", NoLineInfo, b)
    dest.call0("objectEnd", NoLineInfo, b)
  of vkArray:
    dest.call0("arrayStart", NoLineInfo, b)
    for el in elements(n):
      emitValue(dest, b, el)
    dest.call0("arrayEnd", NoLineInfo, b)
  of vkString:
    dest.callStr("put", b, getStr(n))
  of vkInt:
    dest.callInt("put", b, getInt(n))
  of vkFloat:
    dest.callFloat("put", b, getFloat(n))
  of vkBool:
    dest.callBool("put", b, getBool(n))
  of vkDateTime:
    dest.callStr2("putDateTimeTag", b, dateTag(n), getDateTime(n))
  of vkBytes:
    dest.callStr("putBytes", b, getBytes(n))
  of vkNull:
    dest.call0("putNull", NoLineInfo, b)
  of vkMember:
    discard

proc buildLiteral(doc: ValueNode; info: LineInfo): NifBuilder =
  let b = genSym()
  result = createTree()
  result.withTree BlockS, info:
    result.addDotToken()
    result.withTree StmtsS, info:
      result.withTree LetS, info:
        result.addSymDef b, info
        result.addEmptyNode3(info)
        result.withTree CallX, info:
          result.addIdent "initValueBuilder"
      emitValue(result, b, doc)
      result.withTree CallX, info:
        result.addIdent "finish"
        result.addSymUse b, info

proc unwrapArg(input: NifCursor): NifCursor =
  result = callArgs(input)
  while result.kind == TagLit and
        (result.exprKind == StaticX or result.exprKind == SufX):
    result = firstChild(result)

proc parseSingle(text: string): Result[ValueNode, string] =
  if text.len > YurtPluginMaxBytes:
    return err("YAML literal is too large; parse it at runtime")
  var opts = defaultYurtOptions()
  opts.keepLineInfo = false
  opts.maxDepth = YurtPluginMaxDepth
  case parseYaml(text, "", opts)
  of Ok(doc): result = ok(doc)
  of Err(e): result = err("invalid YAML: " & $e)

proc parseDocsText(text: string): Result[seq[ValueNode], string] =
  if text.len > YurtPluginMaxBytes:
    return err("YAML literal is too large; parse it at runtime")
  var opts = defaultYurtOptions()
  opts.keepLineInfo = false
  opts.maxDepth = YurtPluginMaxDepth
  case parseYamlDocs(text, "", opts)
  of Ok(docs): result = ok(docs)
  of Err(e): result = err("invalid YAML: " & $e)

func isAbsolute(path: string): bool =
  path.len > 0 and (path[0] == '/' or path[0] == '\\' or
    (path.len > 1 and path[1] == ':'))

func parentDir(path: string): string =
  var i = path.len - 1
  while i >= 0:
    if path[i] == '/' or path[i] == '\\':
      var prefix = ""
      for k in 0..<i: prefix.add path[k]
      return prefix
    dec i
  "."

func joinPath(a, b: string): string =
  if isAbsolute(b): return b
  if a.len == 0 or a == ".": return b
  if a[a.len-1] == '/' or a[a.len-1] == '\\': return a & b
  a & "/" & b

proc transformYaml(input: NifCursor): NifBuilder =
  var arg = unwrapArg(input)
  if arg.kind != StrLit:
    return errorTree("yaml requires a string literal", arg)
  case parseSingle(arg.stringValue)
  of Ok(doc): buildLiteral(doc, input.info)
  of Err(msg): errorTree(msg, arg)

proc transformYamlDocs(input: NifCursor): NifBuilder =
  var arg = unwrapArg(input)
  if arg.kind != StrLit:
    return errorTree("yamlDocs requires a string literal", arg)
  case parseDocsText(arg.stringValue)
  of Ok(_):
    result = createTree()
    result.callStrOnly("parseYamlDocsConst", arg.stringValue)
  of Err(msg):
    result = errorTree(msg, arg)

proc transformFile(input: NifCursor): NifBuilder =
  var arg = unwrapArg(input)
  if arg.kind != StrLit:
    return errorTree("yamlFile requires a string literal path", arg)
  let raw = arg.stringValue
  let src = filePath(input.info)
  if src.len == 0:
    return errorTree("yamlFile: cannot resolve the source file", arg)
  let path = joinPath(parentDir(src), raw)
  dependsOn(path)
  var text = ""
  try:
    text = readFile(path)
  except:
    return errorTree("yamlFile: cannot read " & path, arg)
  case parseSingle(text)
  of Ok(doc): buildLiteral(doc, input.info)
  of Err(msg): errorTree(msg, arg)

let inp = loadPluginInput()
case pluginName(inp)
of "yaml":
  saveTree transformYaml(inp)
of "yamlDocs":
  saveTree transformYamlDocs(inp)
of "yamlFile":
  saveTree transformFile(inp)
else:
  saveTree errorTree("unknown yurt plugin: " & pluginName(inp))