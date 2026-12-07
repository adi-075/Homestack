"""Strict input checks. Everything that reaches limactl passes through here first."""

from __future__ import annotations

import re

# VM names: lowercase letters, digits and dashes, must start with a letter.
# Short enough to keep SSH host aliases and Lima paths tidy.
NAME_RE = re.compile(r"^[a-z][a-z0-9-]{0,30}[a-z0-9]$|^[a-z]$")

# Public keys we accept for the VM login user. Includes Secure Enclave
# (Secretive) ECDSA keys and FIDO security keys.
PUBKEY_RE = re.compile(
    r"^(ssh-ed25519|ecdsa-sha2-nistp256|ecdsa-sha2-nistp384|"
    r"sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com|ssh-rsa)"
    r" [A-Za-z0-9+/]+={0,3}( [A-Za-z0-9@._:+-]{1,100})?$"
)

RESERVED_NAMES = {"default", "all", "host", "localhost"}


def valid_name(name: str) -> bool:
    return bool(NAME_RE.match(name)) and name not in RESERVED_NAMES


# Hostnames inside VMs (RFC 1123): lowercase labels of letters, digits and dashes, dot-separated.
HOSTNAME_RE = re.compile(r"^(?=.{1,253}$)[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*$")


def valid_hostname(host: str) -> bool:
    return bool(HOSTNAME_RE.match(host)) and host not in ("localhost",)


def valid_pubkey(key: str) -> bool:
    return bool(PUBKEY_RE.match(key.strip()))
