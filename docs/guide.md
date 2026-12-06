# yurt guide

## The recommended configuration pattern

1. Define the configuration as an object, with defaults for optional fields.
2. Call `deriveYaml(Config)` in the defining module.
3. Load with `decodeYamlFile`. A partial file is valid: defaulted fields are
   filled from the declaration, required fields must be present.
4. Handle the `Result` at the top of the program.

```yaml
# config.yaml
debug: true
server:
  host: 0.0.0.0
  port: 9000
```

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

deriveYaml(Config)

case decodeYamlFile[Config]("config.yaml")
of Ok(cfg):
  echo cfg.server.host, ":", cfg.server.port, " debug=", cfg.debug
of Err(e):
  echo "configuration error: ", $e
  quit 1
```

`decodeYaml` maps `snake_case` keys to `camelCase` fields by default; use
`CodecOptions(naming: nsExact)` for exact names.

## Multi-document

`parseYaml`/`decodeYaml` accept exactly one document. A stream with `---`
separators belongs to `parseYamlDocs`/`decodeYamlDocs`:

```nim
case parseYamlDocs(text)
of Ok(docs):
  for i, doc in docs:
    echo "document ", i, ": ", doc
of Err(e):
  echo $e
```

`yamlDocs"..."` is validated at compile time and expands to a runtime
`parseYamlDocsConst` call; a stream has no single builder.

## Anchors and merge keys

Anchors/aliases are resolved at parse time; the value tree has no anchor
metadata. Merge keys (`<<: *base`) copy keys that are not already present, so
an explicit key written next to the merge wins:

```yaml
base: &base
  host: localhost
  port: 9000
production:
  <<: *base
  port: 443
```

`production.port` is `443`; `production.host` is `localhost`. Alias expansion is
bounded by `maxAliasNodes` and `maxAliasDepth`; a recursive alias is rejected.

## What the subset rejects

The parser fails loudly rather than guessing. Multi-line flow collections,
complex/explicit keys, `%TAG`, custom tags, YAML 1.1 booleans, multi-line
quoted scalars and compact nested sequences (`- - x`) are outside the subset.
If a configuration needs them, convert it to a supported form or use a full
YAML implementation; do not rely on a different meaning.

## Errors and limits

`YurtError` carries `kind`, `message`, `line`, `col`, `offset` and `path`.
Defaults: 16 MiB input, 128 nesting levels, 64 documents, 100,000 alias nodes,
alias depth 16, 8 MiB per scalar, merge keys on and duplicate keys rejected.

## Writing

`encodeYaml`/`renderYaml` emit block style, quote unsafe scalars, use literal
blocks for multi-line strings, and tag timestamps/bytes (`!!timestamp`,
`!!binary`) so the type survives. They do not preserve comments, anchors or
the original layout.

## What not to do

- Do not parse a path as text; use `parseYamlFile`/`decodeYamlFile`.
- Do not expect multi-line flow collections; write block style.
- Do not use mapping keys that are not strings; they are rejected.
- Do not use `yes`/`no`/`on`/`off` for booleans; they are strings in YAML 1.2.
- Do not rely on anchors surviving a write; they are expanded.