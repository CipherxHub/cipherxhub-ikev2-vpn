# 🔒 CipherxHub IKEv2 VPN — One-Command Setup

<div align="center">

![Bash](https://img.shields.io/badge/Shell-Bash-4EAA25?style=flat-square&logo=gnu-bash&logoColor=white)
![StrongSwan](https://img.shields.io/badge/VPN-StrongSwan-0078D4?style=flat-square)
![IKEv2](https://img.shields.io/badge/Protocol-IKEv2%2FIPSec-FF6B35?style=flat-square)
![Ubuntu](https://img.shields.io/badge/OS-Ubuntu%2022.04+-E95420?style=flat-square&logo=ubuntu&logoColor=white)
![AWS](https://img.shields.io/badge/Tested%20on-AWS%20EC2-FF9900?style=flat-square&logo=amazonaws&logoColor=white)
![License](https://img.shields.io/badge/License-MIT-green?style=flat-square)

**Deploy a production-grade IKEv2/IPSec VPN server in under 3 minutes.**  
Automates all 22 manual steps — PKI, StrongSwan, UFW, multi-user support — with a single script.

[Manual Setup Guide](manual-steps.md) . [Features](#-features) · [Quick Start](#-quick-start) · [How It Works](#-how-it-works) · [Client Setup](#-client-setup) · [Security](#-security-notes) · [Troubleshooting](#-troubleshooting)

</div>

---

## ✨ Features

| Feature | Details |
|---|---|
| 🔑 **Full PKI automation** | Generates 4096-bit RSA CA + server certificates |
| 👥 **Multi-user support** | Create up to 10 VPN users during installation |
| 📱 **CA certificate export** | Export CA cert for client device import |
| 🔥 **UFW firewall** | NAT masquerade, MSS clamping, IPSec forward rules |
| 📦 **Zero pre-config** | Detects your public IP and network interface automatically |
| 🔁 **Idempotent-safe** | Backs up existing configs before overwriting |
| 🖥️ **Multi-platform clients** | Windows, macOS, iOS, Android setup instructions |

---

## ⚡ Quick Start

### Prerequisites

- Ubuntu 20.04 / 22.04 / 24.04 (or Debian 11+)
- AWS EC2, DigitalOcean, Linode, or any VPS with a public IP
- Root / sudo access
- Inbound ports open: **22/tcp** (SSH), **500/udp**, **4500/udp**

### One-Command Deploy

```bash
# Download and run
wget https://raw.githubusercontent.com/cipherxhub/cipherxhub-ikev2-vpn/main/setup-vpn.sh
sudo bash setup-vpn.sh
```

Or clone the repo:

```bash
git clone https://github.com/cipherxhub/cipherxhub-ikev2-vpn.git
cd cipherxhub-ikev2-vpn
sudo bash setup-vpn.sh
```

### What you'll be asked

```
[INFO]  Detected public IP: 13.234.5.154
  Use this IP? [Y/n]: Y

  How many VPN users do you want to create? [1-10]: 2
  Enter username for user #1: alice
  Enter password for alice: ********
  Confirm password: ********
  Enter username for user #2: bob
  Enter password for bob: ********
  Confirm password: ********

  VPN client subnet [default: 10.10.10.0/24]:

Proceed with installation? [Y/n]: Y
```

That's it. The script handles everything else.

---

## 🔧 How It Works

The script automates all 22 manual steps across 7 phases:

```
Phase 1 — Interactive configuration (IP, users, password, subnet)
Phase 2 — Install StrongSwan + PKI tools via apt
Phase 3 — Generate PKI: CA key → CA cert → server key → server cert
Phase 4 — Write /etc/ipsec.conf and /etc/ipsec.secrets
Phase 5 — Configure UFW: NAT masquerade, MSS clamp, IPSec forward rules
Phase 6 — Enable & start strongswan-starter service
Phase 7 — Export CA cert → /root/vpn-export/
```

### Generated files

```
/etc/ipsec.d/
├── cacerts/ca-cert.pem        # CA certificate (distribute to clients)
├── certs/server-cert.pem      # Server certificate
└── private/
    ├── ca-key.pem             # CA private key  (keep secret!)
    └── server-key.pem         # Server private key (keep secret!)

/root/vpn-export/
├── ca-cert.pem                # Copy to client devices
└── vpn-info.txt               # Connection summary
```

---

## 💻 Client Setup

### Important: Import CA Certificate First

Before configuring any VPN client, you must import the CA certificate to establish trust. The CA cert is located at:
- **Server**: `/etc/ipsec.d/cacerts/ca-cert.pem`
- **Exported**: `/root/vpn-export/ca-cert.pem`

### Windows 10 / 11

**Step 1: Import CA Certificate**

```powershell
# Run PowerShell as Administrator
# Copy ca-cert.pem to your Windows machine first, then:

Import-Certificate -FilePath .\ca-cert.pem -CertStoreLocation Cert:\LocalMachine\Root
```

Or manually:
1. Right-click `ca-cert.pem` → **Install Certificate**
2. Select **Local Machine** → **Next**
3. Select **Place all certificates in the following store**
4. Browse and select **Trusted Root Certification Authorities**
5. Click **Next** → **Finish**

**Step 2: Configure VPN**

1. Go to **Settings → Network & Internet → VPN → Add a VPN connection**
2. Fill in:
   - **VPN provider**: Windows (built-in)
   - **Connection name**: CipherxHub VPN
   - **Server name**: `<your-server-ip>`
   - **VPN type**: IKEv2
   - **Sign-in info**: Username and password
3. Click **Save** and connect

### macOS

**Step 1: Import CA Certificate**

1. Copy `ca-cert.pem` to your Mac (via AirDrop, SCP, or USB)
2. Double-click the certificate file
3. **Keychain Access** will open → select **Login** keychain
4. Find the certificate → right-click → **Get Info**
5. Expand **Trust** → set **IPSec** to **Always Trust**

**Step 2: Configure VPN**

1. Go to **System Settings → VPN** (or **Network → VPN** on older macOS)
2. Click **Add VPN Configuration** → select **IKEv2**
3. Fill in:
   - **Description**: CipherxHub VPN
   - **Server**: `<your-server-ip>`
   - **Remote ID**: `<your-server-ip>`
   - **Local ID**: (leave empty)
   - **Authentication**: Username
   - **Username**: Your VPN username
   - **Password**: Your VPN password
4. Click **OK** and connect

### iOS / iPadOS

**Step 1: Import CA Certificate**

Option A - via Files app:
1. Email `ca-cert.pem` to yourself or transfer via AirDrop
2. Open the file in Files app
3. Tap **Install** → enter your device passcode
4. Tap **Install** again to confirm

Option B - via Configuration Profile:
1. Send `ca-cert.pem` to your device
2. Go to **Settings → General → VPN & Device Management**
3. Tap the profile → **Install**

**Step 2: Configure VPN**

1. Go to **Settings → General → VPN → Add VPN Configuration**
2. Select **IKEv2**
3. Fill in:
   - **Description**: CipherxHub VPN
   - **Server**: `<your-server-ip>`
   - **Remote ID**: `<your-server-ip>`
   - **Use Certificate**: Enable
   - **Certificate**: Select the imported CA
   - **Authentication**: Username
   - **Username**: Your VPN username
   - **Password**: Your VPN password
4. Tap **Done** and connect

### Android

**Step 1: Import CA Certificate**

1. Copy `ca-cert.pem` to your Android device
2. Go to **Settings → Security → Encryption & credentials**
3. Tap **Install a certificate** → **CA certificate**
4. Select the file and confirm (you may need to rename to `.crt`)

**Step 2: Configure VPN**

Using **strongSwan** app (recommended):
1. Install **strongSwan VPN Client** from Google Play Store
2. Open app → **Add VPN Profile**
3. Fill in:
   - **Name**: CipherxHub VPN
   - **Server**: `<your-server-ip>`
   - **VPN Type**: IKEv2 EAP (Username/Password)
   - **Username**: Your VPN username
   - **Password**: Your VPN password
   - **CA certificate**: Select the imported certificate
4. Tap **Save** and connect

### Linux (Ubuntu/Debian)

**Option A: NetworkManager GUI**

1. Install required packages:
```bash
sudo apt-get update
sudo apt-get install -y network-manager-strongswan libstrongswan-extra-plugins
```

2. Import CA certificate:
```bash
sudo cp ca-cert.pem /usr/local/share/ca-certificates/
sudo update-ca-certificates
```

3. Configure VPN:
   - Open **Settings → Network → VPN**
   - Click **+** → **IPSec/IKEv2 (strongswan)**
   - Fill in:
     - **Name**: CipherxHub VPN
     - **Gateway**: `<your-server-ip>`
     - **Authentication**: Username
     - **Username**: Your VPN username
     - **Password**: Your VPN password
     - **Certificate**: Select the imported CA
     - **Method**: IKEv2
   - Click **Add** and toggle on

**Option B: Command Line (strongSwan)**

1. Install packages:
```bash
sudo apt-get install -y strongswan strongswan-pki
```

2. Copy CA certificate:
```bash
sudo cp ca-cert.pem /etc/ipsec.d/cacerts/
```

3. Configure `/etc/ipsec.conf`:
```
conn cipherxhub-vpn
    right=<your-server-ip>
    rightid=%any
    rightauth=eap-mschapv2
    eap_identity=<your-username>
    leftsourceip=%config
    leftdns=8.8.8.8,8.8.4.4
    auto=start
```

4. Add credentials to `/etc/ipsec.secrets`:
```
<your-username> : EAP "<your-password>"
```

5. Connect:
```bash
sudo ipsec start cipherxhub-vpn
# or
sudo ipsec up cipherxhub-vpn
```

**Option C: CLI with charon-nm (NetworkManager)**

```bash
# Start NetworkManager strongswan plugin
sudo systemctl start strongswan-nm

# Or use CLI to initiate connection
sudo ipsec start
sudo ipsec up cipherxhub-vpn
```

---

## 🔐 Security Notes

| Item | Value |
|---|---|
| Key size | 4096-bit RSA for CA and server |
| CA validity | 10 years (3650 days) |
| Server cert validity | 5 years (1825 days) |
| IKE ciphers | AES-256-SHA256-MODP2048 (preferred) |
| ESP ciphers | AES-256-SHA256 |
| Auth method | EAP-MSCHAPv2 |
| Client IP pool | 10.10.10.0/24 (configurable) |
| DNS | 8.8.8.8, 8.8.4.4 (Google) |
| Dead Peer Detection | 300s timeout, clear action |

### Hardening recommendations

- **Change the default VPN subnet** to something non-obvious
- **Use a strong password** (16+ chars, mixed case + symbols)
- **Rotate credentials** periodically with `sudo nano /etc/ipsec.secrets` + restart
- **Restrict SSH** to your IP only in your security group/firewall
- **Monitor logs**: `sudo journalctl -u strongswan-starter -f`
- For production, consider **certificate-based auth** instead of EAP

---

## 🛠 Troubleshooting

### VPN service not starting
```bash
sudo journalctl -u strongswan-starter -n 50 --no-pager
sudo ipsec statusall
```

### Client can't connect
```bash
# Check StrongSwan is running
sudo systemctl status strongswan-starter

# Check firewall allows UDP 500/4500
sudo ufw status verbose

# Check IP forwarding is enabled
cat /proc/sys/net/ipv4/ip_forward   # should be 1

# Live IKE negotiation logs
sudo ipsec stroke loglevel ike 3
sudo journalctl -u strongswan-starter -f
```

### Re-run the script
The script backs up `/etc/ipsec.conf` to `/etc/ipsec.conf.original.bak` before overwriting. You can safely re-run it to change credentials or IP.

### Add more VPN users
```bash
sudo nano /etc/ipsec.secrets
# Add: newuser : EAP "newpassword"
sudo systemctl restart strongswan-starter
```

### Reset firewall rules
```bash
sudo ufw disable && sudo ufw enable
```

---

## 📁 Repository Structure

```
cipherxhub-ikev2-vpn/
├── setup-vpn.sh        # Main automation script
├── README.md           # This file
├── manual-steps.md # Original 22-step manual process (reference)
└── LICENSE
```

---

## 🤝 Contributing

Pull requests welcome. For major changes, open an issue first.

1. Fork the repo
2. Create a feature branch: `git checkout -b feat/your-feature`
3. Commit: `git commit -m 'feat: add your feature'`
4. Push and open a PR

---

## 📄 License

MIT © [(CipherxHub)](https://github.com/cipherxhub)

---

## 👤 Author

[**CipherxHub**](https://github.com/cipherxhub)

> *"Security is a process, not a product."* — Bruce Schneier
