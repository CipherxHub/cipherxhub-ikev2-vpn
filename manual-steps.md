# Manual Setup Reference (22 Steps)

This document preserves the original manual process for reference and understanding.  
**The `setup-vpn.sh` script automates all of these.**

Replace `YOUR_SERVER_IP` with your server's public address, and `ens5` with the interface from step 17.

---

## Step-by-Step Manual Process

### 1. Update system packages
```bash
sudo apt update
```

### 2. Install StrongSwan and dependencies
```bash
sudo apt install -y strongswan strongswan-pki strongswan-starter \
  libstrongswan-standard-plugins libstrongswan-extra-plugins \
  libcharon-extra-plugins libcharon-extauth-plugins ufw
```

### 3. Create PKI directory structure
```bash
mkdir -p ~/pki/{cacerts,certs,private}
```

### 4. Secure the PKI directory
```bash
chmod 700 ~/pki
umask 077     # new files in this terminal are readable only by you
```

### 5. Generate CA private key
```bash
pki --gen --type rsa --size 4096 --outform pem > ~/pki/private/ca-key.pem
```

### 6. Self-sign the CA certificate
```bash
pki --self --ca --lifetime 3650 --in ~/pki/private/ca-key.pem \
    --type rsa --dn "CN=VPN root CA" --outform pem > ~/pki/cacerts/ca-cert.pem
```

### 7. Generate server private key
```bash
pki --gen --type rsa --size 4096 --outform pem > ~/pki/private/server-key.pem
```

### 8. Issue server certificate
```bash
pki --pub --in ~/pki/private/server-key.pem --type rsa \
    | pki --issue --lifetime 1825 \
        --cacert ~/pki/cacerts/ca-cert.pem \
        --cakey ~/pki/private/ca-key.pem \
        --dn "CN=YOUR_SERVER_IP" \
        --san @YOUR_SERVER_IP \
        --san YOUR_SERVER_IP \
        --flag serverAuth \
        --flag ikeIntermediate \
        --outform pem \
    > ~/pki/certs/server-cert.pem
```
The address is there twice because some clients look for it as a name and others as an IP address. For a hostname, one `--san vpn.example.com` is enough.

### 9. Copy certificates to IPSec directory
```bash
sudo install -m 644 ~/pki/cacerts/ca-cert.pem /etc/ipsec.d/cacerts/
sudo install -m 644 ~/pki/certs/server-cert.pem /etc/ipsec.d/certs/
sudo install -m 600 ~/pki/private/server-key.pem /etc/ipsec.d/private/
```
Leave `ca-key.pem` where it is. The VPN doesn't need it, and it is safest off the server.

### 10. Back up original ipsec.conf
```bash
sudo mv -n /etc/ipsec.conf{,.original}
```
`-n` keeps an earlier backup from being overwritten.

### 11. Write /etc/ipsec.conf
```bash
sudo nano /etc/ipsec.conf
```
Paste:
```
config setup
    charondebug="ike 1, knl 1, cfg 0"
    uniqueids=no

conn ikev2-vpn
    auto=add
    compress=no
    type=tunnel
    keyexchange=ikev2
    fragmentation=yes
    forceencaps=yes
    dpdaction=clear
    dpddelay=300s
    rekey=no

    left=%any
    leftid=YOUR_SERVER_IP
    leftcert=server-cert.pem
    leftsendcert=always
    leftsubnet=0.0.0.0/0

    right=%any
    rightid=%any
    rightauth=eap-mschapv2
    rightsourceip=10.10.10.0/24
    rightdns=8.8.8.8,8.8.4.4
    rightsendcert=never
    eap_identity=%identity

    ike=aes256gcm16-prfsha384-ecp384,aes256-sha256-modp2048,aes256-sha256-ecp256,aes256-sha256-modp4096,aes128-sha256-modp2048,aes256-sha1-modp1024,aes128-sha1-modp1024
    esp=aes256gcm16,aes256-sha256,aes256-sha1,aes128-sha256,aes128-sha1
```
The `sha1` and `modp1024` entries are for Windows, which offers nothing better unless it is configured to. To refuse them, remove them **and** put `!` at the end of both lines. Without the `!`, strongSwan adds its own default list to yours.

### 12. Write /etc/ipsec.secrets
```bash
sudo nano /etc/ipsec.secrets
```
Paste:
```
: RSA "server-key.pem"
yourusername : EAP "yourpassword"
```
The password can't contain `"`. Then make sure only root can read the file:
```bash
sudo chmod 600 /etc/ipsec.secrets
```
After later changes to this file, `sudo ipsec rereadsecrets` loads them without a restart.

### 13. Restart StrongSwan
```bash
sudo systemctl restart strongswan-starter
```

### 14. Allow SSH through UFW
```bash
sudo ufw allow OpenSSH
```
This opens port 22. If your SSH uses another port, run `sudo ufw allow PORT/tcp` instead, or step 15 locks you out.

### 15. Enable UFW
```bash
sudo ufw enable
```

### 16. Allow IKEv2 ports
```bash
sudo ufw allow 500,4500/udp
```

### 17. Find the default network interface
```bash
ip route show default
# Note the interface name (e.g., ens5, eth0)
```

### 18. Edit UFW before.rules — add NAT/mangle rules
```bash
sudo nano /etc/ufw/before.rules
```

Add **before** `*filter`:
```
*nat
:POSTROUTING ACCEPT [0:0]
-A POSTROUTING -s 10.10.10.0/24 -o ens5 -m policy --pol ipsec --dir out -j ACCEPT
-A POSTROUTING -s 10.10.10.0/24 -o ens5 -j MASQUERADE
COMMIT

*mangle
:FORWARD ACCEPT [0:0]
-A FORWARD --match policy --pol ipsec --dir in -s 10.10.10.0/24 -o ens5 -p tcp -m tcp --tcp-flags SYN,RST SYN -m tcpmss --mss 1361:1536 -j TCPMSS --set-mss 1360
COMMIT
```

Add **inside** `*filter` (before its COMMIT):
```
-A ufw-before-forward --match policy --pol ipsec --dir in --proto esp -s 10.10.10.0/24 -j ACCEPT
-A ufw-before-forward --match policy --pol ipsec --dir out --proto esp -d 10.10.10.0/24 -j ACCEPT
```

### 19. Edit UFW sysctl.conf — enable IP forwarding
```bash
sudo nano /etc/ufw/sysctl.conf
```
Add at the end:
```
net/ipv4/ip_forward=1
net/ipv4/conf/all/accept_redirects=0
net/ipv4/conf/all/send_redirects=0
net/ipv4/ip_no_pmtu_disc=1
```

### 20. Reload UFW to apply all rules
```bash
sudo ufw disable
sudo ufw enable
```
UFW adds the `*nat` and `*mangle` rules again on every reload, until the next restart of the server. The extra copies do no harm, but after changing the subnet or interface, restart so the old ones are gone. The script avoids this by keeping its rules in chains of their own.

### 21. Print CA certificate for client distribution
```bash
cat /etc/ipsec.d/cacerts/ca-cert.pem
```

### 22. Import certificate on Windows client
```powershell
Import-Certificate -CertStoreLocation cert:\LocalMachine\Root\ -FilePath ca-cert.pem
```

---

All 22 steps above are fully automated by `setup-vpn.sh`.

