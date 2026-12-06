# yurt design

## Two grammars, one cursor

YAML has two surface grammars and the subset keeps them separate:

- **Block** parsing is line-oriented. A `YLine` keeps the raw line (for block
  scalars), the comment-stripped text (for structure) and the line number.
  `parseNode` dispatches on the first meaningful line: a `-` item starts a
  sequence, a top-level `:` starts a mapping, anything else is an inline node.
- **Flow** parsing is a small character-oriented recursive descent over one
  line (`[`/`{`, commas, `:`). Multi-line flow is rejected: the flow text must
  close on the same line.

Indentation is spaces only. A tab before content is `yeLex`; there is no tab
normalization.

## Nodes and anchors

The mutable `Node` tree has null/bool/int/float/string/date/bytes/seq/map
variants. The map keeps insertion order plus an `explicitKeys` table, which is
what lets a merge key inject defaults while an explicit key that appears later
overrides them without being reported as a duplicate.

Anchors are recorded when a node is complete. Aliases share scalar nodes and
copy maps/sequences through `cloneNode`; every copied node and every alias is
charged against `maxAliasNodes`, and recursion against `maxAliasDepth`. Merge
keys accept a mapping or a sequence of mappings and copy into the destination
only keys that are not already present.

## Core schema

Plain scalars resolve with the YAML 1.2 core rules: `null`/`~`, the
`true|True|TRUE` and `false|False|FALSE` family, decimal/`0x`/`0o` integers,
floats with `.`/exponent and the `.inf`/`.nan` family, otherwise strings.
`yes`/`no`/`on`/`off` stay strings; timestamps are not inferred. `!!timestamp`
and `!!binary` are opt-in tags; a block scalar can carry either tag through
`parseNodeValue`.

## Emission and writer

The parser emits the mutable tree once into a `lattice.ValueBuilder`, with
line info when requested. The writer is block style:

- mappings and sequences are indented by `indent` spaces;
- unsafe scalars are single-quoted (double-quoted when they contain control
  characters);
- multi-line strings use `|` with `-` when the value has no trailing newline;
- dates use `!!timestamp`, bytes use `!!binary`;
- documents are separated by `---`.

It is deterministic and data-first: comments, anchors and formatting are not
preserved.

## Plugin

`src/yurt/deps/yurtplugin.nim` imports `yurt/parse`. `yaml"..."` and
`yamlFile("...")` are parsed during the build and expand to `ValueBuilder`
calls; `yamlDocs"..."` is validated during the build and expands to
`parseYamlDocsConst(text)`, because a stream has no single builder. Files are
resolved relative to the source file and reported through `dependsOn`. The
compile-time limit is 256 KiB and 128 levels.