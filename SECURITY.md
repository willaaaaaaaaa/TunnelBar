# Security Policy

## Supported versions

Security fixes target `main` and the latest tagged release on [GitHub Releases](https://github.com/willaaaaaaaaa/TunnelBar/releases).

## Reporting a vulnerability

Use [GitHub Private Vulnerability Reporting](https://github.com/willaaaaaaaaa/TunnelBar/security/advisories/new) to report suspected vulnerabilities privately. Keep undisclosed details out of public issues and pull requests.

Include:

- Affected version or commit SHA.
- macOS version and CPU architecture (`arm64` or `x86_64`).
- Minimal reproduction steps on an authorized local system, or the affected code path, preconditions, and observed impact if testing could cause harm.
- Sanitized logs with credentials, private keys, and internal hostnames removed.

## Scope

In-scope reports include SSH argument injection, unsafe process reclamation or signal delivery, symlink or permission bypasses on `~/.tunnelbar/config.json`, `~/.tunnelbar/credentials.json`, or `~/.tunnelbar/instance.lock`, and release-artifact integrity issues.

Local and GitHub Release builds currently use ad hoc signing without Apple notarization, as documented in [compatibility and distribution](docs/design/compatibility-and-distribution.md#distributing-a-binary).
