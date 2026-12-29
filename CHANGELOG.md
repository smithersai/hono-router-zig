# Release notes

## 0.1.0

This first release selects matching registrations from a fixed route table.
It includes a Zig module, a JSON command for comparing synthetic requests
and a test suite against Hono 4.13.27 and 4.12.14. See the
[matching contract](README.md#matching-contract) for the supported grammar,
borrowed lifetimes and differences from the older release.

Keep URL parsing, handler dispatch and middleware execution in the caller.
