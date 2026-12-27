---
title: Security
description: What manuals can and cannot do
tags: [security]
---

# Security

Manuals and specifications are remote input that names URLs for this process to call. These rules always apply:

- Only HTTPS is used, except for HTTP to loopback hosts.
- A manual fetched from a remote server cannot point tools or token requests at this machine.
- Arguments can fill in a URL, but cannot move a request to this machine or add `..` segments.
- Every redirect is checked the same way, and a remote server cannot redirect to this machine.
- Redirects to another origin lose all headers except `Accept`, `Accept-Encoding`, `Accept-Language`, `Content-Type` and `User-Agent`. A request with a body is not sent on.
- Responses, command output and MCP messages over 64 MiB are refused.
- Arguments reach commands through the environment, never as part of the script.
- Commands and MCP servers see only the variables of this process that are known to be harmless or that the template names.

A manual only uses `cli` or `mcp` if it is loaded that way or `allowed_communication_protocols` lists them. Listing either lets the manual run any command as this user, now and whenever it changes. Do so only for manuals you would run as a program.

Not covered:

- Hosts are judged by name. A public name that resolves to a private address is not detected.
- HTTPS to private networks is allowed.
- `allowed_communication_protocols` with `file` lets a manual read any file this process can.
