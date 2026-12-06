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

case decodeYamlFile[Config]("examples/config.yaml")
of Ok(c):
  echo c.server.host, ":", c.server.port, " debug=", c.debug
of Err(e):
  echo $e
  quit 1