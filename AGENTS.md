# utcp

Crystal client for the Universal Tool Calling Protocol.

## Documentation

- [Using tools](guides/client.md)
- [Security](guides/security.md): rules that `src/utcp/http/guard.cr`, `src/utcp/http/request.cr`, `src/utcp/cli/script.cr` and `Guarded` in the mcp shard enforce
- [Adding a protocol](guides/protocols.md)

## Development

```sh
shards install # a shard.override.yml can point to local checkouts
crystal spec
```

The MCP specs start the spec program itself as a server, see `spec/support/fake_mcp_server.cr` in the mcp shard.

HTTP, event streams, environments and MCP connections come from the [mcp](https://github.com/shpeckman/mcp) shard. Within `UTCP`, `MCP` is the call template; write `::MCP` for the shard.

Treat manuals, specifications and responses as untrusted. Update the relevant guide when changing public behavior.
