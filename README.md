# IKEv2 VPN in one command

**Turns a fresh Ubuntu or Debian server into your own IKEv2/IPSec VPN. One script replaces a 22-step setup, then manages users and certificates.**

![Bash](https://img.shields.io/badge/shell-Bash-4EAA25)
![strongSwan](https://img.shields.io/badge/VPN-strongSwan-0078D4)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

Windows, macOS, iOS and Linux have IKEv2 built in or in their standard packages, and Android has the free strongSwan app.

## Set up the server

You need a new Ubuntu 20.04+ or Debian 11+ server with a public address, root access, and these ports open: your SSH port (usually **22/tcp**), **500/udp** and **4500/udp**.

```bash
git clone https://github.com/CipherxHub/cipherxhub-ikev2-vpn.git
cd cipherxhub-ikev2-vpn
less setup-vpn.sh                      # read it first: it runs as root
sudo bash setup-vpn.sh --dry-run       # optional: see every change without making any
sudo bash setup-vpn.sh
```

It asks a few questions and does the rest:

```
[INFO]  Detected public IP: 203.0.113.10
  Use this IP? [Y/n]: Y
  How many VPN users do you want to create? [1-10]: 2
  Enter username for user #1: alice
  Enter password for alice:
  ...
  VPN client subnet [default: 10.10.10.0/24]:
  Proceed with installation? [Y/n]: Y
```

To run it without questions, give the answers as options:

```bash
sudo bash setup-vpn.sh --yes --server vpn.example.com --user alice --user bob
```

That generates a password for each user and prints it once. To choose the passwords, put `name:password` lines in a file only root can read and pass `--users-file FILE`. Passwords are never accepted on the command line, where other accounts could see them.

## Connect a device

The script writes these to `/root/vpn-export/`. None of them contains a password.

| File | For |
|---|---|
| `NAME.mobileconfig` | iPhone, iPad and Mac: open it to add the VPN |
| `windows-setup.ps1` | Windows 10/11: run it as Administrator to add the VPN |
| `ca-cert.pem`, `ca-cert.crt` | Everything else: the certificate to trust (two names, same file) |
| `vpn-info.txt` | A summary |

[Step-by-step instructions](docs/clients.md) for Windows, macOS, iOS, Android and Linux.

## What the script does

| Step | Result |
|---|---|
| Installs strongSwan | The VPN server |
| Creates certificates | A 4096-bit certificate authority (10 years) and server certificate (5 years) |
| Writes the settings | `/etc/ipsec.conf` and `/etc/ipsec.secrets` |
| Sets up the firewall | UFW with SSH and the two VPN ports open, and traffic routed for clients |
| Exports what you need | `/root/vpn-export/` with the certificate and client files |

It copies the settings it changes to `/var/backups/cipherxhub-vpn/` first. If a step fails after that, it puts them back.

Prefer to do it by hand? [All 22 steps](manual-steps.md) are written out.

## Manage it

```bash
sudo bash setup-vpn.sh user list
sudo bash setup-vpn.sh user add carol
sudo bash setup-vpn.sh user passwd carol
sudo bash setup-vpn.sh user remove carol
sudo bash setup-vpn.sh status          # service, firewall, certificates, who is connected
sudo bash setup-vpn.sh renew-cert      # new server certificate; devices need no changes
sudo bash setup-vpn.sh uninstall       # restore the earlier settings
```

- **User changes don't restart the VPN.** Removing a user or changing a password ends that user's open sessions; everyone else stays connected.
- **`user add` and `user passwd` ask for the password.** Use `--generate` to have one made, or `--password-stdin` in scripts.
- **`uninstall` keeps** the certificate authority, a backup of the last settings and the installed packages, and tells you where they are.

`sudo bash setup-vpn.sh --help` lists every option.

## Running it again

Running the setup again is safe. It keeps the certificate authority, the server certificate, the users and their passwords, and changes only what you ask for:

```bash
sudo bash setup-vpn.sh --yes --subnet 10.20.0.0/24
```

- It replaces the `ikev2-vpn` section of `/etc/ipsec.conf`. Your own `ike=`, `esp=`, `leftid=`, `rightdns=` and address range are kept; other edits there are not, but the old file is in the backup.
- Servers set up with an earlier version of this script are recognised and kept in the same way.
- `--new-ca` starts over with a new authority. Every device then has to install the new certificate.

## Before you run it

> [!WARNING]
> **Use a new server.** The script takes over the IPSec settings and turns on the firewall, which blocks every incoming port except SSH, the VPN and what UFW already allows. It lists the TCP ports this affects before you confirm.

- **SSH stays open.** The script detects the port SSH listens on. If yours is unusual, add `--ssh-port PORT` to be sure.
- **Keep the authority key safe.** `ca-key.pem` is in `/root/pki/private/`. Anyone who has it can impersonate your server. You can move it off the server and pass `--ca-key FILE` when a new server certificate is needed.
- **Use long, unique passwords.** Users sign in with a password (EAP-MSCHAPv2), stored in `/etc/ipsec.secrets`, which only root can read. The backups hold copies of that file, so they are readable only by root too.
- **IPv6 is not covered by default.** Clients get an IPv4 address, so a device that also has IPv6 can reach IPv6 sites outside the VPN. `--block-ipv6` pulls that traffic into the tunnel and drops it there. Windows also needs a route for it, which `windows-setup.ps1` adds.
- **Older encryption is allowed as a fallback** (SHA-1 and 1024-bit key exchange), because Windows uses it unless told otherwise. If all your devices use the generated files or recent apps, refuse it with `--modern-crypto`.
- **DNS goes to Google** (8.8.8.8 and 8.8.4.4). Use `--dns` to choose another provider.
- **Clients can't reach 169.254.169.254**, the address where cloud providers hand out a server's own credentials.

## Something isn't working?

```bash
sudo bash setup-vpn.sh status                 # what is wrong?
sudo journalctl -u strongswan-starter -f      # watch a connection attempt
```

On a cloud server, check the provider's own firewall too, such as AWS security groups.

## Tests

```bash
bash tests/run.sh
```

The tests run as a normal user, in temporary directories, with stand-ins for every system command. They don't replace a try on a real server.

## License

[MIT](LICENSE)
