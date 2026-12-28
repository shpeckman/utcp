# UTCP

Crystal client for the [Universal Tool Calling Protocol](https://www.utcp.io/). A *manual* describes tools and how to reach them; the client then calls each tool directly over its own protocol, without a wrapper server.

Supported protocols: `http`, `sse`, `cli`, `mcp`, `text` and `file`. OpenAPI 2.0, 3.0 and 3.1 specifications work as manuals.

## Installation

```yaml
dependencies:
  utcp:
    github: shpeckman/utcp
```

Needs Crystal 1.20.3 or newer. Older versions do not limit what YAML aliases expand to, so a small OpenAPI specification could use up all memory.

## Quick start

```crystal
require "utcp"

client = UTCP::Client.new
client.register(UTCP::HTTP.new("https://example.com/utcp"), name: "weather")

client.search("weather forecast").each { |tool| puts tool.name }
client.call("weather.get_weather", {location: "Oslo"}) # => JSON::Any
client.call("weather.get_weather", {location: "Oslo"}, as: Weather)
```

## Guides

- [Using tools](guides/client.md): configuration, protocols, variables, credentials, validation, errors and OpenAPI
- [Providing tools](guides/manuals.md)
- [Security](guides/security.md): what manuals can and cannot do
- [Adding a protocol](guides/protocols.md)
- [Development](guides/development.md)
