#!/bin/bash
# ============================================================
#  CipherxHub IKEv2 VPN Auto-Setup Script (Multi‑User)
#  Author : Himalaya Yadav (CipherxHub)
#  GitHub : github.com/cipherxhub
#  License: MIT
#
#  Automates all 22 manual steps, now with support for multiple
#  VPN users (EAP‑MSCHAPv2) at installation time.
# ============================================================

set -euo pipefail

# ── Colors ────────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
DIM='\033[2m'
RESET='\033[0m'

# ── Banner ─────────────────────────────────────────────────────
banner() {
cat <<'EOF'

   ██████╗██╗██████╗ ██╗  ██╗███████╗██████╗ ██╗  ██╗██╗  ██╗██╗   ██╗██████╗ 
  ██╔════╝██║██╔══██╗██║  ██║██╔════╝██╔══██╗╚██╗██╔╝██║  ██║██║   ██║██╔══██╗
  ██║     ██║██████╔╝███████║█████╗  ██████╔╝ ╚███╔╝ ███████║██║   ██║██████╔╝
  ██║     ██║██╔═══╝ ██╔══██║██╔══╝  ██╔══██╗ ██╔██╗ ██╔══██║██║   ██║██╔══██╗
  ╚██████╗██║██║     ██║  ██║███████╗██║  ██║██╔╝ ██╗██║  ██║╚██████╔╝██████╔╝
   ╚═════╝╚═╝╚═╝     ╚═╝  ╚═╝╚══════╝╚═╝  ╚═╝╚═╝  ╚═╝╚═╝  ╚═╝ ╚═════╝ ╚═════╝ 

                    IKEv2 VPN — One-Command Setup
                         github.com/cipherxhub

EOF
echo ""
}

# ── Helpers ────────────────────────────────────────────────────
info()    { echo -e "${CYAN}[INFO]${RESET}  $*"; }
success() { echo -e "${GREEN}[OK]${RESET}    $*"; }
warn()    { echo -e "${YELLOW}[WARN]${RESET}  $*"; }
error()   { echo -e "${RED}[ERROR]${RESET} $*"; exit 1; }
step()    { echo -e "\n${BOLD}━━━ $* ${RESET}${DIM}────────────────────────────${RESET}"; }

# ── Root check ─────────────────────────────────────────────────
[[ "$EUID" -ne 0 ]] && error "Please run as root: sudo bash setup-vpn.sh"

banner

# ══════════════════════════════════════════════════════════════
# STEP 1 — Gather configuration
# ══════════════════════════════════════════════════════════════
step "Step 1 — Configuration"

# Auto-detect public IP
DETECTED_IP=$(curl -s --max-time 5 https://api.ipify.org \
           || curl -s --max-time 5 https://checkip.amazonaws.com \
           || echo "")

if [[ -n "$DETECTED_IP" ]]; then
    info "Detected public IP: ${BOLD}$DETECTED_IP${RESET}"
    read -rp "$(echo -e "  Use this IP? [Y/n]: ")" USE_DETECTED
    if [[ "$USE_DETECTED" =~ ^[Nn]$ ]]; then
        read -rp "  Enter server public IP or hostname: " SERVER_IP
    else
        SERVER_IP="$DETECTED_IP"
    fi
else
    read -rp "  Enter server public IP or hostname: " SERVER_IP
fi

[[ -z "$SERVER_IP" ]] && error "Server IP cannot be empty."

# --- Multiple users input ---
echo ""
read -rp "  How many VPN users do you want to create? [1-10]: " USER_COUNT
USER_COUNT=${USER_COUNT:-1}
if ! [[ "$USER_COUNT" =~ ^[0-9]+$ ]] || [ "$USER_COUNT" -lt 1 ] || [ "$USER_COUNT" -gt 10 ]; then
    error "Invalid number of users. Please enter a number between 1 and 10."
fi

declare -a USERNAMES
declare -a PASSWORDS

