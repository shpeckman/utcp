# Using tools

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

Every error derives from `UTCP::Error`: `ConfigurationError`, `VariableNotFound`, `InvalidManual`, `ToolNotFound`, `ProtocolNotAllowed`, `InvalidArguments`, `InvalidToolSchema`, `SecurityError`, `TransportError` and `HTTPError`, which has the `status` and `body`.

## Differences from the Python implementation

- `post_processing` and tool repositories other than `in_memory` are rejected.
- `text` content is taken literally: variables in it are not replaced.
- Variables of manuals may not start with an underscore, which Python resolves to those of another manual.
- `security: []` makes an OpenAPI operation public, and a body is required only if the specification says so.
