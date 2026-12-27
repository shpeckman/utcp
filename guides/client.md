---
title: Using tools
description: Protocols, variables, credentials, validation, OpenAPI and errors
tags: [utcp, client]
---

# Using tools

## Configuration file

A client can load a `utcp.json`, the format shared by all UTCP implementations:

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

## Allowed protocols

By default a manual only registers tools that use its own protocol. A manual loaded from a file that lists HTTP tools must allow them:

```crystal
result = client.register(
  UTCP::File.new("github.json", allowed_communication_protocols: ["http"]),
  name: "github"
)
result.tools
result.rejected # tools left out, with the reason
```

Relative paths start from the client's `root`, the current directory by default.

## Variables

Call templates reference variables as `${NAME}` or `$NAME`. Those of a manual are prefixed with its name, with underscores doubled: `${KEY}` in the manual `my_api` is `my__api_KEY`. There is no fallback to `KEY`, so one manual cannot read the secrets of another. For the same reason, names in manuals may not start with an underscore.

Values come from `variables` in the configuration, then the dotenv files, then the environment. Values in `variables` may reference others without a prefix.

```crystal
client.required_variables("github.repos/get") # => ["github_API_KEY_0"]
```

Tools keep the references, not the values, so `client.tools` holds no secrets unless a template contains them literally.

## HTTP arguments

Arguments are placed in this order:

1. `header_fields` become headers.
2. `body_field`, `body` by default, becomes the body, encoded as `content_type`.
3. `{name}` in the URL is replaced.
4. The rest become query parameters. Lists repeat the parameter and `null` is left out.

JSON responses are parsed; anything else is returned as a string.

Credentials are `UTCP::APIKeyAuth`, `UTCP::BasicAuth` or `UTCP::OAuth2Auth` (client credentials).

## Server-sent events

`UTCP::SSE` places arguments like `UTCP::HTTP`, but has no default `body_field`. With a body the request is a POST, else a GET.

```crystal
client.stream("news.updates") do |event|
  puts event
  break if event["last"]? # ends the call
end
```

`client.call` waits for the end of the stream and returns an array, so use `stream` for endless ones. Data that is JSON is parsed. `event_type` passes on only events of that type.

A lost connection is resumed up to 5 times with `Last-Event-ID`, unless the request had a body or `reconnect` is false.

## Command line

```crystal
UTCP::Tool.new("log", inputs: LogArgs, via: UTCP::CLI.new(
  "cd UTCP_ARG_dir_UTCP_END",
  "git log --oneline -n UTCP_ARG_count_UTCP_END",
  env_vars: {"GIT_TOKEN" => "${TOKEN}"}))
```

- Commands are Bash and run in order in one shell, so `cd` and variables carry over. A failing command does not stop the next ones.
- `UTCP_ARG_name_UTCP_END` becomes the argument as a single value, with or without quotes around it. It is refused in arithmetic, backticks, `$'…'` and after here-documents. A command that itself evaluates its input, such as `eval`, `sh -c`, `let` or `[[ … -eq … ]]`, still runs what the argument contains.
- `$CMD_0_OUTPUT` holds what the first command printed, errors included. The result is the output of the last command; `append_to_final_output` chooses others.
- `$NAME` in commands is a shell variable. Pass configuration variables through `env_vars`.
- Commands see only a few variables of this process, such as `PATH` and `HOME`. `inherit_env_vars` names others.
- Calls end after 120 seconds and discovery after 60, together with everything the commands started.

As a manual, the commands print the manual or an OpenAPI specification. Bash is required; Windows is not supported.

## MCP

```crystal
client.register(UTCP::MCP.new({
  "files"  => UTCP::MCP::Server.new("npx", ["-y", "@modelcontextprotocol/server-filesystem", "/srv"]),
  "search" => UTCP::MCP::Server.new(url: "https://example.com/mcp", auth_token: "${TOKEN}"),
}), name: "mcp")

client.call("mcp.files.read_text_file", {path: "/srv/a.txt"})
client.close # ends the servers
```

Servers run as child processes or answer over Streamable HTTP. Protocol versions 2024-11-05 to 2026-07-28 work. A server that cannot be reached is logged and left out; registering fails when none can.

- Servers keep running between calls, until `client.close` or `client.deregister`. One that exits is started again by the next call; the call it interrupted is not repeated.
- Results are the structured content if there is any, else the content: one item alone, or an array. Text that is a JSON object or array is parsed.
- `auth` applies to HTTP servers without an `Authorization` header or `auth_token` of their own.
- `register_resources_as_tools` adds a tool `resource_name` for each resource.
- A tool of a server named like the manual is `name.tool`, not `name.name.tool`.
- `$NAME` is a configuration variable everywhere in the template, also in `args`.

Not supported: the HTTP+SSE transport of 2024-11-05, WebSocket, prompts, and tools that ask for further input.

## Validation

Arguments are checked against the tool's `inputs` before anything is sent. `UTCP::InvalidArguments#errors` lists the violations. Turn this off with `UTCP::Client.new(validate: false)`.

A tool whose schema is unusable raises `UTCP::InvalidToolSchema` when called; other tools are unaffected. Patterns that PCRE2 cannot compile are ignored.

## OpenAPI

A specification registered as a manual yields one tool per operation, named by its `operationId`, or by method and path. The body is a single argument, `body`.

Operations that ask for credentials reference `${API_KEY_0}`, `${USERNAME_0}`, `${CLIENT_ID_0}` and so on, numbered per security scheme. Give them directly with `auth_tools`, which is used where the kind matches:

```crystal
UTCP::HTTP.new("https://example.com/openapi.json",
  auth_tools: UTCP::APIKeyAuth.new("Bearer ${TOKEN}", "Authorization"))
```

Specifications loaded as text or from a file need `base_url` if they name no absolute server.

Left out, with a count in the log at warning level and the reasons at debug level: multipart bodies, file uploads, required cookies and operations that refer to other files. Bundle a specification split over several files first.

Parameter styles are not supported: `style`, `explode`, `deepObject` and the `collectionFormat` of 2.0 are ignored. Lists always repeat the parameter, and objects inside query parameters and forms are sent as JSON. Tools that need another style, such as those of Stripe with nested fields, pass validation but may be refused by the server.

## Errors

Every error derives from `UTCP::Error`: `ConfigurationError`, `VariableNotFound`, `InvalidManual`, `ToolNotFound`, `ProtocolNotAllowed`, `InvalidArguments`, `InvalidToolSchema`, `SecurityError`, `TransportError`, `InvalidResponse`, `ToolError` for failures an MCP server reports, and `HTTPError`, which has the `status` and `body`.

## Differences from the Python implementation

- `post_processing` and tool repositories other than `in_memory` are rejected.
- `text` content is taken literally: variables in it are not replaced.
- Variables of manuals may not start with an underscore, which Python resolves to those of another manual.
- Missing arguments of commands raise `InvalidArguments` instead of becoming `MISSING_ARG_name`, and `cd` lasts until the last command.
- MCP tools that report an error raise `ToolError`, and text such as `0123` stays text.
- Event streams follow redirects, checked like any other.
- `security: []` makes an OpenAPI operation public, and a body is required only if the specification says so.
