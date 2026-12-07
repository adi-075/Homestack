# homestack-agent

The VM side of [Homestack](../README.md), running on the Mac that hosts your VMs. A small, locked-down API that
creates, starts, stops, deletes, updates and schedules Linux VMs with Lima.

```bash
homestack-agent init --key "ssh-ed25519 AAAA... you@laptop"   # writes config, prints token
homestack-agent serve                                          # runs on 127.0.0.1:7878
homestack-agent doctor                                         # checks the setup
homestack-agent jump-keys                                      # locked-down key line for the jump user
homestack-agent rotate-token                                   # new API token
```

Normally installed by `host/setup-host.sh`. See the main README and
`docs/SECURITY.md`.
