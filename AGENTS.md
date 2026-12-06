# yurt — agent notes

- yurt is the YAML front-end. It depends on `lattice` and `std`; never on
  `tome`, `jot`, HTTP, SQL or DI. `ci/check.sh` enforces it.
- It is a **declared subset**, not a YAML 1.2 implementation. Every unsupported
  construct must fail with a precise error; never approximate it silently.
- Block parsing is line-oriented; flow parsing is character-oriented and
  single-line. Keep that split: multi-line flow is out of the subset.
- Supported: block maps/sequences, single-line flow, plain/single/double
  quoted scalars, `|`/`>` block scalars with chomping/indent, anchors/aliases,
  merge keys, multi-doc, core schema, `!!timestamp`, `!!binary`, `!!str`,
  `!!int`, `!!float`, `!!bool`, `!!null`.
- String keys only. Non-string keys are `yeSemantic`. Duplicate explicit keys
  are rejected; a merged key may be overridden by an explicit one.
- Anchors/aliases have a node budget (`maxAliasNodes`) and depth budget
  (`maxAliasDepth`). Never expand aliases without them.
- The parser builds a mutable node tree, then emits one `lattice.ValueNode`.
  Do not expose the mutable tree.
- Errors are `Result[..., YurtError]`; first failure wins; include line/column,
  byte offset and key path.
- `deriveYaml` runs the shared `deriveCodec` plugin; `decodeYaml` is a
  template so the generated overload is visible. `strict` controls required
  fields; `allowMissingKeys` keeps declared defaults in the generic decoder.
- Writer is block style and data-first; no comments/anchors/layout.
- Plugin limits: 256 KiB / 128 levels. `yaml`/`yamlFile` expand to builder
  calls; `yamlDocs` is validated at compile time and parsed at runtime.
- Run `NIMONY=~/Development/projects/nimony-src/bin/nimony ./ci/check.sh`.