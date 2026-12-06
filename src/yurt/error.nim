## yurt/error — YAML diagnostics.
##
## Parsing and codec failures are values; the first failure wins. The error
## carries the byte offset, line/column and the key path when available.

type
  YurtErrorKind* = enum
    yeNone,
    yeLex,      ## invalid byte, escape, quoted scalar or block scalar
    yeParse,    ## unexpected token or indentation
    yeSemantic, ## duplicate key, unknown tag, non-string key, bad merge
    yeLimit,    ## a configured resource limit was exceeded
    yeIo,       ## the file could not be read
    yeCodec     ## the value tree decoded into the wrong shape

  YurtError* = object
    kind*: YurtErrorKind
    message*: string
    line*: int
    col*: int
    offset*: int
    path*: string

func yurtError*(kind: YurtErrorKind; message: string; line = 0; col = 0;
                offset = 0; path = ""): YurtError =
  YurtError(kind: kind, message: message, line: line, col: col,
            offset: offset, path: path)

func `$`*(e: YurtError): string =
  result = ""
  if e.line > 0:
    result.add $e.line
    if e.col > 0:
      result.add ":"
      result.add $e.col
    result.add ": "
  if e.path.len > 0:
    result.add e.path
    result.add ": "
  result.add e.message