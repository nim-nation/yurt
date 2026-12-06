## Compile-time YAML literals and embedded files.
##
## `yaml"..."` expands to `ValueBuilder` calls, so the runtime does not parse
## the text again. `yamlDocs"..."` is validated at compile time and parsed at
## runtime (a multi-document stream has no single builder), which is still
## safe because the text is fixed. `yamlFile` embeds one document.

import lattice
import yurt/parse

export lattice
export parse

template yaml*(s: static string): ValueNode {.plugin: "deps/yurtplugin".}

template yamlDocs*(s: static string): seq[ValueNode] {.plugin: "deps/yurtplugin".}

template yamlFile*(path: static string): ValueNode {.plugin: "deps/yurtplugin".}