for (( i=1; i<=USER_COUNT; i++ )); do
    echo ""
    read -rp "  Enter username for user #$i: " VPN_USER
    [[ -z "$VPN_USER" ]] && error "Username cannot be empty."
    while true; do
        read -rsp "  Enter password for $VPN_USER: " VPN_PASS
        echo ""
        read -rsp "  Confirm password: " VPN_PASS2
        echo ""
        [[ "$VPN_PASS" == "$VPN_PASS2" ]] && break
        warn "Passwords do not match. Try again."
    done
    [[ ${#VPN_PASS} -lt 8 ]] && warn "Password for $VPN_USER is short (< 8 chars). Consider using a stronger password."
    USERNAMES+=("$VPN_USER")
    PASSWORDS+=("$VPN_PASS")
done

# Optional: custom VPN subnet
VPN_SUBNET="10.10.10.0/24"
read -rp "  VPN client subnet [default: $VPN_SUBNET]: " CUSTOM_SUBNET
[[ -n "$CUSTOM_SUBNET" ]] && VPN_SUBNET="$CUSTOM_SUBNET"

# Step 17 — detect default network interface
DEFAULT_NIC=$(ip route show default | awk '/default/ {print $5}' | head -1)
[[ -z "$DEFAULT_NIC" ]] && error "Could not detect default network interface."
info "Detected network interface: ${BOLD}$DEFAULT_NIC${RESET}"

echo ""
info "Configuration summary:"
echo -e "  ${DIM}Server IP   :${RESET} $SERVER_IP"
echo -e "  ${DIM}Users       :${RESET} ${#USERNAMES[@]}"
for (( i=0; i<${#USERNAMES[@]}; i++ )); do
    echo -e "    ${DIM}${USERNAMES[$i]}${RESET} (password set)"
done
echo -e "  ${DIM}VPN Subnet  :${RESET} $VPN_SUBNET"
echo -e "  ${DIM}Interface   :${RESET} $DEFAULT_NIC"
echo ""
read -rp "Proceed with installation? [Y/n]: " CONFIRM
[[ "$CONFIRM" =~ ^[Nn]$ ]] && { info "Aborted."; exit 0; }

# ══════════════════════════════════════════════════════════════
# STEP 1 (manual) — Update system packages
# ══════════════════════════════════════════════════════════════
step "Step 1 — Updating system packages"
apt-get update -qq
success "Package lists updated."

# ══════════════════════════════════════════════════════════════
# STEP 2 — Install StrongSwan and dependencies
# ══════════════════════════════════════════════════════════════
step "Step 2 — Installing StrongSwan & dependencies"
apt-get install -y -qq \
    strongswan \
    strongswan-pki \
    strongswan-starter \
    libcharon-extra-plugins \
    libcharon-extauth-plugins \
    libstrongswan-extra-plugins \
    libtss2-tcti-tabrmd0 \
    qrencode \
    curl \
    ufw 2>/dev/null || \
apt-get install -y -qq \
    strongswan \
    strongswan-pki \
    strongswan-starter \
    libcharon-extra-plugins \
    libcharon-extauth-plugins \
    libstrongswan-extra-plugins \
    qrencode \
    curl \
    ufw
success "Packages installed."

# ══════════════════════════════════════════════════════════════
# STEPS 3–4 — Create and secure PKI directory
# ══════════════════════════════════════════════════════════════
step "Steps 3–4 — Creating PKI directory structure"
PKI_DIR="$HOME/pki"
mkdir -p "$PKI_DIR"/{cacerts,certs,private}
chmod 700 "$PKI_DIR"
success "PKI directory created and secured at $PKI_DIR"

# ══════════════════════════════════════════════════════════════
# STEP 5 — Generate CA private key (4096-bit RSA)
# ══════════════════════════════════════════════════════════════
step "Step 5 — Generating CA private key (4096-bit RSA)"
pki --gen --type rsa --size 4096 --outform pem > "$PKI_DIR/private/ca-key.pem"
success "CA private key generated."

# ══════════════════════════════════════════════════════════════
# STEP 6 — Self-sign CA certificate (10 years)
# ══════════════════════════════════════════════════════════════
step "Step 6 — Self-signing CA certificate (10 years)"
pki --self --ca --lifetime 3650 \
    --in "$PKI_DIR/private/ca-key.pem" \
    --type rsa \
    --dn "CN=VPN root CA" \
    --outform pem > "$PKI_DIR/cacerts/ca-cert.pem"
success "CA certificate self-signed."

# ══════════════════════════════════════════════════════════════
# STEP 7 — Generate server private key (4096-bit RSA)
# ══════════════════════════════════════════════════════════════
step "Step 7 — Generating server private key (4096-bit RSA)"
pki --gen --type rsa --size 4096 --outform pem > "$PKI_DIR/private/server-key.pem"
success "Server private key generated."

# ══════════════════════════════════════════════════════════════
# STEP 8 — Issue server certificate (5 years)
# ══════════════════════════════════════════════════════════════
step "Step 8 — Issuing server certificate (5 years)"
pki --pub --in "$PKI_DIR/private/server-key.pem" --type rsa \
    | pki --issue --lifetime 1825 \
        --cacert "$PKI_DIR/cacerts/ca-cert.pem" \
        --cakey  "$PKI_DIR/private/ca-key.pem" \
        --dn "CN=$SERVER_IP" \
        --san "@$SERVER_IP" \
        --san "$SERVER_IP" \
        --flag serverAuth \
        --flag ikeIntermediate \
        --outform pem \
    > "$PKI_DIR/certs/server-cert.pem"
success "Server certificate issued."

# ══════════════════════════════════════════════════════════════
# STEP 9 — Copy certificates to /etc/ipsec.d/
# ══════════════════════════════════════════════════════════════
step "Step 9 — Installing certificates into /etc/ipsec.d/"
mkdir -p /etc/ipsec.d/{cacerts,certs,private}
cp -r "$PKI_DIR"/* /etc/ipsec.d/
success "Certificates installed."

# ══════════════════════════════════════════════════════════════
# STEP 10 — Back up original ipsec.conf
# ══════════════════════════════════════════════════════════════
step "Step 10 — Backing up original ipsec.conf"
if [[ -f /etc/ipsec.conf ]]; then
    mv /etc/ipsec.conf /etc/ipsec.conf.original
    success "Original config backed up to /etc/ipsec.conf.original"
else
    info "No existing /etc/ipsec.conf found — skipping backup."
fi

# ══════════════════════════════════════════════════════════════
# STEP 11 — Write /etc/ipsec.conf
# ══════════════════════════════════════════════════════════════
step "Step 11 — Writing /etc/ipsec.conf"
cat > /etc/ipsec.conf <<EOF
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
    leftid=${SERVER_IP}
    leftcert=server-cert.pem
    leftsendcert=always
    leftsubnet=0.0.0.0/0

    right=%any
    rightid=%any
    rightauth=eap-mschapv2
    rightsourceip=${VPN_SUBNET}
    rightdns=8.8.8.8,8.8.4.4
    rightsendcert=never
    eap_identity=%identity

    ike=aes256-sha256-modp2048,aes256-sha256-modp4096,aes128-sha256-modp2048,aes256-sha1-modp1024,aes128-sha1-modp1024
    esp=aes256-sha256,aes256-sha1,aes128-sha256,aes128-sha1
EOF

# Validate config — warn only, do not abort
if ipsec checkconf 2>/dev/null; then
    success "ipsec.conf written and syntax verified."
else
    warn "ipsec checkconf reported an issue (may be a false positive). Continuing..."
fi

# ══════════════════════════════════════════════════════════════
# STEP 12 — Write /etc/ipsec.secrets (all users)
# ══════════════════════════════════════════════════════════════
step "Step 12 — Writing /etc/ipsec.secrets"

# Start with the RSA key line
SECRETS_CONTENT=": RSA \"server-key.pem\"\n"

# Append each user
for (( i=0; i<${#USERNAMES[@]}; i++ )); do
    SECRETS_CONTENT+="${USERNAMES[$i]} : EAP \"${PASSWORDS[$i]}\"\n"
done

echo -e "$SECRETS_CONTENT" > /etc/ipsec.secrets
chmod 600 /etc/ipsec.secrets
success "Secrets file written with ${#USERNAMES[@]} user(s) (permissions: 600)."

# ══════════════════════════════════════════════════════════════
# STEPS 14–16 — Configure UFW (SSH + IKEv2 ports)
# ══════════════════════════════════════════════════════════════
step "Steps 14–16 — Configuring UFW firewall rules"

ufw --force disable   # disable first so we can safely edit before.rules

ufw allow OpenSSH
ufw allow 500/udp
ufw allow 4500/udp
success "UFW rules added (OpenSSH, 500/udp, 4500/udp)."

# ══════════════════════════════════════════════════════════════
# STEP 18 — Edit UFW before.rules (NAT + mangle + forward)
# ══════════════════════════════════════════════════════════════
step "Step 18 — Patching /etc/ufw/before.rules"

BEFORE_RULES="/etc/ufw/before.rules"

# NAT + mangle block (insert BEFORE *filter)
if ! grep -q "CipherxHub VPN NAT" "$BEFORE_RULES" 2>/dev/null; then
    NAT_TMP=$(mktemp)
    cat > "$NAT_TMP" <<UFW_NAT
# CipherxHub VPN NAT Rules — auto-generated
*nat
:POSTROUTING ACCEPT [0:0]
-A POSTROUTING -s ${VPN_SUBNET} -o ${DEFAULT_NIC} -m policy --dir out --pol ipsec -j ACCEPT
-A POSTROUTING -s ${VPN_SUBNET} -o ${DEFAULT_NIC} -j MASQUERADE
COMMIT

*mangle
:FORWARD ACCEPT [0:0]
-A FORWARD -m policy --dir in --pol ipsec -s ${VPN_SUBNET} -o ${DEFAULT_NIC} -p tcp -m tcp --tcp-flags SYN,RST SYN -m tcpmss --mss 1361:1536 -j TCPMSS --set-mss 1360
COMMIT

UFW_NAT
    awk -v natfile="$NAT_TMP" \
        '/^\*filter/ { while ((getline line < natfile) > 0) print line; close(natfile) } { print }' \
        "$BEFORE_RULES" > "${BEFORE_RULES}.tmp" \
        && mv "${BEFORE_RULES}.tmp" "$BEFORE_RULES" \
        || { rm -f "${BEFORE_RULES}.tmp"; error "Failed to patch before.rules (NAT block)."; }
    rm -f "$NAT_TMP"
    success "NAT and mangle rules inserted."
else
    info "NAT rules already present — skipping."
fi

# Forward rules (insert inside *filter, before COMMIT)
if ! grep -q "CipherxHub VPN forward rules" "$BEFORE_RULES" 2>/dev/null; then
    LINE=$(grep -n "^COMMIT" "$BEFORE_RULES" | tail -1 | cut -d: -f1)
    if [[ -n "$LINE" ]]; then
        FWD_TMP=$(mktemp)
        cat > "$FWD_TMP" <<FWDRULES
# CipherxHub VPN forward rules
-A ufw-before-forward -m policy --dir in  --pol ipsec --proto esp -s ${VPN_SUBNET} -j ACCEPT
-A ufw-before-forward -m policy --dir out --pol ipsec --proto esp -d ${VPN_SUBNET} -j ACCEPT
FWDRULES
        awk -v ins_line="$LINE" -v fwdfile="$FWD_TMP" \
            'NR==ins_line { while ((getline line < fwdfile) > 0) print line; close(fwdfile) } { print }' \
            "$BEFORE_RULES" > "${BEFORE_RULES}.tmp" \
            && mv "${BEFORE_RULES}.tmp" "$BEFORE_RULES" \
            || { rm -f "${BEFORE_RULES}.tmp"; error "Failed to patch before.rules (forward rules)."; }
        rm -f "$FWD_TMP"
        success "IPsec forward rules inserted into *filter block."
    else
        warn "Could not locate COMMIT line in before.rules — forward rules NOT added. Add manually."
    fi
else
    info "Forward rules already present — skipping."
fi

# ══════════════════════════════════════════════════════════════
# STEP 19 — Edit /etc/ufw/sysctl.conf (IP forwarding)
# ══════════════════════════════════════════════════════════════
step "Step 19 — Enabling IP forwarding in /etc/ufw/sysctl.conf"

SYSCTL_UFW="/etc/ufw/sysctl.conf"
grep -qxF "net/ipv4/ip_forward=1"                  "$SYSCTL_UFW" || echo "net/ipv4/ip_forward=1"                  >> "$SYSCTL_UFW"
grep -qxF "net/ipv4/conf/all/accept_redirects=0"   "$SYSCTL_UFW" || echo "net/ipv4/conf/all/accept_redirects=0"   >> "$SYSCTL_UFW"
grep -qxF "net/ipv4/conf/all/send_redirects=0"     "$SYSCTL_UFW" || echo "net/ipv4/conf/all/send_redirects=0"     >> "$SYSCTL_UFW"
grep -qxF "net/ipv4/ip_no_pmtu_disc=1"             "$SYSCTL_UFW" || echo "net/ipv4/ip_no_pmtu_disc=1"             >> "$SYSCTL_UFW"

sysctl -w net.ipv4.ip_forward=1          > /dev/null
sysctl -w net.ipv4.conf.all.accept_redirects=0 > /dev/null
sysctl -w net.ipv4.conf.all.send_redirects=0   > /dev/null
success "Kernel IP forwarding enabled."

# ══════════════════════════════════════════════════════════════
# STEP 20 — Reload UFW to apply all rules
# ══════════════════════════════════════════════════════════════
step "Step 20 — Enabling UFW"
ufw --force enable
success "UFW enabled with all rules applied."

# ══════════════════════════════════════════════════════════════
# STEP 13 — Start/restart StrongSwan
# ══════════════════════════════════════════════════════════════
step "Step 13 — Starting StrongSwan VPN service"

systemctl stop strongswan       2>/dev/null || true
systemctl disable strongswan    2>/dev/null || true

systemctl enable  strongswan-starter
systemctl restart strongswan-starter
sleep 2

if systemctl is-active --quiet strongswan-starter; then
    success "StrongSwan is running."
else
    error "StrongSwan failed to start. Check: journalctl -u strongswan-starter"
fi

# ══════════════════════════════════════════════════════════════
# STEP 21 — Export CA certificate (no QR)
# ══════════════════════════════════════════════════════════════
step "Step 21 — Exporting CA certificate"

CA_CERT_PATH="/etc/ipsec.d/cacerts/ca-cert.pem"
OUTPUT_DIR="/root/vpn-export"
mkdir -p "$OUTPUT_DIR"
cp "$CA_CERT_PATH" "$OUTPUT_DIR/ca-cert.pem"
success "CA certificate copied to $OUTPUT_DIR/ca-cert.pem"

# Save connection info file (includes all usernames)
cat > "$OUTPUT_DIR/vpn-info.txt" <<INFO
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  CipherxHub IKEv2 VPN — Connection Info
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
  Server   : ${SERVER_IP}
  Type     : IKEv2 / EAP-MSCHAPv2
  Subnet   : ${VPN_SUBNET}
  DNS      : 8.8.8.8, 8.8.4.4

  VPN Users (${#USERNAMES[@]}):
INFO
for (( i=0; i<${#USERNAMES[@]}; i++ )); do
    echo "    - ${USERNAMES[$i]} (password set)" >> "$OUTPUT_DIR/vpn-info.txt"
done

cat >> "$OUTPUT_DIR/vpn-info.txt" <<INFO

  CA Cert  : ${OUTPUT_DIR}/ca-cert.pem

  Windows PowerShell (Admin):
  Import-Certificate -FilePath ca-cert.pem -CertStoreLocation cert:\LocalMachine\Root\

  macOS / iOS:
  AirDrop ca-cert.pem → Settings → Profile → Install

  Android:
  Copy ca-cert.pem → Settings → Security → Install certificate
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
INFO

# ══════════════════════════════════════════════════════════════
# STEP 22 — Final summary
# ══════════════════════════════════════════════════════════════
echo ""
echo -e "${GREEN}${BOLD}╔══════════════════════════════════════════════════╗${RESET}"
echo -e "${GREEN}${BOLD}║        VPN Setup Complete! ✓                     ║${RESET}"
echo -e "${GREEN}${BOLD}╚══════════════════════════════════════════════════╝${RESET}"
echo ""
echo -e "  ${BOLD}Server IP  :${RESET} $SERVER_IP"
echo -e "  ${BOLD}VPN Users  :${RESET} ${#USERNAMES[@]}"
for (( i=0; i<${#USERNAMES[@]}; i++ )); do
    echo -e "    ${DIM}${USERNAMES[$i]}${RESET} (password set)"
done
echo -e "  ${BOLD}VPN Subnet :${RESET} $VPN_SUBNET"
echo -e "  ${BOLD}Interface  :${RESET} $DEFAULT_NIC"
echo ""
echo -e "  ${BOLD}Exported files → $OUTPUT_DIR/${RESET}"
echo -e "  ${DIM}ca-cert.pem    — Import on client devices${RESET}"
echo -e "  ${DIM}vpn-info.txt   — Complete connection details${RESET}"
echo ""
echo -e "  ${CYAN}CA Certificate (copy to clients):${RESET}"
echo -e "  ${DIM}---${RESET}"
cat "$CA_CERT_PATH"
echo -e "  ${DIM}---${RESET}"
echo ""
echo -e "  ${BOLD}Step 22 — Windows import command (Admin PowerShell):${RESET}"
echo -e "  ${DIM}Import-Certificate -FilePath ca-cert.pem -CertStoreLocation cert:\\LocalMachine\\Root\\${RESET}"
echo ""
echo -e "  ${DIM}Service : sudo systemctl status strongswan-starter${RESET}"
echo -e "  ${DIM}Logs    : sudo journalctl -u strongswan-starter -f${RESET}"
echo -e "  ${DIM}Reload  : sudo ipsec reload${RESET}"
echo ""
echo -e "  ${DIM}github.com/cipherxhub | CipherxHub IKEv2 VPN${RESET}"
echo ""