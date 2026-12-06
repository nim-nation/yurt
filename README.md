# yurt

A pragmatic YAML 1.2 parser, writer and typed codec for Nimony configuration
files, built on [`lattice`](../lattice). It is deliberately a **subset**:
everything outside the subset fails with a precise error instead of being
misread.

```nim
import std/syncio
import yurt

type
  Server = object
    host*: string = "127.0.0.1"
    port*: int = 8080
  Config = object
    server*: Server
    debug*: bool = false

let defaults = yaml"""
server:
  host: 0.0.0.0
  port: 9000
"""

case decodeYaml[Config](defaults)
of Ok(c):
  echo c.server.host, ":", c.server.port
of Err(e):
  echo $e

let text = encodeYaml(Config(server: Server(host: "h", port: 1)))
```

## Supported subset

- Block mappings and sequences, arbitrary indentation, comments.
- Single-line flow sequences/mappings (`[1, 2]`, `{x: 1, y: 2}`), nested.
- Plain, single-quoted and double-quoted scalars (with YAML escapes).
- Literal (`|`) and folded (`>`) block scalars with chomping and indentation
  indicators.
- Anchors (`&name`), aliases (`*name`) and merge keys (`<<: *base`).
- Multi-document streams (`---` / `...`), `%YAML 1.2`.
- YAML 1.2 core schema: `null`/`~`, `true`/`false`, decimal/`0x`/`0o` integers,
  floats including `.inf`/`.nan`, strings.
- `!!str`, `!!int`, `!!float`, `!!bool`, `!!null`, `!!timestamp`, `!!binary`.
- String mapping keys only. Non-string keys are a clear error.
- Duplicate keys are rejected by default.

## Not in the subset

These fail with a diagnostic; they are not silently approximated:

- Multi-line flow collections (flow must close on one line).
- Complex/explicit keys, `%TAG`, custom tags, sets/omap/pairs.
- YAML 1.1 booleans (`yes`/`no`/`on`/`off`) and sexagesimal numbers.
- Multi-line quoted scalars and compact nested sequences (`- - x`).
- Recursive aliases and alias expansion beyond the configured budget.
- Comment/format preservation on write.

## API

| Import | Adds |
|---|---|
| `yurt/parse` | `parseYaml`, `parseYamlDocs`, `parseYamlFile`, `parseYamlDocsFile` |
| `yurt/write` | `renderYaml`, `renderYamlDocs`, `encodeYaml` |
| `yurt/codec` | `decodeYaml`, `decodeYamlDocs`, `decodeYamlFile`, `deriveYaml` |
| `yurt/literal` | `yaml"..."`, `yamlDocs"..."`, `yamlFile("...")` |
| `yurt/options` | `YurtOptions` and limits |
| `yurt/error` | `YurtError` |

`import yurt` re-exports all of them.

## Multi-document

```nim
case parseYamlDocs(text)
of Ok(docs):
  for doc in docs:
    echo doc
of Err(e):
  echo $e
```

`parseYaml` accepts exactly one document and rejects a stream; use
`parseYamlDocs` for streams.

## Compile-time literals

`yaml"..."` and `yamlFile("relative/path.yaml")` are parsed during the build
and expand to `ValueBuilder` calls. `yamlDocs"..."` is validated at compile
time and expands to a `parseYamlDocsConst` call with the fixed text (a stream
has no single builder). Files are tracked with `dependsOn`. Limits are 256 KiB
and 128 levels.

## Typed decode

`decodeYaml[T]` defaults to `snake_case` key mapping, keeps declared defaults
for absent keys, and rejects unknown keys. Override with `CodecOptions`.
`deriveYaml(T)` generates a default-aware `decode` overload through the shared
`lattice` NIF plugin; fields with a declared default are optional, fields
without one are required.

## Writer

`renderYaml` emits block style, quotes unsafe scalars, uses literal blocks for
multi-line strings, writes `!!timestamp` and `!!binary` to preserve those
types, and separates documents with `---`. It does not preserve comments,
anchors or the original layout.

## Limits

| Option | Default |
|---|---|
| `maxBytes` | 16 MiB |
| `maxDepth` | 128 |
| `maxDocuments` | 64 |
| `maxAliasNodes` | 100_000 |
| `maxAliasDepth` | 16 |
| `maxScalarLen` | 8 MiB |
| `mergeKeys` | `true` |
| `allowDuplicateKeys` | `false` |
| `keepLineInfo` | `true` |

## Tests

```sh
cd yurt
NIMONY=~/Development/projects/nimony-src/bin/nimony ./ci/check.sh
```

`tests/test_parse.nim` covers the subset, the error cases and security limits;
`tests/test_literal.nim` covers the NIF plugin, typed codec and writer
round-trip; `tests/test_conformance.nim` runs the vendored yaml-test-suite
subset described in [docs/conformance.md](docs/conformance.md).
## Guides and example

- [Roadmap](docs/roadmap.md): planned work and deliberate non-goals.

- [Design](docs/design.md): line/flow parsing, anchors, writer and plugin.
- [Guide](docs/guide.md): the recommended config pattern and the subset rules.
- [Conformance](docs/conformance.md): the vendored yaml-test-suite subset and how to extend it.

`examples/load_config.nim` loads `examples/config.yaml` with `deriveYaml`.
