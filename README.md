# UTCP

Crystal client for the [Universal Tool Calling Protocol](https://www.utcp.io/). A *manual* describes tools and how to reach them; the client then calls each tool directly over its own protocol, without a wrapper server.

Supported protocols: `http`, `text` and `file`. OpenAPI 2.0, 3.0 and 3.1 specifications work as manuals.

## Installation

```yaml
# shard.yml
dependencies:
  utcp:
    path: /path/to/utcp
```

utcp needs a json-schema with `check_patterns`, which is not released yet. Until then, point to a checkout of it:

```yaml
# shard.override.yml
dependencies:
  json-schema:
    path: /path/to/json-schema
```

## Quick start

```crystal
require "utcp"

client = UTCP::Client.new
client.register(UTCP::HTTP.new("https://example.com/utcp"), name: "weather")

client.search("weather forecast").each { |tool| puts tool.name }
client.call("weather.get_weather", {location: "Oslo"}) # => JSON::Any
client.call("weather.get_weather", {location: "Oslo"}, as: Weather)
```

Or load a `utcp.json`, the format shared by all UTCP implementations:

```json
{
  "variables": {"weather_API_KEY": "$WEATHER_KEY"},
  "load_variables_from": [{"variable_loader_type": "dotenv", "env_file_path": ".env"}],
  "manual_call_templates": [
    {"name": "weather", "call_template_type": "http", "url": "https://example.com/utcp"}
  ]
}
```

```crystal
client = UTCP::Client.new("utcp.json")
client.failures # manuals that could not be loaded, by name
```

## Providing tools

```crystal
struct WeatherArgs
  include JSON::Serializable
  getter location : String
end

tool = UTCP::Tool.new("get_weather",
  description: "Returns the current weather",
  inputs: WeatherArgs,
  via: UTCP::HTTP.new("https://example.com/weather"))

UTCP::Manual.new([tool]).to_json # serve this at /utcp
```

## Guides

- [Using tools](guides/client.md): protocols, variables, credentials, validation, errors and OpenAPI
- [Security](guides/security.md): what manuals can and cannot do
- [Adding a protocol](guides/protocols.md)
