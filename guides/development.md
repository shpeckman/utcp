---
title: Development
description: Dependencies, naming and how the specs work
tags: [development]
---

# Development

```sh
shards install
crystal spec
```

- A `shard.override.yml`, which git ignores, can point to a local checkout of [mcp](https://github.com/shpeckman/mcp).
- HTTP, event streams, environments and MCP connections come from that shard.
- `shard.yml` requires Crystal 1.20.3 for its limit on YAML aliases, not for its API. Do not lower it.
- Within `UTCP`, `MCP` is the call template. Write `::MCP` for the shard.
- The rules in [Security](security.md) are enforced by `src/utcp/http/guard.cr`, `src/utcp/http/request.cr`, `src/utcp/cli/script.cr`, `src/utcp/cli/substitution.cr` and `Guarded` in the mcp shard.

Do not run `crystal spec` twice at once with the same `CRYSTAL_CACHE_DIR`: both write the same program, and the specs start that program themselves as an MCP server.
