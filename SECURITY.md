# Security Policy

Raccoon deletes files, uninstalls apps and runs maintenance on your Mac, so its safety boundaries, deletion logic and install and update flow are treated as security-sensitive.

## Reporting a Vulnerability

Open an issue at <https://github.com/lnardev/raccoon/issues> asking for a private contact, without any detail of the problem. Do not publish steps that reproduce an unpatched vulnerability.

If the problem also exists in [Mole](https://github.com/tw93/Mole), the project Raccoon is forked from, report it to Mole as its own security policy describes.

This is a personal fork maintained on a best-effort basis. Fixes go to the current `main` branch only.

## What Counts

- Path validation bypasses, or deletion outside the intended boundaries
- Unsafe handling of symlinks or path traversal
- Unexpected privilege escalation or unsafe `sudo` behavior
- Sensitive data removal that bypasses documented protections
- Install, update or checksum integrity problems

Cleanup that misses junk or refuses to remove something is an ordinary bug.

The design and its known limitations are in [SECURITY_DESIGN.md](docs/SECURITY_DESIGN.md).
