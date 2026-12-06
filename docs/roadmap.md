# yurt roadmap

## Near term

- Multi-line flow collections and multi-line quoted scalars, with the same
  fail-fast parser.
- More official yaml-test-suite coverage for the supported subset; the runner
  already compares `in.json`.
- `rename`/`skip` in `deriveYaml` once the shared codec supports them.
- A writer option for anchors/aliases (currently expanded) and for flow style.

## Later

- Full YAML 1.2 conformance (complex keys, `%TAG`, custom tags, sets/omap).
  That is a scanner/parser project, not a configuration subset.
- Comment-preserving edits; the current writer is data-first.
- A YAML 1.1 compatibility mode for legacy files (`yes`/`no`/`on`/`off`,
  sexagesimal), opt-in and clearly labelled.