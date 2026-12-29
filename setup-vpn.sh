#!/bin/bash
# ============================================================
#  CipherxHub IKEv2 VPN Auto-Setup Script (Multi‑User)
#  Author : Himalaya Yadav (CipherxHub)
#  GitHub : github.com/cipherxhub
#  License: MIT
#
#  Sets up a strongSwan IKEv2 server for username/password
#  (EAP‑MSCHAPv2) clients, and manages it afterwards.
#  Run "bash setup-vpn.sh --help" for every command.
#
#  Sourcing this file only defines functions; nothing runs.
# ============================================================

VERSION="2.0.0"

# ── Constants ──────────────────────────────────────────────────
CONN_NAME="ikev2-vpn"
PROFILE_NAME="CipherxHub VPN"
CA_DAYS=3650
CERT_DAYS=1825
RENEW_BEFORE_DAYS=30
DEFAULT_SUBNET="10.10.10.0/24"
DEFAULT_DNS="8.8.8.8,8.8.4.4"
# Handed to clients by --block-ipv6 so their IPv6 enters the tunnel. Never routed.
SINK_POOL6="fd63:6970:6865:7278::/112"

# Windows offers only modp1024 and SHA-1 (ESP) unless told otherwise, so the
# compatible lists end with those. The daemon also appends its own defaults
# to any list without a trailing "!".
IKE_COMPAT="aes256gcm16-prfsha384-ecp384,aes256-sha256-modp2048,aes256-sha256-ecp256,aes256-sha256-modp4096,aes128-sha256-modp2048,aes256-sha1-modp1024,aes128-sha1-modp1024"
ESP_COMPAT="aes256gcm16,aes256-sha256,aes256-sha1,aes128-sha256,aes128-sha1"
IKE_MODERN="aes256gcm16-prfsha384-ecp384,aes256-sha256-modp2048,aes256-sha256-ecp256,aes256-sha256-modp4096,aes128-sha256-modp2048!"
ESP_MODERN="aes256gcm16,aes256-sha256,aes128-sha256!"
# What version 1 of this script wrote.
IKE_V1="aes256-sha256-modp2048,aes256-sha256-modp4096,aes128-sha256-modp2048,aes256-sha1-modp1024,aes128-sha1-modp1024"
ESP_V1="aes256-sha256,aes256-sha1,aes128-sha256,aes128-sha1"

BLOCK_BEGIN="# BEGIN cipherxhub-vpn"
BLOCK_END="# END cipherxhub-vpn"
NAT_CHAIN="cipherxvpn-nat"
MSS_CHAIN="cipherxvpn-mss"

PACKAGES=(strongswan strongswan-pki strongswan-starter
    libstrongswan-standard-plugins libstrongswan-extra-plugins
    libcharon-extra-plugins libcharon-extauth-plugins
    openssl iptables curl ufw)

SYSCTL_SETTINGS=(
    net/ipv4/ip_forward=1
    net/ipv4/conf/all/accept_redirects=0
    net/ipv4/conf/all/send_redirects=0
    net/ipv4/ip_no_pmtu_disc=1
)

# ── Options (set by parse_args) ────────────────────────────────
reset_options() {
    COMMAND="" ACTION="" TARGET=""
    OPT_SERVER="" OPT_SUBNET="" OPT_DNS="" OPT_NIC="" OPT_CRYPTO=""
    OPT_USERS_FILE="" OPT_CA_KEY="" OPT_BLOCK_IPV6=""
    OPT_SSH_PORTS=() OPT_USERS=()
    ASSUME_YES=0 DRY_RUN=0 NEW_CA=0 REPLACE_CONFIG=0
    PASSWORD_STDIN=0 GENERATE=0 REMOVE_PACKAGES=0
}

# ── Paths ──────────────────────────────────────────────────────
# The prefix is only used by the tests, to work in a temporary directory.
init_paths() {
    local prefix="${1:-}"
    IPSEC_CONF="$prefix/etc/ipsec.conf"
    IPSEC_SECRETS="$prefix/etc/ipsec.secrets"
    IPSEC_D="$prefix/etc/ipsec.d"
    ACTIVE_CA="$IPSEC_D/cacerts/ca-cert.pem"
    ACTIVE_CERT="$IPSEC_D/certs/server-cert.pem"
    ACTIVE_KEY="$IPSEC_D/private/server-key.pem"
    BEFORE_RULES="$prefix/etc/ufw/before.rules"
    SYSCTL_UFW="$prefix/etc/ufw/sysctl.conf"
    STATE_FILE="$prefix/etc/cipherxhub-vpn.state"
    BACKUP_ROOT="$prefix/var/backups/cipherxhub-vpn"
    EXPORT_DIR="$prefix/root/vpn-export"
    DEFAULT_PKI="$prefix/root/pki"
    LOCK_FILE="$prefix/run/cipherxhub-vpn.lock"
    IPV6_PROC="$prefix/proc/net/if_inet6"
    TRACKED_FILES=("$IPSEC_CONF" "$IPSEC_SECRETS" "$BEFORE_RULES" "$SYSCTL_UFW"
        "$ACTIVE_CA" "$ACTIVE_CERT" "$ACTIVE_KEY" "$STATE_FILE")
}

# ── Output helpers ─────────────────────────────────────────────
# Values are printed with %s, never through "echo -e", so a backslash in a
# name can't change the output.
set_colors() {
    RED="" GREEN="" YELLOW="" CYAN="" BOLD="" DIM="" RESET=""
    if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
        RED=$'\033[0;31m' GREEN=$'\033[0;32m' YELLOW=$'\033[1;33m'
        CYAN=$'\033[0;36m' BOLD=$'\033[1m' DIM=$'\033[2m' RESET=$'\033[0m'
    fi
}
info()    { printf '%s[INFO]%s  %s\n' "$CYAN" "$RESET" "$*"; }
success() { printf '%s[OK]%s    %s\n' "$GREEN" "$RESET" "$*"; }
warn()    { printf '%s[WARN]%s  %s\n' "$YELLOW" "$RESET" "$*" >&2; }
die()     { printf '%s[ERROR]%s %s\n' "$RED" "$RESET" "$*" >&2; exit 1; }
step()    { printf '\n%s━━━ %s %s%s────────────────────────────%s\n' "$BOLD" "$*" "$RESET" "$DIM" "$RESET"; }
field()   { printf '  %s%-12s:%s %s\n' "$DIM" "$1" "$RESET" "$2"; }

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
}

usage() {
    cat <<'EOF'
Usage: sudo bash setup-vpn.sh [COMMAND] [OPTIONS]

Commands
  install               Set up the server (the default). Safe to run again:
                        it keeps the certificate authority and the users.
  user list             List the VPN users
  user add NAME         Add a user
  user passwd NAME      Change a user's password
  user remove NAME      Remove a user and end their session
  status                Check the service, firewall and certificates
  renew-cert            Issue a new server certificate from the same authority
  export                Write the client files to /root/vpn-export again
  uninstall             Undo the setup and restore the earlier settings

Install options
  --server ADDRESS      Public IP address or hostname of this server
  --user NAME           Add a user with a generated password (repeatable)
  --users-file FILE     Add users from a file with one name:password per line
  --subnet CIDR         Addresses for VPN clients (default 10.10.10.0/24)
  --dns LIST            DNS servers for clients (default 8.8.8.8,8.8.4.4)
  --interface NAME      Network interface that reaches the internet
  --ssh-port PORT       SSH port to keep open, on top of the detected ones
                        (repeatable)
  --modern-crypto       Refuse SHA-1 and 1024-bit key exchange
  --compatible-crypto   Allow them for old devices (default)
  --block-ipv6          Pull client IPv6 into the tunnel and drop it there
  --allow-ipv6          Leave client IPv6 alone (default)
  --new-ca              Start a new certificate authority. Every device then
                        needs the new certificate
  --replace-config      With --yes, replace an ipsec.conf that has other
                        connections in it (a backup is kept)

Other options
  --password-stdin      user add/passwd: read the password from standard input
  --generate            user add/passwd: generate a password and print it
  --ca-key FILE         install/renew-cert: use a CA key kept elsewhere
  --remove-packages     uninstall: also remove the packages install added
  -y, --yes             Ask nothing; use the options, existing settings
                        and defaults
  -n, --dry-run         Show what would change and change nothing
  -h, --help            Show this help
  -V, --version         Show the version
EOF
}

# ── Input ──────────────────────────────────────────────────────
ask() { # ask VARIABLE PROMPT
    local _answer
    read -rp "  $2" _answer || die "No answer available. Use --yes with options to run without questions."
    printf -v "$1" '%s' "$_answer"
}

confirm() { # confirm QUESTION [Y|N]
    local reply default="${2:-Y}" hint="[Y/n]"
    (( ASSUME_YES || DRY_RUN )) && return 0
    [[ "$default" == N ]] && hint="[y/N]"
    ask reply "$1 $hint: "
    [[ "${reply:-$default}" =~ ^[Yy] ]]
}

generate_password() {
    local raw
    raw=$(head -c 256 /dev/urandom | base64 | tr -dc 'A-HJ-NP-Za-km-z2-9')
    printf '%s\n' "${raw:0:20}"
}

