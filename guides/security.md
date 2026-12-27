# Security

Manuals and specifications are remote input that names URLs for this process to call. These rules always apply:

- Only HTTPS is used, except for HTTP to loopback hosts.
- A manual fetched from a remote server cannot point tools or token requests at this machine.
- Arguments can fill in a URL, but cannot move a request to this machine or add `..` segments.
- Every redirect is checked the same way, and a remote server cannot redirect to this machine.
- Redirects to another origin lose all headers except `Accept`, `Accept-Language`, `Content-Type` and `User-Agent`. A request with a body is not sent on.
- Responses over 64 MiB are refused.

Not covered:

- Hosts are judged by name. A public name that resolves to a private address is not detected.
- HTTPS to private networks is allowed.
- `allowed_communication_protocols` with `file` lets a manual read any file this process can.
