## yurt — YAML 1.2 for Nimony, for configuration files.
##
## Parse to a `lattice.ValueNode`, decode into a Nim object, render back to
## text, or embed a literal with the NIF plugin. Errors are `Result`, never
## exceptions.

import yurt/parse
import yurt/write
import yurt/codec
import yurt/literal
import yurt/options
import yurt/error

export parse
export write
export codec
export literal
export options
export error