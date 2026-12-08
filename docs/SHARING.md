# Sharing whole VMs (.hsvm files)

Send a friend, a classmate or another Mac of yours a complete, working system: the OS, your packages, your config and
your files. They import it and it runs.

## Export

- **Menu:** a VM's **⋯** menu → **Export as .hsvm file…**, then pick where to save it.
- **Command line:** `homestack export web1` (the file is kept in Homestack's own storage; the newest 5 exports are kept).
- **AI tools:** the `export_vm` tool saves it to ~/Downloads.

A running VM is stopped for a moment while its disk is copied (an instant APFS clone), then started again. The
package is compressed while the VM keeps running.

> **Think before you share.** The file contains *everything* on the VM's disk: shell history, SSH keys you made
> inside it, `.env` files, database contents. Only share VMs you've cleaned up, with people you trust.

## Import

- **Menu:** **⋯** (bottom right) → **Import a VM (.hsvm)…**, pick the file, choose a name.
- **Command line:** `cat file.hsvm | homestack import - newname`
- **AI tools:** the `import_vm` tool.

Have a regular disk file instead (`.qcow2`, `.img`, `.vmdk`, `.vdi`, `.vhdx`, `.ova`)? Use
**Import a disk image…**. See [Import a disk image](GUIDE.md#import-a-disk-image).

The imported VM:

- gets **your** SSH key (the sender's key is replaced), a new SSH port and a new machine identity,
- runs inside **your** limits (CPU and memory are lowered to fit if needed; a disk over your limit is refused),
- keeps the sender's distro, desktop/server type and network choice.

## What's in the file

A gzip tar with exactly three files:

| File | What it is |
|---|---|
| `homestack.json` | Format version, distro, kind, engine, CPU, memory, disk size, architecture, network, desktop password |
| `basedisk` | The distro image the VM was made from |
| `diffdisk` | The VM's own disk |

## Safety checks on import

Files from other people are treated as untrusted. Before anything runs, Homestack:

1. Lists the archive **without extracting** and refuses anything except those three plain files (no folders,
   links, `../` paths or extra files).
2. Checks the settings: known format, a distro and engine this Mac allows, sizes within your limits, and the same
   CPU architecture (an Intel VM can't run on Apple Virtualization).
3. Checks the disks: QEMU-format (qcow2) disks may not point at any other file (backing or data files could
   otherwise read files from your Mac into the VM). Apple Virtualization VMs must use plain raw disks.
4. Ignores the sender's Lima settings entirely. The VM is created from Homestack's own locked-down template, so
   no shared folders or port forwards can sneak in.
5. Replaces the login key with yours.

The system inside the VM is still the sender's. It can't reach your Mac or your home network (the same isolation as
every Homestack VM), but treat it like software from that person.

## Compatibility

`.hsvm` files work between Homestack 0.6 and later. A VM made on Apple silicon needs an Apple silicon Mac.