# ── Validation ─────────────────────────────────────────────────
valid_ipv4() {
    local part
    [[ "$1" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
    for part in "${BASH_REMATCH[@]:1}"; do
        [[ "$part" == 0 || "$part" != 0* ]] && (( part <= 255 )) || return 1
    done
}

valid_ipv6() {
    local ip="$1" rest group count=0 compressed=0
    [[ "$ip" =~ ^[0-9A-Fa-f:]+$ && "$ip" == *:*:* && "$ip" != *:::* ]] || return 1
    if [[ "$ip" == *::* ]]; then
        compressed=1
        rest="${ip#*::}"
        [[ "$rest" != *::* ]] || return 1
    fi
    [[ "$ip" != :[!:]* && "$ip" != *[!:]: ]] || return 1
    local IFS=:
    for group in $ip; do
        [[ -z "$group" ]] && continue
        (( ${#group} <= 4 )) || return 1
        count=$(( count + 1 ))
    done
    (( compressed ? count <= 7 : count == 8 ))
}

valid_hostname() {
    local label='[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?'
    (( ${#1} <= 253 )) || return 1
    [[ "$1" =~ ^$label(\.$label)*$ ]] || return 1
    [[ ! "$1" =~ ^[0-9.]+$ ]]      # 999.1.1.1 is a mistyped address, not a name
}

valid_server()    { valid_ipv4 "$1" || valid_ipv6 "$1" || valid_hostname "$1"; }
valid_interface() { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]{0,14}$ ]]; }
valid_port()      { [[ "$1" =~ ^[1-9][0-9]{0,4}$ ]] && (( $1 <= 65535 )); }
valid_username()  { [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._@-]{0,63}$ ]]; }

valid_dns() {
    local server IFS=,
    [[ -n "$1" && "$1" != *, && "$1" != ,* && "$1" != *,,* && "$1" != *[[:space:]]* ]] || return 1
    for server in $1; do
        valid_ipv4 "$server" || valid_ipv6 "$server" || return 1
    done
}

# EAP-MSCHAPv2 in strongSwan only handles ASCII reliably.
password_problem() {
    local LC_ALL=C not_ascii='[^ -~]'
    if [[ -z "$1" ]]; then
        echo "Password cannot be empty."
    elif [[ "$1" =~ $not_ascii ]]; then
        echo "Password may only contain letters, digits, spaces and ASCII symbols."
    fi
}

ip_to_int() {
    local a b c d
    IFS=. read -r a b c d <<< "$1"
    echo $(( (a << 24) + (b << 16) + (c << 8) + d ))
}

# Prints the network address form (10.10.10.7/24 -> 10.10.10.0/24).
normalize_subnet() {
    local ip="${1%/*}" bits="${1##*/}" net
    [[ "$1" == */* ]] && valid_ipv4 "$ip" && [[ "$bits" =~ ^[1-9][0-9]?$ ]] || return 1
    (( bits >= 8 && bits <= 30 )) || return 1
    net=$(( $(ip_to_int "$ip") & (0xFFFFFFFF << (32 - bits)) & 0xFFFFFFFF ))
    echo "$(( net >> 24 & 255 )).$(( net >> 16 & 255 )).$(( net >> 8 & 255 )).$(( net & 255 ))/$bits"
}

subnet_contains() { # subnet_contains CIDR IP
    local bits="${1##*/}" mask
    mask=$(( (0xFFFFFFFF << (32 - bits)) & 0xFFFFFFFF ))
    (( ($(ip_to_int "${1%/*}") & mask) == ($(ip_to_int "$2") & mask) ))
}

is_private_subnet() {
    local net
    for net in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 100.64.0.0/10; do
        if subnet_contains "$net" "${1%/*}" && (( ${1##*/} >= ${net##*/} )); then
            return 0
        fi
    done
    return 1
}

# ── Changing things (everything here honours --dry-run) ────────
run() {
    if (( DRY_RUN )); then
        printf '  would run: %s\n' "$*"
    else
        "$@"
    fi
}

# put_file CONTENT PATH [MODE] — atomic replace. Without MODE an existing
# file keeps its owner and mode. An identical file is left alone.
put_file() {
    local content="$1" path="$2" mode="${3:-}" tmp
    [[ -L "$path" ]] && path=$(readlink -f "$path")
    if [[ -f "$path" && "$(cat "$path"; echo x)" == "$content"$'\n'x ]]; then
        if [[ -n "$mode" ]] && (( ! DRY_RUN )); then chmod "$mode" "$path"; fi
        return 0
    fi
    CHANGES=$(( CHANGES + 1 ))
    if (( DRY_RUN )); then
        printf '  would write: %s\n' "$path"
        if [[ "$path" == "$IPSEC_SECRETS" ]]; then
            printf '    (contents hidden)\n'
        elif [[ -f "$path" ]]; then
            diff -u "$path" - <<< "$content" | sed -n '3,$s/^/    /p' || true
        else
            printf '%s\n' "$content" | sed 's/^/    + /'
        fi
        return 0
    fi
    mkdir -p "$(dirname "$path")" || die "Could not create the directory for $path"
    tmp=$(mktemp "$path.XXXXXX") || die "Could not write to $(dirname "$path")"
    if [[ -f "$path" && -z "$mode" ]]; then
        if ! chmod --reference="$path" "$tmp" || ! chown --reference="$path" "$tmp"; then
            rm -f "$tmp"
            die "Could not copy the permissions of $path"
        fi
    else
        chmod "${mode:-644}" "$tmp"
    fi
    if ! printf '%s\n' "$content" > "$tmp" || ! mv -f "$tmp" "$path"; then
        rm -f "$tmp"
        die "Could not write $path"
    fi
}

remove_file() {
    if [[ -e "$1" ]]; then run rm -f "$1"; fi
}

# ── /etc/ipsec.conf ────────────────────────────────────────────
render_ipsec_conf() { # SERVER SUBNET DNS IKE ESP BLOCK_IPV6
    local left="0.0.0.0/0" pool="$2"
    if (( $6 )); then
        left+=",::/0"
        pool+=",$SINK_POOL6"
    fi
    cat <<EOF
# Written by setup-vpn.sh. Running it again replaces this file.
config setup
    charondebug="ike 1, knl 1, cfg 0"
    uniqueids=no

conn $CONN_NAME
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
    leftid=$1
    leftcert=server-cert.pem
    leftsendcert=always
    leftsubnet=$left

    right=%any
    rightid=%any
    rightauth=eap-mschapv2
    rightsourceip=$pool
    rightdns=$3
    rightsendcert=never
    eap_identity=%identity

    ike=$4
    esp=$5
EOF
}

conf_get() { # conf_get KEY — value from our conn section of ipsec.conf
    [[ -f "$IPSEC_CONF" ]] || return 0
    awk -v conn="$CONN_NAME" -v key="$1" '
        /^[^ \t#]/ { inside = ($1 == "conn" && $2 == conn) }
        inside {
            line = $0
            sub(/^[ \t]+/, "", line)
            eq = index(line, "=")
            if (eq && substr(line, 1, eq - 1) == key) {
                value = substr(line, eq + 1)
                sub(/[ \t\r]+$/, "", value)
            }
        }
        END { print value }' "$IPSEC_CONF"
}

foreign_conns() { # sections in ipsec.conf that this script did not write
    [[ -f "$IPSEC_CONF" ]] || return 0
    awk -v conn="$CONN_NAME" '($1 == "conn" || $1 == "ca") && $2 != conn { print $2 }' "$IPSEC_CONF"
}

is_installed() { [[ "$(conf_get leftcert)" == server-cert.pem ]]; }

# ── /etc/ipsec.secrets ─────────────────────────────────────────
# These read the file on standard input and print the result, using only shell
# builtins so no password reaches a command line.

# Sets SECRET_USER if LINE is a login ("name : EAP ..."), else returns 1.
parse_login() {
    local line="$1" rest
    SECRET_USER=""
    [[ "$line" == *" : "* && ! "$line" =~ ^[[:space:]]*# ]] || return 1
    rest="${line#*" : "}"
    [[ "$rest" =~ ^[[:space:]]*(EAP|NTLM)[[:space:]] ]] || return 1
    [[ "${line%%" : "*}" =~ ^[[:space:]]*(.*[^[:space:]])[[:space:]]*$ ]] || return 1
    SECRET_USER="${BASH_REMATCH[1]}"
    if [[ "$SECRET_USER" == \"*\" ]]; then SECRET_USER="${SECRET_USER:1:-1}"; fi
}

# strongSwan compares these names without regard to case.
same_user() { [[ "${1,,}" == "${2,,}" ]]; }

secrets_list() {
    local line
    while IFS= read -r line || [[ -n "$line" ]]; do
        if parse_login "$line"; then printf '%s\n' "$SECRET_USER"; fi
    done
}

# Reads to the end even after a match, so the writer never gets a SIGPIPE.
secrets_has() {
    local line found=1
    while IFS= read -r line || [[ -n "$line" ]]; do
        if parse_login "$line" && same_user "$SECRET_USER" "$1"; then found=0; fi
    done
    return "$found"
}

# A quoted secret has no escapes, so one containing " is written as base64.
secret_value() {
    if [[ "$1" == *\"* ]]; then
        printf '0s%s\n' "$(printf '%s' "$1" | base64 | tr -d '\n')"
    else
        printf '"%s"\n' "$1"
    fi
}

secrets_set() { # secrets_set NAME PASSWORD
    local line entry found=0
    entry="$1 : EAP $(secret_value "$2")"
    while IFS= read -r line || [[ -n "$line" ]]; do
        if parse_login "$line" && same_user "$SECRET_USER" "$1"; then
            if (( ! found )); then printf '%s\n' "$entry"; fi
            found=1
        else
            printf '%s\n' "$line"
        fi
    done
    if (( ! found )); then printf '%s\n' "$entry"; fi
}

secrets_unset() {
    local line
    while IFS= read -r line || [[ -n "$line" ]]; do
        if parse_login "$line" && same_user "$SECRET_USER" "$1"; then continue; fi
        printf '%s\n' "$line"
    done
}

SERVER_KEY_LINE=': RSA "server-key.pem"'
secrets_add_key() {
    local content
    content=$(cat)
    if [[ $'\n'"$content"$'\n' != *$'\n'"$SERVER_KEY_LINE"$'\n'* ]]; then
        printf '%s\n' "$SERVER_KEY_LINE"
    fi
    if [[ -n "$content" ]]; then printf '%s\n' "$content"; fi
}

read_secrets() { if [[ -f "$IPSEC_SECRETS" ]]; then cat "$IPSEC_SECRETS"; fi; }

# Sets NEW_NAMES and NEW_PASSWORDS from a name:password file.
load_users_file() {
    local file="$1" line name pass problem number=0 mode
    [[ -r "$file" ]] || die "Cannot read users file: $file"
    mode=$(stat -c %a "$file")
    if (( 8#$mode & 8#077 )); then warn "$file can be read by other accounts. Run: chmod 600 $file"; fi
    while IFS= read -r line || [[ -n "$line" ]]; do
        number=$(( number + 1 ))
        line="${line%$'\r'}"
        [[ -z "$line" || "$line" == \#* ]] && continue
        [[ "$line" == *:* ]] || die "$file line $number: expected name:password"
        name="${line%%:*}" pass="${line#*:}"
        valid_username "$name" || die "$file line $number: invalid username"
        problem=$(password_problem "$pass")
        [[ -z "$problem" ]] || die "$file line $number: $problem"
        queue_user "$name" "$pass"
    done < "$file"
}

queue_user() {
    local name
    for name in "${NEW_NAMES[@]}"; do
        same_user "$name" "$1" && die "User $1 is given twice."
    done
    NEW_NAMES+=("$1")
    NEW_PASSWORDS+=("$2")
}

ask_password() { # ask_password NAME — sets PASSWORD
    local again problem
    while true; do
        read -rsp "  Enter password for $1: " PASSWORD || die "No password given."
        echo ""
        problem=$(password_problem "$PASSWORD")
        if [[ -n "$problem" ]]; then warn "$problem"; continue; fi
        read -rsp "  Confirm password: " again || die "No password given."
        echo ""
        [[ "$PASSWORD" == "$again" ]] && break
        warn "Passwords do not match. Try again."
    done
    warn_short_password "$1" "$PASSWORD"
}

warn_short_password() {
    if (( ${#2} < 12 )); then warn "The password for $1 is short. 12 characters or more is safer."; fi
}

# ── Firewall ───────────────────────────────────────────────────
# ufw loads before.rules without flushing the nat and mangle tables, so rules
# put straight into POSTROUTING pile up on every reload. Our rules live in
# their own chains, which are emptied each time the file is loaded. Only the
# jump to the chain can repeat, which changes nothing.
render_nat_block() { # SUBNET INTERFACE
    cat <<EOF
$BLOCK_BEGIN
*nat
:POSTROUTING ACCEPT [0:0]
:$NAT_CHAIN - [0:0]
-A POSTROUTING -j $NAT_CHAIN
-A $NAT_CHAIN -s $1 -o $2 -m policy --dir out --pol ipsec -j ACCEPT
-A $NAT_CHAIN -s $1 -o $2 -j MASQUERADE
COMMIT
*mangle
:FORWARD ACCEPT [0:0]
:$MSS_CHAIN - [0:0]
-A FORWARD -j $MSS_CHAIN
-A $MSS_CHAIN -m policy --dir in --pol ipsec -s $1 -o $2 -p tcp -m tcp --tcp-flags SYN,RST SYN -m tcpmss --mss 1361:1536 -j TCPMSS --set-mss 1360
COMMIT
$BLOCK_END
EOF
}

# The first rule keeps VPN users away from the cloud provider's metadata
# service, which can hand out the server's own credentials.
render_forward_block() { # SUBNET
    cat <<EOF
$BLOCK_BEGIN
-A ufw-before-forward -s $1 -d 169.254.169.254 -j DROP
-A ufw-before-forward -m policy --dir in --pol ipsec --proto esp -s $1 -j ACCEPT
-A ufw-before-forward -m policy --dir out --pol ipsec --proto esp -d $1 -j ACCEPT
$BLOCK_END
EOF
}

# Removes our blocks, including the ones version 1 wrote.
strip_blocks() {
    awk -v begin="$BLOCK_BEGIN" -v end="$BLOCK_END" '
        $0 == begin { inside = 1; next }
        inside      { if ($0 == end) inside = 0; next }
        /^# CipherxHub VPN NAT Rules/ { v1 = 2; next }
        v1 && /^\*filter/ { v1 = 0 }
        v1 { if (/^COMMIT/ && --v1 == 0) blank = 1; next }
        blank { blank = 0; if ($0 == "") next }
        /^# CipherxHub VPN forward rules/ { fwd = 1; next }
        fwd && /^-A ufw-before-forward -m policy --dir (in|out) +--pol ipsec --proto esp / { next }
        { fwd = 0; print }
        END { if (inside) exit 1 }'
}

# before.rules on standard input -> before.rules with our two blocks.
render_before_rules() { # SUBNET INTERFACE
    NAT="$(render_nat_block "$1" "$2")" FWD="$(render_forward_block "$1")" awk '
        /^\*/ { filter = ($0 ~ /^\*filter/) }
        filter && !nat { print ENVIRON["NAT"]; nat = 1 }
        filter && /^COMMIT/ && !fwd { print ENVIRON["FWD"]; fwd = 1 }
        { print }
        END { if (!nat || !fwd) exit 1 }'
}

# Our nat and mangle rules in a before.rules file, as iptables arguments.
live_rules() {
    awk -v begin="$BLOCK_BEGIN" -v end="$BLOCK_END" '
        $0 == begin || /^# CipherxHub VPN NAT Rules/ { ours = 1 }
        $0 == end || /^\*filter/ { ours = 0 }
        /^\*/ { table = substr($1, 2) }
        ours && (table == "nat" || table == "mangle") && /^-A (POSTROUTING|FORWARD) / {
            sub(/^-A /, ""); print table, $0
        }'
}

# Takes the rules listed in before.rules out of the running firewall, along
# with the copies that earlier reloads left behind.
clear_live_rules() {
    local table rule args count
    [[ -f "$BEFORE_RULES" ]] && command -v iptables >/dev/null || return 0
    while read -r table rule; do
        read -ra args <<< "$rule"
        if (( DRY_RUN )); then
            run iptables -w -t "$table" -D "${args[@]}"
            continue
        fi
        for (( count = 0; count < 100; count++ )); do
            iptables -w -t "$table" -D "${args[@]}" 2>/dev/null || break
        done
    done < <(live_rules < "$BEFORE_RULES")
    if (( ! DRY_RUN )); then
        drop_chain nat "$NAT_CHAIN"
        drop_chain mangle "$MSS_CHAIN"
    fi
}

drop_chain() { # TABLE CHAIN — fine if it doesn't exist
    if iptables -w -t "$1" -F "$2" 2>/dev/null; then iptables -w -t "$1" -X "$2" 2>/dev/null || true; fi
}

render_sysctl() {
    local content setting block=""
    content=$(strip_blocks) || return 1
    for setting in "${SYSCTL_SETTINGS[@]}"; do
        if [[ $'\n'"$content"$'\n' != *$'\n'"$setting"$'\n'* ]]; then block+="$setting"$'\n'; fi
    done
    if [[ -n "$content" ]]; then printf '%s\n' "$content"; fi
    if [[ -n "$block" ]]; then printf '%s\n%s%s\n' "$BLOCK_BEGIN" "$block" "$BLOCK_END"; fi
}

ufw_active() { command -v ufw >/dev/null && [[ "$(ufw status 2>/dev/null)" == *"Status: active"* ]]; }

# TCP ports listening on a non-loopback address: "PORT PROCESS" per line.
listening_ports() {
    ss -Htlnp 2>/dev/null | awk '
        $4 !~ /^(127\.|\[::1\]|\[::ffff:127\.)/ {
            n = split($4, part, ":")
            name = "unknown"
            if (match($0, /\(\("[^"]+"/)) name = substr($0, RSTART + 3, RLENGTH - 4)
            print part[n], name
        }' | sort -un || true
}

detect_ssh_ports() {
    {
        if [[ -n "${SSH_CONNECTION:-}" ]]; then echo "${SSH_CONNECTION##* }"; fi
        sshd -T 2>/dev/null | awk '$1 == "port" { print $2 }' || true
        # Newer Ubuntu releases let systemd listen for SSH.
        if systemctl is-active --quiet ssh.socket 2>/dev/null; then
            systemctl show -p Listen --value ssh.socket 2>/dev/null |
                awk '{ sub(/.*:/, "", $1); if ($1 ~ /^[0-9]+$/) print $1 }' || true
        fi
        listening_ports | awk '$2 == "sshd" { print $1 }'
    } | sort -un
}

default_interface() {
    ip -4 route show default 2>/dev/null |
        awk '!found { for (i = 1; i < NF; i++) if ($i == "dev") { print $(i + 1); found = 1; break } }'
}

detect_public_ip() {
    local url answer
    for url in https://api.ipify.org https://checkip.amazonaws.com; do
        answer=$(curl -fsS --max-time 5 "$url" 2>/dev/null) || continue
        if valid_ipv4 "$answer"; then echo "$answer"; return 0; fi
    done
}

# ── Certificates ───────────────────────────────────────────────
key_matches_cert() { # KEY CERT
    local key cert
    [[ -s "$1" && -s "$2" ]] || return 1
    key=$(openssl pkey -in "$1" -pubout 2>/dev/null) || return 1
    cert=$(openssl x509 -in "$2" -noout -pubkey 2>/dev/null) || return 1
    [[ -n "$key" && "$key" == "$cert" ]]
}

cert_days_left() {
    local end
    end=$(openssl x509 -in "$1" -noout -enddate 2>/dev/null) || return 1
    echo $(( ( $(date -d "${end#*=}" +%s) - $(date +%s) ) / 86400 ))
}

cert_covers() { # CERT ADDRESS
    local option=-checkhost
    if valid_ipv4 "$2" || valid_ipv6 "$2"; then option=-checkip; fi
    [[ "$(openssl x509 -in "$1" -noout "$option" "$2" 2>/dev/null)" == *"does match certificate"* ]]
}

# Why the installed server certificate can't be used for ADDRESS; empty if it can.
cert_problem() {
    if [[ ! -s "$ACTIVE_CERT" ]]; then echo "there is no server certificate yet"
    elif ! key_matches_cert "$ACTIVE_KEY" "$ACTIVE_CERT"; then echo "its private key is missing or doesn't match"
    elif ! cert_covers "$ACTIVE_CERT" "$1"; then echo "it isn't valid for $1"
    elif (( $(cert_days_left "$ACTIVE_CERT") < RENEW_BEFORE_DAYS )); then echo "it expires in less than $RENEW_BEFORE_DAYS days"
    elif ! openssl verify -CAfile "$CA_CERT" "$ACTIVE_CERT" >/dev/null 2>&1; then echo "it wasn't issued by the current authority"
    fi
}

pki_candidates() {
    local dir sudo_home=""
    if [[ -n "${SUDO_USER:-}" ]]; then sudo_home=$(getent passwd "$SUDO_USER" 2>/dev/null | cut -d: -f6 || true); fi
    for dir in "${STATE[PKI_DIR]:-}" "$DEFAULT_PKI" "${HOME:+$HOME/pki}" "${sudo_home:+$sudo_home/pki}"; do
        if [[ -n "$dir" ]]; then printf '%s\n' "$dir"; fi
    done
}

# Sets PKI_DIR, CA_CERT and CA_KEY. CA_CERT is empty if there is no authority
# yet, CA_KEY is empty if its key isn't on this server.
locate_ca() {
    local dir key
    CA_CERT="" CA_KEY="" PKI_DIR=""
    if [[ -s "$ACTIVE_CA" ]]; then CA_CERT="$ACTIVE_CA"; fi
    while IFS= read -r dir; do
        if [[ -z "$CA_CERT" ]] && key_matches_cert "$dir/private/ca-key.pem" "$dir/cacerts/ca-cert.pem"; then
            CA_CERT="$dir/cacerts/ca-cert.pem"
        fi
        if [[ -z "$PKI_DIR" && -d "$dir" ]]; then PKI_DIR="$dir"; fi
    done < <(pki_candidates)
    PKI_DIR="${PKI_DIR:-$DEFAULT_PKI}"
    if [[ -z "$CA_CERT" ]]; then
        [[ -z "$OPT_CA_KEY" ]] || die "--ca-key also needs the authority's certificate in $ACTIVE_CA"
        return 0
    fi
    if [[ -n "$OPT_CA_KEY" ]]; then
        key_matches_cert "$OPT_CA_KEY" "$CA_CERT" || die "$OPT_CA_KEY is not the key of $CA_CERT"
        CA_KEY="$OPT_CA_KEY"
        return 0
    fi
    while IFS= read -r key; do
        if key_matches_cert "$key" "$CA_CERT"; then
            CA_KEY="$key"
            if [[ "$key" != "$IPSEC_D"/* ]]; then PKI_DIR="${key%/private/ca-key.pem}"; fi
            break
        fi
    done < <(pki_candidates | sed 's|$|/private/ca-key.pem|'; echo "$IPSEC_D/private/ca-key.pem")
}

make_pki_dir() {
    run mkdir -p "$PKI_DIR/cacerts" "$PKI_DIR/certs" "$PKI_DIR/private"
    run chmod 700 "$PKI_DIR" "$PKI_DIR/private"
}

create_ca() {
    make_pki_dir
    if (( DRY_RUN )); then
        printf '  would create: a 4096-bit certificate authority in %s\n' "$PKI_DIR"
        return 0
    fi
    # Written under temporary names first, so a failure can't leave half a CA.
    pki --gen --type rsa --size 4096 --outform pem > "$PKI_DIR/private/ca-key.pem.new"
    pki --self --ca --lifetime "$CA_DAYS" --in "$PKI_DIR/private/ca-key.pem.new" --type rsa \
        --dn "CN=VPN root CA" --outform pem > "$PKI_DIR/cacerts/ca-cert.pem.new"
    key_matches_cert "$PKI_DIR/private/ca-key.pem.new" "$PKI_DIR/cacerts/ca-cert.pem.new" ||
        die "Creating the certificate authority failed."
    mv "$PKI_DIR/private/ca-key.pem.new" "$PKI_DIR/private/ca-key.pem"
    mv "$PKI_DIR/cacerts/ca-cert.pem.new" "$PKI_DIR/cacerts/ca-cert.pem"
    CA_KEY="$PKI_DIR/private/ca-key.pem" CA_CERT="$PKI_DIR/cacerts/ca-cert.pem"
    success "Certificate authority created in $PKI_DIR (valid 10 years)."
}

san_list() { # subjectAltNames for an address, one per line
    # An address is also added as a name, because some clients compare it as text.
    if valid_ipv4 "$1"; then printf '%s\n' "@$1"; fi
    printf '%s\n' "$1"
}

issue_server_cert() { # ADDRESS
    local key="$PKI_DIR/private/server-key.pem" cert="$PKI_DIR/certs/server-cert.pem" san sans=()
    [[ -n "$CA_KEY" ]] || (( DRY_RUN && CA_PENDING )) ||
        die "The key of the certificate authority isn't on this server, so no certificate can be issued. Pass it with --ca-key FILE, or start over with: install --new-ca"
    if (( DRY_RUN )); then
        printf '  would issue: a server certificate for %s\n' "$1"
        return 0
    fi
    make_pki_dir
    while IFS= read -r san; do sans+=(--san "$san"); done < <(san_list "$1")
    # A renewal keeps the server key.
    if openssl pkey -in "$ACTIVE_KEY" -noout 2>/dev/null; then
        cat "$ACTIVE_KEY" > "$key.new"
    else
        pki --gen --type rsa --size 4096 --outform pem > "$key.new"
    fi
    pki --pub --in "$key.new" --type rsa |
        pki --issue --lifetime "$CERT_DAYS" --cacert "$CA_CERT" --cakey "$CA_KEY" \
            --dn "CN=$1" "${sans[@]}" --flag serverAuth --flag ikeIntermediate \
            --outform pem > "$cert.new"
    if ! key_matches_cert "$key.new" "$cert.new" || ! cert_covers "$cert.new" "$1"; then
        die "Issuing the server certificate failed."
    fi
    mv "$key.new" "$key"
    mv "$cert.new" "$cert"
    put_file "$(cat "$key")" "$ACTIVE_KEY" 600
    put_file "$(cat "$cert")" "$ACTIVE_CERT" 644
    success "Server certificate issued for $1 (valid 5 years)."
}

setup_certificates() { # ADDRESS
    local problem days
    if (( NEW_CA )) && [[ -n "$CA_CERT" ]]; then
        warn "Starting a new certificate authority. Every device needs the new ca-cert.pem."
        if [[ -d "$PKI_DIR" ]]; then
            run mv "$PKI_DIR" "$PKI_DIR.old-$RUN_ID"
            if (( ! DRY_RUN )); then PKI_MOVED=1; fi
            info "The old one is kept in $PKI_DIR.old-$RUN_ID"
        fi
        CA_CERT="" CA_KEY=""
        remove_file "$ACTIVE_KEY"
        remove_file "$ACTIVE_CERT"
    fi
    if [[ -z "$CA_CERT" ]]; then
        CA_PENDING=1
        create_ca
        problem="there is no server certificate yet"
    else
        days=$(cert_days_left "$CA_CERT") || die "Cannot read $CA_CERT"
        (( days > 0 )) || die "The certificate authority has expired. Start a new one with: install --new-ca"
        info "Keeping the existing certificate authority ($days days left)."
        problem=$(cert_problem "$1")
    fi
    if [[ -n "$problem" ]]; then
        info "Issuing a server certificate: $problem."
        issue_server_cert "$1"
    else
        info "Keeping the existing server certificate ($(cert_days_left "$ACTIVE_CERT") days left)."
    fi
    if [[ -n "$CA_CERT" ]]; then put_file "$(cat "$CA_CERT")" "$ACTIVE_CA" 644; fi
    # Version 1 copied the CA key here with ordinary file permissions.
    if [[ -f "$IPSEC_D/private/ca-key.pem" ]]; then run chmod 600 "$IPSEC_D/private/ca-key.pem"; fi
}

# ── State, backup and rollback ─────────────────────────────────
declare -A STATE=()
STATE_KEYS=(INTERFACE PKI_DIR ADOPTED UFW_WAS_ACTIVE UFW_RULES IP_FORWARD_WAS SERVICE_WAS OTHER_SERVICE_WAS NEW_PACKAGES)

# The file is parsed, never sourced.
load_state() {
    local key value known
    STATE=()
    [[ -f "$STATE_FILE" ]] || return 0
    while IFS='=' read -r key value; do
        for known in "${STATE_KEYS[@]}"; do
            if [[ "$key" == "$known" ]]; then STATE[$key]="$value"; fi
        done
    done < "$STATE_FILE"
}

save_state() {
    local key content="# Written by setup-vpn.sh; used by uninstall."
    for key in "${STATE_KEYS[@]}"; do content+=$'\n'"$key=${STATE[$key]:-}"; done
    put_file "$content" "$STATE_FILE" 600
}

backup_files() { # backup_files DIR FILE... — copies the files that exist
    local dir="$1" file
    shift
    mkdir -p "$dir"
    chmod 700 "$BACKUP_ROOT" "$dir"
    for file in "$@"; do
        if [[ -e "$file" ]]; then cp -pL "$file" "$dir/${file##*/}"; fi
    done
}

restore_files() { # restore_files DIR FILE... — puts files back, or removes new ones
    local dir="$1" file
    shift
    for file in "$@"; do
        if [[ -e "$dir/${file##*/}" ]]; then
            run cp -p "$dir/${file##*/}" "$file"
        else
            remove_file "$file"
        fi
    done
}

# What was there before the first install, for uninstall.
save_original() {
    local dir="$BACKUP_ROOT/original" previous="$IPSEC_CONF.original"
    [[ -d "$dir" ]] && return 0
    ORIGINAL_CREATED=1
    if [[ "${STATE[ADOPTED]:-}" != yes ]]; then
        backup_files "$dir" "${TRACKED_FILES[@]}"
        return 0
    fi
    # Version 1 is already installed: only its own .original backup is older,
    # and running it twice replaced that with its own file.
    backup_files "$dir" "$BEFORE_RULES" "$SYSCTL_UFW"
    if [[ -f "$previous" ]] && ! grep -q "leftcert=server-cert.pem" "$previous"; then
        cp -p "$previous" "$dir/ipsec.conf"
    fi
}

begin_changes() {
    if (( DRY_RUN )); then
        printf '  would back up the current settings to %s\n' "$BACKUP_ROOT/$RUN_ID"
        return 0
    fi
    RUN_BACKUP="$BACKUP_ROOT/$RUN_ID"
    if ufw_active; then UFW_ACTIVE_BEFORE=1; fi
    if service_active; then SERVICE_ACTIVE_BEFORE=1; fi
    backup_files "$RUN_BACKUP" "${TRACKED_FILES[@]}"
    trap on_exit EXIT
    trap 'exit 130' INT TERM HUP
    CHANGING=1
}

end_changes() { CHANGING=0; }

# If anything fails half way, put the earlier settings back.
on_exit() {
    local status=$?
    (( CHANGING )) || return 0
    CHANGING=0
    set +e
    warn "Something failed. Putting the earlier settings back."
    if (( FIREWALL_TOUCHED )); then clear_live_rules; fi
    restore_files "$RUN_BACKUP" "${TRACKED_FILES[@]}"
    if (( ORIGINAL_CREATED )); then rm -rf "${BACKUP_ROOT:?}/original"; fi
    if (( PKI_MOVED )); then
        if [[ -d "$PKI_DIR" ]]; then mv "$PKI_DIR" "$PKI_DIR.failed-$RUN_ID"; fi
        mv "$PKI_DIR.old-$RUN_ID" "$PKI_DIR"
    fi
    if (( FIREWALL_TOUCHED )); then
        if (( UFW_ACTIVE_BEFORE )); then ufw reload >/dev/null; else ufw --force disable >/dev/null; fi
    fi
    if (( SERVICE_TOUCHED )); then
        if (( SERVICE_ACTIVE_BEFORE )); then systemctl restart strongswan-starter; else systemctl stop strongswan-starter; fi
    fi
    warn "The earlier settings are back. A copy of them is in $RUN_BACKUP"
    exit "$(( status ? status : 1 ))"
}

# ── Client files ───────────────────────────────────────────────
stable_uuid() { # the same input always gives the same UUID, so a new profile replaces the old one
    local h
    h=$(printf '%s' "$1" | sha256sum)
    printf '%s-%s-5%s-8%s-%s\n' "${h:0:8}" "${h:8:4}" "${h:13:3}" "${h:17:3}" "${h:20:12}"
}

xml_escape() { sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g' <<< "$1"; }

# Apple sends exactly one proposal. This one is accepted in every crypto mode.
render_mobileconfig() { # SERVER USER CA_CERT
    local server user ca id
    server=$(xml_escape "$1")
    user=$(xml_escape "$2")
    ca=$(openssl x509 -in "$3" -outform der | base64 | tr -d '\r')
    id="com.github.cipherxhub.ikev2.$(stable_uuid "$1")"
    cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>PayloadType</key><string>Configuration</string>
  <key>PayloadVersion</key><integer>1</integer>
  <key>PayloadIdentifier</key><string>$id</string>
  <key>PayloadUUID</key><string>$(stable_uuid "profile $1 $2")</string>
  <key>PayloadDisplayName</key><string>$PROFILE_NAME ($user)</string>
  <key>PayloadContent</key>
  <array>
    <dict>
      <key>PayloadType</key><string>com.apple.security.root</string>
      <key>PayloadVersion</key><integer>1</integer>
      <key>PayloadIdentifier</key><string>$id.ca</string>
      <key>PayloadUUID</key><string>$(stable_uuid "ca $1 $2")</string>
      <key>PayloadDisplayName</key><string>$PROFILE_NAME certificate authority</string>
      <key>PayloadContent</key>
      <data>
$ca
      </data>
    </dict>
    <dict>
      <key>PayloadType</key><string>com.apple.vpn.managed</string>
      <key>PayloadVersion</key><integer>1</integer>
      <key>PayloadIdentifier</key><string>$id.vpn</string>
      <key>PayloadUUID</key><string>$(stable_uuid "vpn $1 $2")</string>
      <key>PayloadDisplayName</key><string>$PROFILE_NAME</string>
      <key>UserDefinedName</key><string>$PROFILE_NAME</string>
      <key>VPNType</key><string>IKEv2</string>
      <key>IKEv2</key>
      <dict>
        <key>RemoteAddress</key><string>$server</string>
        <key>RemoteIdentifier</key><string>$server</string>
        <key>LocalIdentifier</key><string>$user</string>
        <key>AuthenticationMethod</key><string>Certificate</string>
        <key>ExtendedAuthEnabled</key><integer>1</integer>
        <key>AuthName</key><string>$user</string>
        <key>IKESecurityAssociationParameters</key>
        <dict>
          <key>EncryptionAlgorithm</key><string>AES-256</string>
          <key>IntegrityAlgorithm</key><string>SHA2-256</string>
          <key>DiffieHellmanGroup</key><integer>14</integer>
        </dict>
        <key>ChildSecurityAssociationParameters</key>
        <dict>
          <key>EncryptionAlgorithm</key><string>AES-256</string>
          <key>IntegrityAlgorithm</key><string>SHA2-256</string>
        </dict>
        <key>EnablePFS</key><integer>0</integer>
      </dict>
    </dict>
  </array>
</dict>
</plist>
EOF
}

render_windows_ps1() { # SERVER CA_CERT BLOCK_IPV6
    cat <<EOF
# Adds the VPN to Windows 10/11. Run in PowerShell as Administrator:
#   powershell -ExecutionPolicy Bypass -File .\\windows-setup.ps1
#Requires -RunAsAdministrator
\$ErrorActionPreference = 'Stop'
\$name = '$PROFILE_NAME'
\$server = '$1'
\$ca = @'
$(openssl x509 -in "$2" | tr -d '\r')
'@

\$file = Join-Path \$env:TEMP 'cipherxhub-vpn-ca.cer'
Set-Content -Path \$file -Value \$ca -Encoding ASCII
Import-Certificate -FilePath \$file -CertStoreLocation Cert:\\LocalMachine\\Root | Out-Null
Remove-Item \$file

if (Get-VpnConnection -Name \$name -ErrorAction SilentlyContinue) {
    Remove-VpnConnection -Name \$name -Force
}
Add-VpnConnection -Name \$name -ServerAddress \$server -TunnelType Ikev2 \`
    -AuthenticationMethod Eap -EncryptionLevel Required -RememberCredential
# Send all traffic through the VPN.
Set-VpnConnection -Name \$name -SplitTunneling \$false
# Windows offers only weak key exchange unless it is told what to use.
Set-VpnConnectionIPsecConfiguration -ConnectionName \$name \`
    -EncryptionMethod AES256 -IntegrityCheckMethod SHA256 -DHGroup Group14 \`
    -CipherTransformConstants AES256 -AuthenticationTransformConstants SHA256128 \`
    -PfsGroup None -Force
EOF
    if (( $3 )); then
        cat <<EOF
# Send IPv6 to the VPN too, where the server drops it.
Add-VpnConnectionRoute -ConnectionName \$name -DestinationPrefix 2000::/3
EOF
    fi
    printf '%s\n' "Write-Host \"Done. Connect to '\$name' from Settings > Network & internet > VPN.\""
}

render_vpn_info() { # SERVER SUBNET DNS USER...
    local server="$1" subnet="$2" dns="$3" user
    shift 3
    cat <<EOF
CipherxHub IKEv2 VPN — Connection Info

  Server   : $server
  Type     : IKEv2 / EAP-MSCHAPv2
  Subnet   : $subnet
  DNS      : $dns

  VPN users ($#):
EOF
    for user in "$@"; do printf '    - %s\n' "$user"; done
    cat <<'EOF'

  Files in this folder:
    ca-cert.pem          Certificate to install on each device
    ca-cert.crt          The same file, for systems that expect .crt
    windows-setup.ps1    Adds the VPN on Windows 10/11 (run as Administrator)
    NAME.mobileconfig    Adds the VPN on an iPhone, iPad or Mac

  None of these files contains a password or a private key.
EOF
}

profile_path() { printf '%s/%s.mobileconfig\n' "$EXPORT_DIR" "$(printf '%s' "$1" | tr -c 'A-Za-z0-9._@-' '_')"; }

write_exports() {
    local server subnet users=() user ca block_ipv6=0
    if (( DRY_RUN )); then
        printf '  would write: client files in %s\n' "$EXPORT_DIR"
        return 0
    fi
    server=$(conf_get leftid)
    server="${server#@}"
    subnet=$(conf_get rightsourceip)
    [[ "$(conf_get leftsubnet)" == *::/0* ]] && block_ipv6=1
    mapfile -t users < <(read_secrets | secrets_list)
    ca=$(cat "$ACTIVE_CA") || die "Cannot read $ACTIVE_CA"
    mkdir -p "$EXPORT_DIR"
    chmod 700 "$EXPORT_DIR"
    put_file "$ca" "$EXPORT_DIR/ca-cert.pem" 644
    put_file "$ca" "$EXPORT_DIR/ca-cert.crt" 644
    put_file "$(render_vpn_info "$server" "${subnet%%,*}" "$(conf_get rightdns)" "${users[@]}")" "$EXPORT_DIR/vpn-info.txt" 644
    put_file "$(render_windows_ps1 "$server" "$ACTIVE_CA" "$block_ipv6")" "$EXPORT_DIR/windows-setup.ps1" 644
    for user in "${users[@]}"; do
        put_file "$(render_mobileconfig "$server" "$user" "$ACTIVE_CA")" "$(profile_path "$user")" 644
    done
    success "Client files are in $EXPORT_DIR"
}

# ── Service ────────────────────────────────────────────────────
service_active() { systemctl is-active --quiet strongswan-starter 2>/dev/null; }
conn_loaded()    { [[ "$(ipsec statusall 2>/dev/null)" == *"$CONN_NAME:"* ]]; }
vpn_loaded()     { service_active && conn_loaded; }

# strongswan.service is the newer swanctl daemon; both can't run at once. On
# some systems the name is only an alias of strongswan-starter.
other_service_enabled() {
    [[ "$(systemctl show -p Id --value strongswan.service 2>/dev/null)" == strongswan.service ]] &&
        systemctl is-enabled --quiet strongswan.service 2>/dev/null
}

restart_vpn() {
    local try
    if (( ! DRY_RUN )); then SERVICE_TOUCHED=1; fi
    run systemctl enable strongswan-starter
    run systemctl restart strongswan-starter
    if (( DRY_RUN )); then return 0; fi
    for (( try = 0; try < 20; try++ )); do
        if vpn_loaded; then
            success "strongSwan is running and has loaded the VPN connection."
            return 0
        fi
        sleep 0.5
    done
    die "strongSwan did not start with the new settings. Check: journalctl -u strongswan-starter"
}

reload_secrets() {
    if service_active; then
        run ipsec rereadsecrets
    else
        warn "The VPN service isn't running. The change applies when it starts."
    fi
}

# "CONNECTION[ID] USER" for each connected client.
connected_clients() {
    ipsec statusall 2>/dev/null | awk '
        match($0, /^ *[^ ]+\[[0-9]+\]: Remote EAP identity: /) {
            sa = $1; sub(/:$/, "", sa)
            print sa, substr($0, RSTART + RLENGTH)
        }' || true
}

end_sessions() { # end_sessions USER
    local sa user
    while read -r sa user; do
        if same_user "$user" "$1"; then
            if (( DRY_RUN )); then
                run ipsec down "$sa"
            elif ipsec down "$sa" >/dev/null; then
                info "Ended a session of $1."
            else
                warn "Could not end the session $sa of $1."
            fi
        fi
    done < <(connected_clients)
}

# ── install ────────────────────────────────────────────────────
resolve_crypto() { # EXISTING_IKE EXISTING_ESP — sets IKE, ESP and CRYPTO
    local mode="$OPT_CRYPTO"
    if [[ -z "$mode" ]]; then
        case "$1|$2" in
            "|" | "$IKE_V1|$ESP_V1" | "$IKE_COMPAT|$ESP_COMPAT") mode=compatible ;;
            "$IKE_MODERN|$ESP_MODERN") mode=modern ;;
            *) mode=custom ;;     # edited by hand, for example to remove old ciphers
        esac
    fi
    case "$mode" in
        compatible) IKE="$IKE_COMPAT" ESP="$ESP_COMPAT" ;;
        modern)     IKE="$IKE_MODERN" ESP="$ESP_MODERN" ;;
        custom)     IKE="$1" ESP="$2" ;;
    esac
    CRYPTO="$mode"
}

choose_server() {
    local existing detected
    existing=$(conf_get leftid)
    existing="${existing#@}"
    if [[ -n "$OPT_SERVER" ]]; then
        SERVER="$OPT_SERVER"
    elif [[ -n "$existing" ]]; then
        SERVER="$existing"
        if (( ! ASSUME_YES )); then
            ask SERVER "Server address [$existing]: "
            SERVER="${SERVER:-$existing}"
        fi
    else
        detected=$(detect_public_ip)
        if [[ -n "$detected" ]]; then info "Detected public IP: $detected"; fi
        if [[ -n "$detected" ]] && confirm "Use this IP?"; then
            SERVER="$detected"
        elif (( ASSUME_YES )); then
            die "Could not detect the public IP. Pass it with --server."
        else
            ask SERVER "Enter server public IP or hostname: "
        fi
    fi
    valid_server "$SERVER" || die "Not a valid IP address or hostname: $SERVER"
    if [[ -n "$existing" && "$existing" != "$SERVER" ]]; then
        warn "The address changes from $existing to $SERVER. Every device needs the new address."
    fi
}

choose_users() {
    local count i name pass low=1
    mapfile -t OLD_NAMES < <(read_secrets | secrets_list)
    for name in "${OPT_USERS[@]}"; do
        if read_secrets | secrets_has "$name"; then
            info "User $name already exists; the password stays as it is."
            continue
        fi
        pass=$(generate_password)
        queue_user "$name" "$pass"
        GENERATED+=("$name  $pass")
    done
    if [[ -n "$OPT_USERS_FILE" ]]; then load_users_file "$OPT_USERS_FILE"; fi
    if (( ${#OLD_NAMES[@]} )); then
        low=0
        info "Keeping ${#OLD_NAMES[@]} existing user(s): ${OLD_NAMES[*]}"
    fi
    if (( ! ASSUME_YES && ${#NEW_NAMES[@]} == 0 && ${#OPT_USERS[@]} == 0 )); then
        ask count "How many VPN users do you want to $( (( low )) && echo create || echo add)? [$low-10]: "
        count="${count:-$low}"
        if [[ ! "$count" =~ ^[0-9]{1,2}$ ]] || (( 10#$count < low || 10#$count > 10 )); then
            die "Please enter a number between $low and 10. More users can be added later with: user add NAME"
        fi
        for (( i = 1; i <= 10#$count; i++ )); do
            echo ""
            while true; do
                ask name "Enter username for user #$i: "
                valid_username "$name" && break
                warn "Use letters, digits and . _ @ - and start with a letter or digit."
            done
            ask_password "$name"
            queue_user "$name" "$PASSWORD"
        done
    fi
    (( ${#OLD_NAMES[@]} + ${#NEW_NAMES[@]} )) || die "A VPN needs at least one user. Use --user NAME or --users-file FILE."
}

choose_subnet() {
    local existing answer cidr
    existing=$(conf_get rightsourceip)
    existing="${existing%%,*}"
    SUBNET="${OPT_SUBNET:-${existing:-$DEFAULT_SUBNET}}"
    if [[ -z "$OPT_SUBNET" ]] && (( ! ASSUME_YES )); then
        ask answer "VPN client subnet [default: $SUBNET]: "
        SUBNET="${answer:-$SUBNET}"
    fi
    answer="$SUBNET"
    SUBNET=$(normalize_subnet "$answer") || die "Not a valid IPv4 subnet between /8 and /30: $answer"
    is_private_subnet "$SUBNET" || warn "$SUBNET is not a private range. VPN users won't reach the real owner of those addresses."
    while read -r cidr; do
        if subnet_contains "$cidr" "${SUBNET%/*}" || subnet_contains "$SUBNET" "${cidr%/*}"; then
            warn "$SUBNET overlaps with this server's own network $cidr. Choose another with --subnet if clients can't connect."
        fi
    done < <(ip -4 -o addr show 2>/dev/null | awk '$2 != "lo" { for (i = 3; i < NF; i++) if ($i == "inet" && $(i + 1) ~ /\//) print $(i + 1) }')
}

choose_interface() {
    local detected saved="${STATE[INTERFACE]:-}"
    detected=$(default_interface)
    NIC="${OPT_NIC:-$detected}"
    if [[ -z "$OPT_NIC" && -n "$saved" && "$saved" != "$detected" ]] && ip link show dev "$saved" >/dev/null 2>&1; then
        NIC="$saved"
        warn "Keeping the interface $saved chosen earlier, though the default route uses ${detected:-none}. Change it with --interface."
    fi
    [[ -n "$NIC" ]] || die "Could not detect the default network interface. Pass it with --interface."
    valid_interface "$NIC" || die "Not a valid interface name: $NIC"
}

choose_ssh_ports() {
    mapfile -t SSH_PORTS < <({ printf '%s\n' "${OPT_SSH_PORTS[@]}"; detect_ssh_ports; } | grep -v '^$' | sort -un)
    if (( ${#SSH_PORTS[@]} == 0 )); then
        SSH_PORTS=(22)
        warn "Could not detect the SSH port, so 22 will be kept open. Use --ssh-port if yours is different."
    fi
}

warn_blocked_ports() {
    local port process blocked=()
    while read -r port process; do
        if [[ " ${SSH_PORTS[*]} " != *" $port "* ]]; then blocked+=("$port ($process)"); fi
    done < <(listening_ports)
    if (( ${#blocked[@]} )); then
        warn "Turning on the firewall blocks these TCP ports unless ufw already allows them: ${blocked[*]}"
    fi
}

gather_config() {
    local others name
    if is_installed; then info "This server is already set up. The authority, certificates and users are kept."; fi
    others=$(foreign_conns | tr '\n' ' ')
    if [[ -n "$others" ]]; then
        warn "$IPSEC_CONF has other connections that this replaces: $others"
        if (( ! REPLACE_CONFIG && ! DRY_RUN )); then
            if (( ASSUME_YES )); then die "Not replacing them without --replace-config."; fi
            confirm "Replace them? A backup is kept." N || { info "Aborted."; exit 0; }
        fi
    fi
    choose_server
    choose_users
    choose_subnet
    choose_interface
    choose_ssh_ports
    DNS="${OPT_DNS:-$(conf_get rightdns)}"
    DNS="${DNS:-$DEFAULT_DNS}"
    valid_dns "$DNS" || die "Not a valid comma-separated list of DNS addresses: $DNS"
    BLOCK_IPV6="$OPT_BLOCK_IPV6"
    if [[ -z "$BLOCK_IPV6" ]]; then
        BLOCK_IPV6=0
        if [[ "$(conf_get leftsubnet)" == *::/0* ]]; then BLOCK_IPV6=1; fi
    fi
    if (( BLOCK_IPV6 )) && [[ ! -s "$IPV6_PROC" ]]; then
        die "--block-ipv6 needs IPv6 turned on in this server's kernel (no IPv6 internet access is needed)."
    fi
    resolve_crypto "$(conf_get ike)" "$(conf_get esp)"

    locate_ca
    if [[ -n "$CA_CERT" && -z "$CA_KEY" ]] && (( ! NEW_CA )) && command -v openssl >/dev/null; then
        name=$(cert_problem "$SERVER")
        [[ -z "$name" ]] || die "A new server certificate is needed ($name), but the authority's key isn't on this server. Pass it with --ca-key FILE, or start over with --new-ca."
    fi

    echo ""
    info "Configuration summary:"
    field "Server" "$SERVER"
    field "Users" "${#OLD_NAMES[@]} kept, ${#NEW_NAMES[@]} added or changed"
    for name in "${NEW_NAMES[@]}"; do printf '    %s\n' "$name"; done
    field "VPN subnet" "$SUBNET"
    field "DNS" "$DNS"
    field "Interface" "$NIC"
    field "Encryption" "$CRYPTO"
    field "Client IPv6" "$( (( BLOCK_IPV6 )) && echo "dropped in the tunnel" || echo "not covered by the VPN")"
    if ufw_active; then
        field "Firewall" "ufw stays on"
    else
        field "Firewall" "ufw is turned on, SSH stays open on ${SSH_PORTS[*]}"
        warn_blocked_ports
    fi
    echo ""
}

install_packages() {
    local package missing=()
    for package in "${PACKAGES[@]}"; do
        if [[ "$(dpkg-query -W -f='${Status}' "$package" 2>/dev/null)" != "install ok installed" ]]; then
            missing+=("$package")
        fi
    done
    if (( ${#missing[@]} == 0 )); then
        info "All packages are already installed."
        return 0
    fi
    info "Installing: ${missing[*]}"
    (
        umask 022
        export DEBIAN_FRONTEND=noninteractive
        run apt-get update -qq && run apt-get install -y -qq "${missing[@]}"
    ) || die "Installing the packages failed. Nothing else was changed."
    if (( ! DRY_RUN )); then
        NEW_PACKAGES="${missing[*]}"
        success "Packages installed."
    fi
}

# Remembers what was running before the first install, for uninstall.
record_previous() {
    if [[ -f "$STATE_FILE" ]]; then return 0; fi
    if is_installed; then
        STATE[ADOPTED]=yes
        STATE[UFW_RULES]="500/udp 4500/udp"
        return 0
    fi
    STATE[ADOPTED]=no
    STATE[UFW_WAS_ACTIVE]=$(ufw_active && echo yes || echo no)
    STATE[IP_FORWARD_WAS]=$(sysctl -n net.ipv4.ip_forward 2>/dev/null || true)
    STATE[SERVICE_WAS]=$(service_active && echo active || echo inactive)
    STATE[OTHER_SERVICE_WAS]=$(other_service_enabled && echo enabled || echo disabled)
}

write_secrets() {
    local content i
    content=$(read_secrets | secrets_add_key)
    for (( i = 0; i < ${#NEW_NAMES[@]}; i++ )); do
        content=$(printf '%s\n' "$content" | secrets_set "${NEW_NAMES[i]}" "${NEW_PASSWORDS[i]}")
    done
    put_file "$content" "$IPSEC_SECRETS" 600
}

setup_firewall() {
    local port rule added stripped rules settings setting was_active=0
    if (( DRY_RUN )) && [[ ! -f "$BEFORE_RULES" ]]; then
        printf '  would add the VPN rules for %s on %s to %s and turn ufw on\n' "$SUBNET" "$NIC" "$BEFORE_RULES"
        return 0
    fi
    if ufw_active; then was_active=1; fi
    if (( ! DRY_RUN )); then FIREWALL_TOUCHED=1; fi
    added=$(ufw show added 2>/dev/null || true)

    # A firewall that is already on has its own SSH rules; leave those alone.
    if (( was_active )); then SSH_PORTS=("${OPT_SSH_PORTS[@]}"); fi
    for port in "${SSH_PORTS[@]}"; do
        if [[ "$port" == 22 && "$added" == *"ufw allow OpenSSH"* ]]; then continue; fi
        run ufw allow "$port/tcp"
    done
    for rule in 500/udp 4500/udp; do
        [[ $'\n'"$added"$'\n' == *$'\n'"ufw allow $rule"$'\n'* ]] && continue
        run ufw allow "$rule"
        if [[ " ${STATE[UFW_RULES]:-} " != *" $rule "* ]]; then STATE[UFW_RULES]+="${STATE[UFW_RULES]:+ }$rule"; fi
    done

    stripped=$(strip_blocks < "$BEFORE_RULES") || die "$BEFORE_RULES has a \"$BLOCK_BEGIN\" line without its end line. Fix it by hand first."
    rules=$(printf '%s\n' "$stripped" | render_before_rules "$SUBNET" "$NIC") || die "$BEFORE_RULES has no complete *filter section."
    settings=$(if [[ -f "$SYSCTL_UFW" ]]; then cat "$SYSCTL_UFW"; fi | render_sysctl) || die "Could not update $SYSCTL_UFW"
    for setting in "${SYSCTL_SETTINGS[@]}"; do
        run sysctl -q -w "${setting//\//.}"
    done
    put_file "$settings" "$SYSCTL_UFW"
    if (( was_active )) && [[ "$(cat "$BEFORE_RULES")" == "$rules" ]]; then
        info "The firewall rules are already in place."
        return 0
    fi
    clear_live_rules
    put_file "$rules" "$BEFORE_RULES"
    if (( was_active )); then run ufw reload; else run ufw --force enable; fi
    if (( ! DRY_RUN )); then success "Firewall rules are in place."; fi
}

cmd_install() {
    local vpn_changes
    banner
    load_state
    step "Configuration"
    gather_config
    if (( ! DRY_RUN )); then
        confirm "Proceed with installation?" || { info "Aborted."; exit 0; }
    fi
    record_previous

    step "Packages"
    install_packages

    begin_changes
    if (( ! DRY_RUN )); then save_original; fi
    STATE[INTERFACE]="$NIC"
    STATE[NEW_PACKAGES]="${STATE[NEW_PACKAGES]:-}${NEW_PACKAGES:+ $NEW_PACKAGES}"

    if (( ! DRY_RUN )); then save_state; fi     # early, so an interrupted run can still be uninstalled
    CHANGES=0
    step "Certificates"
    locate_ca      # again, now that openssl is certainly installed
    setup_certificates "$SERVER"
    STATE[PKI_DIR]="$PKI_DIR"

    step "VPN settings"
    put_file "$(render_ipsec_conf "$SERVER" "$SUBNET" "$DNS" "$IKE" "$ESP" "$BLOCK_IPV6")" "$IPSEC_CONF" 644
    write_secrets
    vpn_changes=$CHANGES
    if (( ! DRY_RUN )); then success "$IPSEC_CONF and $IPSEC_SECRETS are up to date."; fi

    step "Firewall"
    setup_firewall
    save_state

    step "Service"
    if other_service_enabled; then
        warn "Turning off strongswan.service, which can't run next to strongswan-starter."
        run systemctl disable --now strongswan.service
    fi
    if (( vpn_changes == 0 )) && vpn_loaded; then
        info "Nothing changed, so the VPN keeps running without a restart."
    else
        restart_vpn
    fi

    step "Client files"
    write_exports
    end_changes
    if (( DRY_RUN )); then
        echo ""
        info "Dry run: nothing was changed."
        return 0
    fi
    install_summary
}

install_summary() {
    local line
    echo ""
    printf '%s%s✓ VPN setup complete%s\n\n' "$GREEN" "$BOLD" "$RESET"
    field "Server" "$SERVER"
    field "Users" "$(read_secrets | secrets_list | tr '\n' ' ')"
    field "Files" "$EXPORT_DIR"
    if (( ${#GENERATED[@]} )); then
        printf '\n  Generated passwords (shown only now):\n'
        for line in "${GENERATED[@]}"; do printf '    %s\n' "$line"; done
    fi
    cat <<EOF

  Next: copy the files from $EXPORT_DIR to your devices
  and follow docs/clients.md.

  Users  : sudo bash setup-vpn.sh user add NAME
  Check  : sudo bash setup-vpn.sh status
  Logs   : sudo journalctl -u strongswan-starter -f
EOF
}

# ── user ───────────────────────────────────────────────────────
require_installed() { is_installed || die "The VPN isn't set up on this server yet. Run: sudo bash setup-vpn.sh"; }

choose_password() { # sets PASSWORD for TARGET
    local problem
    if (( GENERATE )); then
        PASSWORD=$(generate_password)
    elif (( PASSWORD_STDIN )); then
        IFS= read -r PASSWORD || [[ -n "$PASSWORD" ]] || die "No password on standard input."
        problem=$(password_problem "$PASSWORD")
        [[ -z "$problem" ]] || die "$problem"
        warn_short_password "$TARGET" "$PASSWORD"
    elif (( ASSUME_YES )); then
        die "Use --generate or --password-stdin with --yes."
    else
        ask_password "$TARGET"
    fi
}

cmd_user() {
    local content exists=0
    require_installed
    if [[ "$ACTION" == list ]]; then
        read_secrets | secrets_list
        return 0
    fi
    if read_secrets | secrets_has "$TARGET"; then exists=1; fi
    case "$ACTION" in
        add)
            valid_username "$TARGET" || die "Not a valid username. Use letters, digits and . _ @ - and start with a letter or digit."
            (( ! exists )) || die "User $TARGET already exists. Change the password with: user passwd $TARGET"
            choose_password
            content=$(read_secrets | secrets_set "$TARGET" "$PASSWORD")
            ;;
        passwd)
            (( exists )) || die "There is no user $TARGET."
            choose_password
            content=$(read_secrets | secrets_set "$TARGET" "$PASSWORD")
            ;;
        remove)
            (( exists )) || die "There is no user $TARGET."
            content=$(read_secrets | secrets_unset "$TARGET")
            ;;
    esac
    put_file "$content" "$IPSEC_SECRETS" 600
    reload_secrets
    # Changing the secret alone would leave someone who is connected online.
    if [[ "$ACTION" != add ]]; then end_sessions "$TARGET"; fi
    if [[ "$ACTION" == remove ]]; then remove_file "$(profile_path "$TARGET")"; fi
    write_exports
    if (( DRY_RUN )); then info "Dry run: nothing was changed."; return 0; fi
    case "$ACTION" in
        add)    success "Added $TARGET." ;;
        passwd) success "Changed the password of $TARGET." ;;
        remove) success "Removed $TARGET." ;;
    esac
    if (( GENERATE )) && [[ "$ACTION" != remove ]]; then
        printf '  Password for %s (shown only now): %s\n' "$TARGET" "$PASSWORD"
    fi
}

# ── status ─────────────────────────────────────────────────────
check() { # check LABEL GOOD(1/0) TEXT
    if (( $2 )); then
        printf '  %s✓%s %-22s %s\n' "$GREEN" "$RESET" "$1" "$3"
    else
        printf '  %s✗%s %-22s %s\n' "$RED" "$RESET" "$1" "$3"
        PROBLEMS=$(( PROBLEMS + 1 ))
    fi
}

check_cert() { # check_cert LABEL FILE
    local days
    if days=$(cert_days_left "$2"); then
        check "$1" "$(( days >= RENEW_BEFORE_DAYS ))" "$( (( days < 0 )) && echo "expired" || echo "expires in $days days")"
    else
        check "$1" 0 "missing or unreadable: $2"
    fi
}

cmd_status() {
    local server subnet value ufw_rules clients
    PROBLEMS=0
    require_installed
    load_state
    server=$(conf_get leftid)
    server="${server#@}"
    subnet=$(conf_get rightsourceip)
    subnet="${subnet%%,*}"
    field "Server" "$server"
    field "Subnet" "$subnet"
    field "Users" "$(read_secrets | secrets_list | wc -l)"
    echo ""
    if service_active; then check "Service" 1 "running"; else check "Service" 0 "not running. Try: journalctl -u strongswan-starter"; fi
    if conn_loaded; then
        check "Connection" 1 "loaded"
    else
        check "Connection" 0 "$CONN_NAME is not loaded"
    fi
    value=$(sysctl -n net.ipv4.ip_forward 2>/dev/null || true)
    check "IP forwarding" "$(( ${value:-0} == 1 ))" "net.ipv4.ip_forward = ${value:-unknown}"
    ufw_rules=$(ufw status 2>/dev/null || true)
    if [[ "$ufw_rules" == *"Status: active"* ]]; then
        check "Firewall" 1 "ufw is on"
        for value in 500 4500; do
            if grep -Eq "(^|[ ,])$value(,[0-9,]+)?/udp +ALLOW" <<< "$ufw_rules"; then
                check "Port $value/udp" 1 "open"
            else
                check "Port $value/udp" 0 "not open in ufw"
            fi
        done
    else
        check "Firewall" 0 "ufw is off, so clients get no internet access after a restart"
    fi
    if [[ -f "$BEFORE_RULES" ]] && grep -Fq -- "-s $subnet " "$BEFORE_RULES" && grep -q -- "-j MASQUERADE" "$BEFORE_RULES"; then
        check "Client routing" 1 "rules for $subnet are in place"
    else
        check "Client routing" 0 "no rules for $subnet in $BEFORE_RULES"
    fi
    check_cert "Server certificate" "$ACTIVE_CERT"
    if [[ -s "$ACTIVE_CERT" ]]; then
        if cert_covers "$ACTIVE_CERT" "$server"; then
            check "Certificate address" 1 "matches $server"
        else
            check "Certificate address" 0 "is not valid for $server"
        fi
    fi
    check_cert "Authority" "$ACTIVE_CA"
    locate_ca
    if [[ -n "$CA_KEY" ]]; then
        printf '\n  Note: the authority key is on this server (%s).\n  Keep a copy somewhere safe and delete it here if you want to be careful.\n' "$CA_KEY"
    fi
    clients=$(connected_clients)
    printf '\n  Connected now: %s\n' "${clients:-nobody}"
    (( PROBLEMS == 0 )) || { printf '\n'; warn "$PROBLEMS problem(s) found."; return 1; }
}

# ── renew-cert, export, uninstall ──────────────────────────────
cmd_renew_cert() {
    local server
    require_installed
    load_state
    server=$(conf_get leftid)
    server="${server#@}"
    locate_ca
    [[ -n "$CA_CERT" ]] || die "No certificate authority found on this server."
    (( $(cert_days_left "$CA_CERT") > 0 )) || die "The certificate authority has expired. Start a new one with: install --new-ca"
    [[ -n "$CA_KEY" ]] || die "The authority's key isn't on this server. Pass it with --ca-key FILE."
    info "This restarts the VPN, so connected clients drop and have to reconnect."
    if (( ! DRY_RUN )); then confirm "Renew the certificate for $server?" || { info "Aborted."; exit 0; }; fi
    begin_changes
    issue_server_cert "$server"
    restart_vpn
    end_changes
    if (( DRY_RUN )); then info "Dry run: nothing was changed."; else success "Done. Devices need no changes."; fi
}

cmd_export() {
    require_installed
    write_exports
}

cmd_uninstall() {
    local original="$BACKUP_ROOT/original" content rule package remove=()
    load_state
    if [[ ! -f "$STATE_FILE" ]]; then
        require_installed
        STATE[ADOPTED]=yes
        STATE[UFW_RULES]="500/udp 4500/udp"
    fi
    warn "This stops the VPN, removes its users and settings, and restores what was there before."
    if (( ! DRY_RUN )); then confirm "Uninstall the VPN?" N || { info "Aborted."; exit 0; }; fi
    locate_ca
    begin_changes
    if (( ! DRY_RUN )); then
        save_original
        FIREWALL_TOUCHED=1 SERVICE_TOUCHED=1
    fi

    step "Service"
    run systemctl disable --now strongswan-starter

    step "Firewall"
    clear_live_rules
    if [[ -f "$BEFORE_RULES" ]]; then
        content=$(strip_blocks < "$BEFORE_RULES") || die "$BEFORE_RULES has a \"$BLOCK_BEGIN\" line without its end line. Fix it by hand first."
        put_file "$content" "$BEFORE_RULES"
    fi
    if [[ -f "$SYSCTL_UFW" ]]; then
        content=$(strip_blocks < "$SYSCTL_UFW") || die "$SYSCTL_UFW has a \"$BLOCK_BEGIN\" line without its end line. Fix it by hand first."
        put_file "$content" "$SYSCTL_UFW"
    fi
    if [[ "${STATE[IP_FORWARD_WAS]:-}" == 0 ]]; then run sysctl -q -w net.ipv4.ip_forward=0; fi
    if command -v ufw >/dev/null; then
        for rule in ${STATE[UFW_RULES]:-}; do
            run ufw delete allow "$rule" || warn "Could not remove the ufw rule for $rule."
        done
        if [[ "${STATE[UFW_WAS_ACTIVE]:-}" == no ]]; then
            run ufw --force disable
        elif ufw_active; then
            run ufw reload
        fi
    fi

    step "Settings"
    restore_files "$original" "$IPSEC_CONF" "$IPSEC_SECRETS" "$ACTIVE_CA" "$ACTIVE_CERT" "$ACTIVE_KEY"
    if [[ "${STATE[SERVICE_WAS]:-}" == active ]]; then run systemctl enable --now strongswan-starter; fi
    if [[ "${STATE[OTHER_SERVICE_WAS]:-}" == enabled ]]; then run systemctl enable --now strongswan.service; fi
    for rule in "$EXPORT_DIR"/{ca-cert.pem,ca-cert.crt,vpn-info.txt,windows-setup.ps1} "$EXPORT_DIR"/*.mobileconfig; do
        remove_file "$rule"
    done
    if [[ -d "$EXPORT_DIR" ]]; then run rmdir "$EXPORT_DIR" 2>/dev/null || true; fi
    remove_file "$STATE_FILE"
    end_changes
    if (( ! DRY_RUN )); then mv "$original" "$RUN_BACKUP/original"; fi

    for package in ${STATE[NEW_PACKAGES]:-}; do
        case "$package" in
            *strongswan* | libcharon*) remove+=("$package") ;;
        esac
    done
    if (( ${#remove[@]} )); then
        if (( REMOVE_PACKAGES )); then
            step "Packages"
            run apt-get remove -y -qq "${remove[@]}"
        else
            info "The packages stay installed. To remove them: sudo apt remove ${remove[*]}"
        fi
    fi
    echo ""
    if (( DRY_RUN )); then info "Dry run: nothing was changed."; return 0; fi
    success "The VPN is uninstalled."
    info "Kept: the last settings in $RUN_BACKUP"
    if [[ -d "$PKI_DIR" ]]; then info "Kept: the certificate authority in $PKI_DIR. A later install uses it again. Delete the folder if you don't want that."; fi
    if [[ "${STATE[ADOPTED]:-}" == yes ]]; then
        info "This VPN was set up by version 1, which kept no record of the firewall before it. ufw and IP forwarding are left on."
    fi
}

# ── Command line ───────────────────────────────────────────────
usage_error() { die "$* (see --help)"; }

parse_args() {
    local words=()
    reset_options
    while (( $# )); do
        case "$1" in
            --server | --subnet | --dns | --interface | --ssh-port | --user | --users-file | --ca-key)
                [[ $# -ge 2 && -n "$2" ]] || usage_error "$1 needs a value"
                ;;
        esac
        case "$1" in
            --server)            valid_server "$2" || usage_error "Not a valid IP address or hostname: $2"
                                 OPT_SERVER="$2"; shift ;;
            --subnet)            OPT_SUBNET=$(normalize_subnet "$2") || usage_error "Not a valid IPv4 subnet between /8 and /30: $2"
                                 shift ;;
            --dns)               valid_dns "$2" || usage_error "Not a valid comma-separated list of DNS addresses: $2"
                                 OPT_DNS="$2"; shift ;;
            --interface)         valid_interface "$2" || usage_error "Not a valid interface name: $2"
                                 OPT_NIC="$2"; shift ;;
            --ssh-port)          valid_port "$2" || usage_error "Not a valid port: $2"
                                 OPT_SSH_PORTS+=("$2"); shift ;;
            --user)              valid_username "$2" || usage_error "Not a valid username: $2"
                                 OPT_USERS+=("$2"); shift ;;
            --users-file)        OPT_USERS_FILE="$2"; shift ;;
            --ca-key)            OPT_CA_KEY="$2"; shift ;;
            --modern-crypto)     OPT_CRYPTO=modern ;;
            --compatible-crypto) OPT_CRYPTO=compatible ;;
            --block-ipv6)        OPT_BLOCK_IPV6=1 ;;
            --allow-ipv6)        OPT_BLOCK_IPV6=0 ;;
            --new-ca)            NEW_CA=1 ;;
            --replace-config)    REPLACE_CONFIG=1 ;;
            --password-stdin)    PASSWORD_STDIN=1 ;;
            --generate)          GENERATE=1 ;;
            --remove-packages)   REMOVE_PACKAGES=1 ;;
            -y | --yes)          ASSUME_YES=1 ;;
            -n | --dry-run)      DRY_RUN=1 ;;
            -h | --help)         COMMAND=help; return 0 ;;
            -V | --version)      COMMAND=version; return 0 ;;
            -*)                  usage_error "Unknown option: $1" ;;
            *)                   words+=("$1") ;;
        esac
        shift
    done
    COMMAND="${words[0]:-install}"
    case "$COMMAND" in
        user)
            ACTION="${words[1]:-}" TARGET="${words[2]:-}"
            case "$ACTION" in
                list) (( ${#words[@]} == 2 )) || usage_error "user list takes no name" ;;
                add | passwd | remove) [[ ${#words[@]} -eq 3 && -n "$TARGET" ]] || usage_error "user $ACTION needs one name" ;;
                *) usage_error "Use: user list, add, passwd or remove" ;;
            esac
            ;;
        install | status | renew-cert | export | uninstall | help)
            (( ${#words[@]} <= 1 )) || usage_error "Unexpected argument: ${words[1]}"
            ;;
        *) usage_error "Unknown command: $COMMAND" ;;
    esac
}

require_root() { [[ "$EUID" -eq 0 ]] || die "Please run as root: sudo bash setup-vpn.sh"; }

# Stops two runs from editing the same files at once.
take_lock() {
    command -v flock >/dev/null && [[ -d "${LOCK_FILE%/*}" ]] || return 0
    exec 9> "$LOCK_FILE"
    flock -n 9 || die "Another setup-vpn.sh is running."
}

reset_run() {
    RUN_ID="$(date +%Y%m%d-%H%M%S)-$$"
    RUN_BACKUP="" NEW_PACKAGES="" PASSWORD=""
    NEW_NAMES=() NEW_PASSWORDS=() OLD_NAMES=() GENERATED=() SSH_PORTS=()
    CA_CERT="" CA_KEY="" PKI_DIR="" CA_PENDING=0 PKI_MOVED=0
    CHANGES=0 CHANGING=0 ORIGINAL_CREATED=0 FIREWALL_TOUCHED=0 SERVICE_TOUCHED=0
    UFW_ACTIVE_BEFORE=0 SERVICE_ACTIVE_BEFORE=0
}

main() {
    parse_args "$@"
    case "$COMMAND" in
        help)    usage; return 0 ;;
        version) echo "setup-vpn.sh $VERSION"; return 0 ;;
    esac
    require_root
    umask 077
    reset_run
    if (( ! DRY_RUN )); then take_lock; fi
    case "$COMMAND" in
        install)    cmd_install ;;
        user)       cmd_user ;;
        status)     cmd_status ;;
        renew-cert) cmd_renew_cert ;;
        export)     cmd_export ;;
        uninstall)  cmd_uninstall ;;
    esac
}

set_colors
reset_options
init_paths ""

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    set -euo pipefail
    shopt -s inherit_errexit
    export LC_ALL=C      # predictable command output and ASCII-only validation
    main "$@"
fi
