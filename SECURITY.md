# Security policy

## Reporting a vulnerability

**Please don't open a public issue for security problems.**

Report them privately through GitHub: go to the **Security** tab of this repository and click **Report a vulnerability**
([direct link](https://github.com/adi-075/Homestack/security/advisories/new)).

Please include what you found, how to reproduce it, and what an attacker could do with it. You'll get a reply within
7 days. This is a one-person project, so fixes may take a little longer, but you'll be kept up to date and credited
(unless you'd rather not be).

## Supported versions

| Version | Supported |
|---|---|
| 0.5.x (latest) | ✅ |
| older | ❌ please update with `./update.sh` |

## How Homestack is protected

The full security model (separate non-admin user, locked-down jump user, no open ports, secrets that never leave the Mac you use)
is in [docs/SECURITY.md](docs/SECURITY.md).
