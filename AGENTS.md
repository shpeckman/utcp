# utcp

Crystal client for the Universal Tool Calling Protocol.

## Documentation

- [Using tools](guides/client.md)
- [Security](guides/security.md): rules that `src/utcp/http/guard.cr`, `src/utcp/http/transport.cr`, `src/utcp/utcp/environment.cr` and `src/utcp/cli/script.cr` enforce
- [Adding a protocol](guides/protocols.md)

## Development

```sh
shards install
crystal spec
```

The MCP specs start the spec program itself as a server, see `spec/fake_mcp_server.cr`.

Treat manuals, specifications and responses as untrusted. Update the relevant guide when changing public behavior.
