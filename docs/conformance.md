# yurt conformance

## Contract

yurt is a declared YAML 1.2 **configuration subset**, not a full
implementation. `README.md` lists what is supported and what fails. The
conformance gate is:

1. every valid fixture in `tests/vendor/yaml-test-suite/MANIFEST` parses;
2. every invalid fixture is rejected;
3. the unit suite covers the supported features, the explicit error cases and
   the alias/limit behaviour.

`tests/vendor/yaml-test-suite/` contains a small pinned subset from
[yaml-test-suite](https://github.com/yaml/yaml-test-suite)
(`data-2022-01-17`, MIT): sequence-of-mappings, flow mapping, block scalar
indicators, flow sequences, a separated comment, a non-specific tag, and two
invalid documents. The runner checks valid/invalid acceptance and compares the valid documents
against each test's `in.json` where one exists. The remaining gate is wider
coverage, not the comparison mechanism.

## Extending the subset

The upstream suite has ~3.8k files. To add a test:

1. Pick a test ID whose features are in the supported list.
2. Copy `<ID>/in.yaml` (and `<ID>/error` when the test is invalid) under
   `tests/vendor/yaml-test-suite/`.
3. Add `valid <ID>` or `invalid <ID>` to `MANIFEST`.
4. Run `./ci/check.sh`.

Tests outside the subset must be listed as unsupported in the package docs
rather than accepted with different semantics. In particular, multi-line flow
collections, complex keys, `%TAG`, custom tags, YAML 1.1 booleans and
multi-line quoted scalars are deliberate exclusions.

## Next gate

Full conformance would require a YAML 1.2 scanner/parser (libyaml or the
NimYAML architecture) and the complete suite, including value comparison
against `in.json`. That is a separate project from this configuration subset.