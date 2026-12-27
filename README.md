# IKEv2 VPN in one command

**Turns a fresh Ubuntu or Debian server into your own IKEv2/IPSec VPN. One script replaces a 22-step setup.**

![Bash](https://img.shields.io/badge/shell-Bash-4EAA25)
![strongSwan](https://img.shields.io/badge/VPN-strongSwan-0078D4)
![AWS EC2](https://img.shields.io/badge/tested%20on-AWS%20EC2-FF9900)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

Windows, macOS, iOS and Linux have IKEv2 built in or in their standard packages, and Android has the free strongSwan app.

## Set up the server

You need a new Ubuntu 20.04+ or Debian 11+ server with a public address, root access, and these ports open: **22/tcp**, **500/udp** and **4500/udp**.

```bash
git clone https://github.com/CipherxHub/cipherxhub-ikev2-vpn.git
cd cipherxhub-ikev2-vpn
less setup-vpn.sh          # read it first: it runs as root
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

## Connect a device

1. Copy `/root/vpn-export/ca-cert.pem` from the server to your device and install it as a trusted certificate.
2. Add an IKEv2 VPN with your server's address, username and password.

[Step-by-step instructions](docs/clients.md) for Windows, macOS, iOS, Android and Linux.

## What the script does

| Step | Result |
|---|---|
| Installs strongSwan | The VPN server |
| Creates certificates | A 4096-bit certificate authority (10 years) and server certificate (5 years) |
| Writes the settings | `/etc/ipsec.conf` and `/etc/ipsec.secrets`, for 1 to 10 users |
| Sets up the firewall | UFW with SSH and the two VPN ports open, and traffic routed for clients |
| Exports what you need | `/root/vpn-export/` with the certificate and a summary |

Prefer to do it by hand? [All 22 steps](manual-steps.md) are written out.

## Before you run it

> [!WARNING]
> - **Use a new server.** It replaces the IPSec settings and changes the firewall. If you reach SSH on a port other than 22, allow that port first or you could lock yourself out.
> - **Running it again starts over.** It makes new certificates and replaces the user list, so every device must install the new certificate.

- **Keep the authority key safe.** `ca-key.pem` stays in `~/pki/private/` and `/etc/ipsec.d/private/`. Move it off the server once you're set up.
- **Use long, unique passwords.** Users sign in with a password (EAP-MSCHAPv2), stored in `/etc/ipsec.secrets`, which only root can read.
- **Older encryption is allowed as a fallback** for old devices (SHA-1 and 1024-bit key exchange). Remove those entries from the `ike=` and `esp=` lines if all your devices are recent.
- DNS goes to Google (8.8.8.8). Change `rightdns` to use another provider.

## Manage it

**Add a user:** add this line to `/etc/ipsec.secrets`, then restart.

```
newuser : EAP "a-long-password"
```

```bash
sudo systemctl restart strongswan-starter
```

**Something isn't working?**

```bash
sudo systemctl status strongswan-starter      # is it running?
sudo ufw status verbose                       # are 500/udp and 4500/udp open?
cat /proc/sys/net/ipv4/ip_forward             # should print 1
sudo journalctl -u strongswan-starter -f      # watch a connection attempt
```

On a cloud server, check the provider's own firewall too, such as AWS security groups.

## License

[MIT](LICENSE)
