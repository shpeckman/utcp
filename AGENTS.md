# utcp

Crystal client for the Universal Tool Calling Protocol.

## Documentation

- [Using tools](guides/client.md)
- [Security](guides/security.md): rules that `src/utcp/http/guard.cr` and `src/utcp/http/transport.cr` enforce
- [Adding a protocol](guides/protocols.md)

## Development

```sh
shards install
crystal spec
```

json-schema is used from `../../json-schema`. Treat manuals, specifications and responses as untrusted. Update the relevant guide when changing public behavior.
