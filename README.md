# coffre.sh: an encrypted vault for GPG keys and SSH configs

**ESGI · Bachelor 3 Networks & Security · Advanced Linux administration exam (December 2026)**
by Ramzi Zerhouni and Youssef El Boukaili

A single Bash script (about 190 commented lines) that installs, opens and closes an encrypted vault, then stores
GPG keys and SSH host configurations in it. *Coffre* is French for safe. The messages and comments in the script
are in French.

The vault is a 5 GB file encrypted with **LUKS2** and formatted as **ext4**. The script runs as a normal user and
only calls `sudo` for the root commands (`cryptsetup`, `mount`, `chattr`).

## Requirements

Debian or similar, with `cryptsetup`, `e2fsprogs`, `gnupg`, `openssh-client` and `sudo`.

## Commands

| Command | What it does |
|---|---|
| `./coffre.sh install` | Creates the 5 GB file, encrypts it with LUKS2, formats it as ext4 and mounts it. Then it creates the SSH template and the alias file, and offers to generate a GPG key and import an SSH host. |
| `./coffre.sh open` | Unlocks the vault and mounts it on `~/coffre` |
| `./coffre.sh close` | Unmounts and locks the vault, then makes the file immutable |
| `./coffre.sh gpg-gen` | Generates a key pair (ed25519, valid one year), exports the public key to the vault and offers to export the private key |
| `./coffre.sh gpg-export pub\|sec <email>` | Exports a key from the keyring to the vault |
| `./coffre.sh gpg-import` | Imports a key from the vault into the keyring (pick it from a menu) |
| `./coffre.sh ssh-template` | (Re)creates the SSH config for `ssh -F` and the `evsh` alias |
| `./coffre.sh ssh-import [host]` | Copies a `Host` block from `~/.ssh/config` and its key pair into the vault, then points `IdentityFile` at the copied key |

`SIZE_MB` changes the vault size (default 5120).

## Layout

```
~/.coffre.img            600, immutable (chattr +i) while the vault is closed
~/.evsh_aliases  ──────► symlink to ~/coffre/aliases (sourced from ~/.bashrc)
~/coffre/                700, mounted nosuid,nodev,noexec
├── aliases              alias evsh="ssh -F ~/coffre/ssh/config"
├── gpg/                 <email>.pub.asc (600) · <email>.sec.asc (400 + immutable)
└── ssh/
    ├── config           the vault's SSH config, with a hardened Host * block first
    └── keys/            private keys 400 + immutable, .pub 600
```

## Security choices

- **LUKS2** with cryptsetup's defaults (aes-xts, argon2id). The file is filled from `/dev/urandom` first, so free
  space can't be told apart from data.
- **Closed vault:** the file gets `chattr +i`, so nobody can delete or overwrite it, root included, without
  removing the attribute first.
- **GPG private key:** it stays encrypted by its passphrase and is only stored inside the vault, read-only and
  immutable. The passphrase reaches gpg through stdin, never as a command-line argument.
- **Permissions** are applied again after every GPG or SSH command, even when the command fails (`trap perms EXIT`).
- **SSH config:** `Host *` comes first (`IdentitiesOnly`, no agent or X11 forwarding). Since SSH keeps the first
  value it reads, these settings apply to every imported host.

## Example

```bash
./coffre.sh install
source ~/.evsh_aliases
evsh p2
./coffre.sh close
```

## Known limitations

- Importing a host that is already in the vault adds its block a second time.
- Only the first `IdentityFile` of a block is copied. `Host=…` syntax and `Include` are not handled.

## License

[MIT](LICENSE)
