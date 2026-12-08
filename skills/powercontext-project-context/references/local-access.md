# Local access on Windows

Installed package: `powercontext[cli,server]==1.4.0` in an isolated uv tool environment using Python 3.12.

```powershell
$pc = Join-Path $HOME '.local\bin\powercontext.exe'
$mcp = Join-Path $env:APPDATA 'uv\tools\powercontext\Scripts\fastmcp.exe'
& $pc --version
& $pc --help
```

## Activation status

The CLI and official skill are installed. No persistent server, host MCP registration,
capture hook, model API, or project Scope binding has been configured. An attempt
to start a hidden local server on port 18765 during installation was rejected by
automatic approval review (`blocked by policy`). Do not retry or work around that
rejection without the required approval. Installation does not prove server readiness.

Windows support is experimental upstream. Basic memory uses local SQLite and needs
no generation or embedding API. Full extraction and semantic recall require separately
configured model providers; do not infer API access from an Agent subscription.

## Connecting when an authorized server is available

Use the actual approved server URL. For a future local setup, bind only loopback,
choose an unoccupied port, and use `server run --no-env-file` to avoid discovering
repository `.env` files. This is setup guidance, not authorization to bypass the
blocked startup. Follow the upstream install guide and the current user's instructions.

Discover tools before calling them; their real input schemas are authoritative:

```powershell
# Set $server to the approved running server's base URL first.
& $pc --server-url $server --json ready
& $pc --server-url $server --json capabilities
& $mcp list "$server/mcp" --input-schema --json
& $mcp call "$server/mcp" resolve_scope_binding --input-json $argumentsJson --json
```

Construct `$argumentsJson` from the discovered schema using `ConvertTo-Json`.
Reuse the returned Scope ID for memory operations described in `scope-memory.md`.
For a known tool, replace `resolve_scope_binding` with its exact advertised name.
Inspect errors as well as content before reporting success. Never send secrets.

PowerContext 1.4.0 does **not** expose `memory` or `scope` CLI command groups;
these operations use MCP/API. `fastmcp.exe` is an installed dependency executable;
`python -m fastmcp` is not supported by this installed package.

Upstream version-matched installation guide:
https://github.com/oceanbase/powercontext/blob/powercontext-v1.4.0/docs/en/docs/get-started/install-and-run.md
