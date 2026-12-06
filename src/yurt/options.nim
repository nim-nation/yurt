## yurt/options — resource limits and dialect knobs.
##
## Defaults are sized for configuration files. The parser reports `yeLimit`
## when a hard ceiling is crossed; it never silently truncates.

type
  YurtOptions* = object
    maxBytes*: int
    maxDepth*: int
    maxDocuments*: int
    maxAliasNodes*: int
    maxAliasDepth*: int
    maxScalarLen*: int
    keepLineInfo*: bool
    mergeKeys*: bool        ## honour `<<` (YAML 1.1 convenience; on by default)
    allowDuplicateKeys*: bool

func defaultYurtOptions*(): YurtOptions =
  YurtOptions(
    maxBytes: 16 * 1024 * 1024,
    maxDepth: 128,
    maxDocuments: 64,
    maxAliasNodes: 100_000,
    maxAliasDepth: 16,
    maxScalarLen: 8 * 1024 * 1024,
    keepLineInfo: true,
    mergeKeys: true,
    allowDuplicateKeys: false
  )