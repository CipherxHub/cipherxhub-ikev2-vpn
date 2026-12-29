#!/bin/bash
# Tests for setup-vpn.sh. They run as a normal user in temporary directories,
# with stand-ins for every system command. Usage: bash tests/run.sh [NAME...]
# shellcheck disable=SC2016  # literal $ and ` in test data are intended
set -uo pipefail
export LC_ALL=C

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SCRIPT="$HERE/../setup-vpn.sh"
WORK=$(mktemp -d)
trap 'rm -r "${WORK:?}"' EXIT
MODES_WORK=1
case "$(uname -s)" in MINGW* | MSYS* | CYGWIN*) MODES_WORK=0 ;; esac

# shellcheck source=setup-vpn.sh
source "$SCRIPT"

# ── Harness ────────────────────────────────────────────────────
fail()     { printf '    %s\n' "$*"; exit 1; }
eq()       { [[ "$1" == "$2" ]] || fail "expected: $2"$'\n'"    got:      $1"; }
contains() { [[ "$1" == *"$2"* ]] || fail "missing: $2"$'\n'"    in: $1"; }
lacks()    { [[ "$1" != *"$2"* ]] || fail "should not contain: $2"; }
yes()      { "$@" || fail "should succeed: $*"; }
no()       { if "$@"; then fail "should fail: $*"; fi; }

# A fresh fake server in $ROOT, with the stubs first in PATH.
new_server() {
    ROOT=$(mktemp -d "$WORK/server.XXXXXX")
    export STUB_DIR="$ROOT/stub" HOME="$ROOT/root" PATH="$WORK/bin:$PATH"
    unset SUDO_USER SSH_CONNECTION
    mkdir -p "$STUB_DIR" "$ROOT"/etc/{ufw,ipsec.d/{cacerts,certs,private}} "$ROOT/root" "$ROOT/run" "$ROOT/proc/net"
    echo "default via 192.0.2.1 dev eth0 proto dhcp metric 100" > "$STUB_DIR/route"
    echo "port 22" > "$STUB_DIR/sshd"
    echo "# default" > "$ROOT/etc/ipsec.conf"
    echo "# default secrets" > "$ROOT/etc/ipsec.secrets"
    echo "net/ipv4/conf/all/accept_redirects=0" > "$ROOT/etc/ufw/sysctl.conf"
    cat > "$ROOT/etc/ufw/before.rules" <<'RULES'
# rules.before
*filter
:ufw-before-input - [0:0]
:ufw-before-forward - [0:0]
-A ufw-before-input -i lo -j ACCEPT

# don't delete the 'COMMIT' line or these rules won't be processed
COMMIT
RULES
    init_paths "$ROOT"
}

# The files version 1 left behind, including its certificates.
new_v1_server() {
    local pki_dir
    new_server
    pki_dir="$ROOT/root/pki"
    mkdir -p "$pki_dir"/{cacerts,certs,private}
    pki --gen > "$pki_dir/private/ca-key.pem"
    pki --self --in "$pki_dir/private/ca-key.pem" --lifetime 3650 --dn "CN=VPN root CA" > "$pki_dir/cacerts/ca-cert.pem"
    pki --gen > "$pki_dir/private/server-key.pem"
    pki --pub --in "$pki_dir/private/server-key.pem" | pki --issue --lifetime 1825 \
        --cacert "$pki_dir/cacerts/ca-cert.pem" --cakey "$pki_dir/private/ca-key.pem" \
        --dn "CN=203.0.113.10" --san "@203.0.113.10" --san 203.0.113.10 > "$pki_dir/certs/server-cert.pem"
    cp -R "$pki_dir"/* "$IPSEC_D/"
    mv "$IPSEC_CONF" "$IPSEC_CONF.original"
    cat > "$IPSEC_CONF" <<V1
config setup
    uniqueids=no

conn ikev2-vpn
    auto=add
    left=%any
    leftid=203.0.113.10
    leftcert=server-cert.pem
    leftsubnet=0.0.0.0/0
    right=%any
    rightsourceip=10.10.10.0/24
    rightdns=8.8.8.8,8.8.4.4
    ike=$IKE_V1
    esp=$ESP_V1
V1
    printf ': RSA "server-key.pem"\nalice : EAP "alice password"\nbob : EAP "bob password"\n\n' > "$IPSEC_SECRETS"
    cat > "$BEFORE_RULES" <<'RULES'
# rules.before
# CipherxHub VPN NAT Rules — auto-generated
*nat
:POSTROUTING ACCEPT [0:0]
-A POSTROUTING -s 10.10.10.0/24 -o eth0 -m policy --dir out --pol ipsec -j ACCEPT
-A POSTROUTING -s 10.10.10.0/24 -o eth0 -j MASQUERADE
COMMIT

*mangle
:FORWARD ACCEPT [0:0]
-A FORWARD -m policy --dir in --pol ipsec -s 10.10.10.0/24 -o eth0 -p tcp -m tcp --tcp-flags SYN,RST SYN -m tcpmss --mss 1361:1536 -j TCPMSS --set-mss 1360
COMMIT

*filter
:ufw-before-input - [0:0]
:ufw-before-forward - [0:0]
-A ufw-before-input -i lo -j ACCEPT

# don't delete the 'COMMIT' line or these rules won't be processed
# CipherxHub VPN forward rules
-A ufw-before-forward -m policy --dir in  --pol ipsec --proto esp -s 10.10.10.0/24 -j ACCEPT
-A ufw-before-forward -m policy --dir out --pol ipsec --proto esp -d 10.10.10.0/24 -j ACCEPT
COMMIT
RULES
    # Two reloads of version 1's rules are live.
    cat > "$STUB_DIR/live" <<'LIVE'
nat -D POSTROUTING -s 10.10.10.0/24 -o eth0 -m policy --dir out --pol ipsec -j ACCEPT
nat -D POSTROUTING -s 10.10.10.0/24 -o eth0 -j MASQUERADE
nat -D POSTROUTING -s 10.10.10.0/24 -o eth0 -m policy --dir out --pol ipsec -j ACCEPT
nat -D POSTROUTING -s 10.10.10.0/24 -o eth0 -j MASQUERADE
LIVE
    touch "$STUB_DIR/ufw-active" "$STUB_DIR/service-active"
}

# Runs the script as its own process, as root would, on the fake server.
# Sets OUT and STATUS.
vpn() {
    OUT=$(bash -c '
        source "$1"; init_paths "$2"; shift 2
        require_root() { :; }
        set -euo pipefail; shopt -s inherit_errexit
        main "$@"' _ "$SCRIPT" "$ROOT" "$@" 2>&1)
    STATUS=$?
}
ok()    { vpn "$@"; (( STATUS == 0 )) || fail "failed ($STATUS): $*"$'\n'"$OUT"; }
bad()   { vpn "$@"; (( STATUS != 0 )) || fail "should have failed: $*"; }
calls() { cat "$STUB_DIR/calls" 2>/dev/null; }
# Checksums of everything on the fake server, except the stubs' own files and the
# script's lock file, which it only creates where flock exists.
snapshot() { (cd "$ROOT" && find . -path ./stub -prune -o -type f ! -path ./run/cipherxhub-vpn.lock -print0 | sort -z | xargs -0 sha256sum); }

# ── Validation ─────────────────────────────────────────────────
test_validation() {
    local value
    for value in 1.2.3.4 0.0.0.0 255.255.255.255; do yes valid_ipv4 "$value"; done
    for value in 256.1.1.1 1.2.3 1.2.3.4.5 01.2.3.4 a.b.c.d ""; do no valid_ipv4 "$value"; done
    for value in 2001:db8::1 ::1 fe80:: 1:2:3:4:5:6:7:8; do yes valid_ipv6 "$value"; done
    for value in 1:2:3 :::1 1::2::3 12345::1 1:2:3:4:5:6:7:8:9 1:2:3:4:5:6:7: :1:2:3:4:5:6:7 zz::1; do no valid_ipv6 "$value"; done
    for value in vpn.example.com localhost a-b.example.com; do yes valid_server "$value"; done
    for value in 999.1.1.1 -a.example.com "a b" 'a,CN=evil' $'a\nb' 'a"b' ""; do no valid_server "$value"; done
    for value in alice a.b-c_d alice@example.com 1user; do yes valid_username "$value"; done
    for value in "" .alice "al ice" "a:b" 'a"b' $'a\nb' "a/b" "#a"; do no valid_username "$value"; done
    for value in eth0 ens5 eth0.100 wg-test_1; do yes valid_interface "$value"; done
    for value in "" "eth0 -j ACCEPT" abcdefghijklmnopq "-o"; do no valid_interface "$value"; done
    for value in 1.1.1.1 1.1.1.1,2606:4700:4700::1111; do yes valid_dns "$value"; done
    for value in "" "1.1.1.1," ",1.1.1.1" "1.1.1.1,,8.8.8.8" "1.1.1.1 8.8.8.8" dns.example.com; do no valid_dns "$value"; done
    for value in 22 65535; do yes valid_port "$value"; done
    for value in 0 65536 022 a ""; do no valid_port "$value"; done
}

test_subnets() {
    eq "$(normalize_subnet 10.10.10.0/24)" 10.10.10.0/24
    eq "$(normalize_subnet 10.10.10.77/24)" 10.10.10.0/24
    eq "$(normalize_subnet 192.168.200.200/28)" 192.168.200.192/28
    local value
    for value in 10.0.0.0 10.0.0.0/7 10.0.0.0/31 10.0.0.0/024 10.0.0/24 "10.0.0.0/24 -j ACCEPT"; do
        no normalize_subnet "$value"
    done
    yes subnet_contains 10.10.0.0/16 10.10.200.1
    no subnet_contains 10.10.0.0/16 10.11.0.1
    yes is_private_subnet 172.31.0.0/24
    no is_private_subnet 172.32.0.0/24
}

test_password_rules() {
    eq "$(password_problem 'a b"\n$x')" ""
    contains "$(password_problem '')" "empty"
    contains "$(password_problem $'tab\there')" "ASCII"
    contains "$(password_problem 'pässword')" "ASCII"
    local one two
    one=$(generate_password) two=$(generate_password)
    eq "${#one}" 20
    [[ "$one" != "$two" ]] || fail "generated the same password twice"
}

test_arguments() {
    local args
    for args in "--server" "--server a,b" "--subnet 1.2.3.4" "--bogus" "bogus" "user" "user add" "user list x" "status x" "--ssh-port 99999" "--user a:b"; do
        # shellcheck disable=SC2086
        no eval "( parse_args $args ) >/dev/null 2>&1"
    done
    parse_args --yes user passwd alice --generate
    eq "$COMMAND/$ACTION/$TARGET/$ASSUME_YES/$GENERATE" user/passwd/alice/1/1
    parse_args
    eq "$COMMAND/$ASSUME_YES" install/0
    contains "$(bash "$SCRIPT" --help)" "Usage:"
    contains "$(bash "$SCRIPT" --version)" "$VERSION"
}

# ── Rendering ──────────────────────────────────────────────────
test_ipsec_conf() {
    new_server
    render_ipsec_conf vpn.example.com 10.9.0.0/24 1.1.1.1 "$IKE_COMPAT" "$ESP_COMPAT" 0 > "$IPSEC_CONF"
    eq "$(conf_get leftid)" vpn.example.com
    eq "$(conf_get rightsourceip)" 10.9.0.0/24
    eq "$(conf_get leftsubnet)" 0.0.0.0/0
    eq "$(conf_get ike)" "$IKE_COMPAT"
    eq "$(conf_get charondebug)" ""
    eq "$(foreign_conns)" ""
    printf '\nconn office\n    leftid=other\n    leftcert=other.pem\n' >> "$IPSEC_CONF"
    eq "$(foreign_conns)" office
    eq "$(conf_get leftid)" vpn.example.com
    contains "$(render_ipsec_conf a 10.9.0.0/24 1.1.1.1 x y 1)" "leftsubnet=0.0.0.0/0,::/0"
}

test_crypto_modes() {
    # Needed by Windows as set up in Settings, by Apple devices, and by our Windows script.
    contains ",$IKE_COMPAT," ",aes256-sha1-modp1024,"
    contains ",$ESP_COMPAT," ",aes256-sha1,"
    contains ",$IKE_COMPAT," ",aes256-sha256-modp2048,"
    contains ",$IKE_MODERN," ",aes256-sha256-modp2048,"
    contains ",$ESP_MODERN," ",aes256-sha256,"
    lacks "$IKE_MODERN$ESP_MODERN" sha1
    lacks "$IKE_MODERN" modp1024
    eq "${IKE_MODERN: -1}${ESP_MODERN: -1}" '!!'

    reset_options
    resolve_crypto "" "";                     eq "$CRYPTO" compatible
    resolve_crypto "$IKE_V1" "$ESP_V1";       eq "$CRYPTO/$IKE" "compatible/$IKE_COMPAT"
    resolve_crypto "$IKE_MODERN" "$ESP_MODERN"; eq "$CRYPTO" modern
    resolve_crypto "mine!" "$ESP_V1";         eq "$CRYPTO/$IKE/$ESP" "custom/mine!/$ESP_V1"
    OPT_CRYPTO=modern
    resolve_crypto "mine!" "$ESP_V1";         eq "$CRYPTO/$IKE" "modern/$IKE_MODERN"
}

test_before_rules() {
    local original rendered expected
    new_server
    original=$(cat "$BEFORE_RULES")
    rendered=$(render_before_rules 10.10.10.0/24 eth0 < "$BEFORE_RULES")
    contains "$rendered" "-A $NAT_CHAIN -s 10.10.10.0/24 -o eth0 -j MASQUERADE"
    eq "$(printf '%s\n' "$rendered" | strip_blocks)" "$original"
    eq "$(printf '%s\n' "$rendered" | strip_blocks | render_before_rules 10.10.10.0/24 eth0)" "$rendered"
    # Every table ends in COMMIT, and the forward rules are inside *filter.
    eq "$(grep -c '^\*' <<< "$rendered")" "$(grep -c '^COMMIT' <<< "$rendered")"
    expected=$(printf '%s\nCOMMIT' "$BLOCK_END")
    contains "$rendered" "$expected"

    # A table after *filter must not receive the forward rules.
    rendered=$(printf '%s\n*nat\n-A POSTROUTING -j ACCEPT\nCOMMIT\n' "$original" | render_before_rules 10.10.10.0/24 eth0)
    eq "$(tail -n 3 <<< "$rendered")" $'*nat\n-A POSTROUTING -j ACCEPT\nCOMMIT'

    no eval 'echo "# no tables" | render_before_rules 10.10.10.0/24 eth0 >/dev/null'
    no eval 'printf "%s\nrule\n" "$BLOCK_BEGIN" | strip_blocks >/dev/null'
}

test_v1_rules_are_removed() {
    local original
    new_server
    original=$(cat "$BEFORE_RULES")
    new_v1_server
    eq "$(strip_blocks < "$BEFORE_RULES")" "$original"
    eq "$(live_rules < "$BEFORE_RULES" | wc -l | tr -d ' ')" 3
}

test_sysctl() {
    local once
    new_server
    once=$(render_sysctl < "$SYSCTL_UFW")
    contains "$once" "net/ipv4/ip_forward=1"
    eq "$(grep -c accept_redirects <<< "$once")" 1
    eq "$(render_sysctl <<< "$once")" "$once"
    eq "$(strip_blocks <<< "$once")" "$(cat "$SYSCTL_UFW")"
}

test_interface_detection() {
    new_server
    eq "$(default_interface)" eth0
    echo "default dev ppp0 scope link" > "$STUB_DIR/route"
    eq "$(default_interface)" ppp0
    printf 'default via 192.0.2.1 dev ens5\ndefault via 192.0.2.1 dev ens6 metric 200\n' > "$STUB_DIR/route"
    eq "$(default_interface)" ens5
}

test_ssh_port_detection() {
    new_server
    echo "port 2222" > "$STUB_DIR/sshd"
    cat > "$STUB_DIR/ss" <<'SS'
LISTEN 0 128 0.0.0.0:2200 0.0.0.0:* users:(("sshd",pid=1,fd=3))
LISTEN 0 128 [::]:2200 [::]:* users:(("sshd",pid=1,fd=4))
LISTEN 0 128 127.0.0.1:6010 0.0.0.0:* users:(("sshd",pid=2,fd=3))
LISTEN 0 511 0.0.0.0:80 0.0.0.0:* users:(("nginx",pid=3,fd=3))
SS
    eq "$(detect_ssh_ports | tr '\n' ' ')" "2200 2222 "
    ok install --yes --user alice
    contains "$(calls)" "ufw allow 2200/tcp"
    contains "$(calls)" "ufw allow 2222/tcp"
    lacks "$(calls)" "ufw allow 6010/tcp"
    contains "$OUT" "80 (nginx)"
}

# ── Users file ─────────────────────────────────────────────────
test_secrets_editing() {
    local file changed
    file=$': RSA "server-key.pem"\n# note\nalice : EAP "one"\nother : PSK "keep"\nBob : EAP "two : EAP x"'
    eq "$(secrets_list <<< "$file" | tr '\n' ' ')" "alice Bob "
    yes secrets_has bob <<< "$file"
    no secrets_has other <<< "$file"
    no secrets_has "a.*" <<< "$file"

    changed=$(printf '%s\n' "$file" | secrets_set alice 'back\nslash $HOME `x`')
    contains "$changed" 'alice : EAP "back\nslash $HOME `x`"'
    eq "$(printf '%s\n' "$changed" | secrets_set alice one)" "$file"

    changed=$(printf '%s\n' "$file" | secrets_set carol 'say "hi"')
    contains "$changed" "carol : EAP 0s$(printf 'say "hi"' | base64)"
    eq "$(printf '%s\n' "$changed" | secrets_unset CAROL)" "$file"
    eq "$(printf '%s\n' "$file" | secrets_unset alic)" "$file"

    eq "$(secrets_add_key <<< "$file")" "$file"
    eq "$(printf '' | secrets_add_key)" "$SERVER_KEY_LINE"
}

# ── Whole runs on a fake server ────────────────────────────────
test_install() {
    local first ca
    new_server
    printf '# team\nalice:pass:word with spaces\r\nbob:say "hi" to them\n' > "$ROOT/users"
    chmod 600 "$ROOT/users"
    ok install --yes --server vpn.example.com --users-file "$ROOT/users"
    lacks "$OUT" "pass:word"
    contains "$(cat "$IPSEC_SECRETS")" 'alice : EAP "pass:word with spaces"'
    contains "$(cat "$IPSEC_SECRETS")" "# default secrets"
    lacks "$(calls)" "pass:word"
    contains "$(calls)" "ufw --force enable"
    contains "$(calls)" "systemctl restart strongswan-starter"
    [[ ! -e "$IPSEC_D/private/ca-key.pem" ]] || fail "the CA key was copied to ipsec.d"
    yes key_matches_cert "$ACTIVE_KEY" "$ACTIVE_CERT"
    yes cert_covers "$ACTIVE_CERT" vpn.example.com
    if (( MODES_WORK )); then
        eq "$(stat -c %a "$IPSEC_SECRETS" "$ACTIVE_KEY" "$ROOT/root/pki" "$ROOT/root/pki/private/ca-key.pem" "$IPSEC_CONF" | tr '\n' ' ')" "600 600 700 600 644 "
    fi

    # A second run keeps everything and doesn't restart anything.
    first=$(snapshot | grep -v var/backups)
    ca=$(cat "$ACTIVE_CA")
    : > "$STUB_DIR/calls"
    ok install --yes
    eq "$(snapshot | grep -v var/backups)" "$first"
    eq "$(cat "$ACTIVE_CA")" "$ca"
    lacks "$(calls)" "restart"
    lacks "$(calls)" "ufw reload"
    lacks "$(calls)" "ufw allow"

    # A new subnet replaces the old rules instead of adding to them.
    ok install --yes --subnet 10.20.0.0/24 --modern-crypto
    lacks "$(cat "$BEFORE_RULES")" "10.10.10.0/24"
    eq "$(grep -c MASQUERADE "$BEFORE_RULES")" 1
    contains "$(calls)" "ufw reload"
    eq "$(conf_get ike)" "$IKE_MODERN"
    eq "$(cat "$ACTIVE_CA")" "$ca"
}

test_interactive_install() {
    new_server
    OUT=$(printf '%s\n' Y 1 'bad name' alice secret-password-1 secret-password-1 '' Y | bash -c '
        source "$1"; init_paths "$2"; require_root() { :; }
        set -euo pipefail; shopt -s inherit_errexit; main' _ "$SCRIPT" "$ROOT" 2>&1) || fail "$OUT"
    contains "$(cat "$IPSEC_SECRETS")" 'alice : EAP "secret-password-1"'
    eq "$(conf_get leftid)" 203.0.113.10
    lacks "$OUT" secret-password-1
}

test_upgrade_from_v1() {
    local ca cert
    new_v1_server
    ca=$(cat "$ACTIVE_CA") cert=$(cat "$ACTIVE_CERT")
    ok install --yes
    eq "$(cat "$ACTIVE_CA")" "$ca"
    eq "$(cat "$ACTIVE_CERT")" "$cert"
    eq "$(read_secrets | secrets_list | tr '\n' ' ')" "alice bob "
    contains "$(cat "$IPSEC_SECRETS")" 'alice : EAP "alice password"'
    eq "$(grep -c MASQUERADE "$BEFORE_RULES")" 1
    lacks "$(cat "$BEFORE_RULES")" "auto-generated"
    eq "$(cat "$STUB_DIR/live")" ""
    # The firewall was already on, so its SSH rules are not ours to change.
    lacks "$(calls)" "ufw allow 22/tcp"
}

test_v1_without_ca_key() {
    local before
    new_v1_server
    rm "$ROOT/root/pki/private/ca-key.pem"
    mv "$IPSEC_D/private/ca-key.pem" "$ROOT/usb-key.pem"
    ok install --yes
    before=$(snapshot)
    bad install --yes --server vpn.example.com
    contains "$OUT" "--ca-key"
    eq "$(snapshot)" "$before"
    ok install --yes --server vpn.example.com --ca-key "$ROOT/usb-key.pem"
    yes cert_covers "$ACTIVE_CERT" vpn.example.com
}

test_new_ca() {
    local ca
    new_v1_server
    ca=$(cat "$ACTIVE_CA")
    ok install --yes --new-ca
    [[ "$(cat "$ACTIVE_CA")" != "$ca" ]] || fail "the authority did not change"
    eq "$(cat "$ROOT"/root/pki.old-*/cacerts/ca-cert.pem)" "$ca"
    yes key_matches_cert "$ACTIVE_KEY" "$ACTIVE_CERT"
}

test_other_connections_are_protected() {
    local before
    new_server
    printf 'conn office\n    left=%%any\n' > "$IPSEC_CONF"
    before=$(snapshot)
    bad install --yes --user alice
    contains "$OUT" "office"
    eq "$(snapshot)" "$before"
    ok install --yes --user alice --replace-config
    contains "$(cat "$BACKUP_ROOT/original/ipsec.conf")" "conn office"
}

test_failed_install_rolls_back() {
    local files
    new_server
    touch "$STUB_DIR/service-broken"
    files=$(cat "$IPSEC_CONF" "$IPSEC_SECRETS" "$BEFORE_RULES" "$SYSCTL_UFW")
    bad install --yes --user alice
    contains "$OUT" "Putting the earlier settings back"
    eq "$(cat "$IPSEC_CONF" "$IPSEC_SECRETS" "$BEFORE_RULES" "$SYSCTL_UFW")" "$files"
    [[ ! -e "$ACTIVE_KEY" && ! -e "$STATE_FILE" && ! -e "$BACKUP_ROOT/original" ]] || fail "files were left behind"
    [[ ! -e "$STUB_DIR/ufw-active" ]] || fail "ufw was left on"

    # The same on a working server: it keeps its users and stays up.
    new_v1_server
    files=$(cat "$IPSEC_CONF" "$IPSEC_SECRETS" "$BEFORE_RULES" "$ACTIVE_CA")
    echo "ufw reload" > "$STUB_DIR/fail"
    bad install --yes --new-ca
    eq "$(cat "$IPSEC_CONF" "$IPSEC_SECRETS" "$BEFORE_RULES" "$ACTIVE_CA")" "$files"
    yes key_matches_cert "$ROOT/root/pki/private/ca-key.pem" "$ACTIVE_CA"
    [[ -e "$STUB_DIR/ufw-active" && -e "$STUB_DIR/service-active" ]] || fail "something was turned off"
}

test_failed_packages_change_nothing() {
    local before
    new_server
    touch "$STUB_DIR/packages-missing"
    echo "apt-get update -qq" > "$STUB_DIR/fail"
    before=$(snapshot)
    bad install --yes --user alice
    eq "$(snapshot)" "$before"
}

test_dry_run_changes_nothing() {
    local before
    new_server
    before=$(snapshot)
    ok install --yes --user alice --dry-run
    contains "$OUT" "would write: $IPSEC_CONF"
    contains "$OUT" "would run: ufw --force enable"
    contains "$OUT" "(contents hidden)"
    eq "$(snapshot)" "$before"

    new_v1_server
    before=$(snapshot)
    ok install --yes --new-ca --dry-run
    ok user add carol --generate --dry-run
    ok user remove alice --dry-run
    ok renew-cert --dry-run
    ok uninstall --dry-run
    eq "$(snapshot)" "$before"
    lacks "$(calls)" "restart"
    lacks "$(calls)" "ufw reload"
    lacks "$(calls)" "iptables -w"
    lacks "$OUT" "alice password"
}

test_user_commands() {
    local line
    new_v1_server
    ok user list
    eq "$OUT" $'alice\nbob'
    OUT=$(printf 'new secret one\n' | bash -c '
        source "$1"; init_paths "$2"; require_root() { :; }
        set -euo pipefail; shopt -s inherit_errexit; main user add carol --password-stdin' _ "$SCRIPT" "$ROOT" 2>&1) || fail "$OUT"
    contains "$(cat "$IPSEC_SECRETS")" 'carol : EAP "new secret one"'
    contains "$(calls)" "ipsec rereadsecrets"
    lacks "$(calls)" "restart"
    [[ -s "$EXPORT_DIR/carol.mobileconfig" ]] || fail "no profile for carol"
    bad user add Carol --generate
    bad user add "a b" --generate
    bad user remove nobody
    bad user passwd alice --yes

    printf '   ikev2-vpn[3]: Remote EAP identity: alice\n   ikev2-vpn[4]: Remote EAP identity: bob\n' > "$STUB_DIR/sessions"
    ok user passwd alice --generate
    line=$(sed -n 's/^  Password for alice.*: //p' <<< "$OUT")
    contains "$(cat "$IPSEC_SECRETS")" "alice : EAP \"$line\""
    contains "$(calls)" "ipsec down ikev2-vpn[3]"
    lacks "$(calls)" "ikev2-vpn[4]"
    ok user remove carol
    lacks "$(cat "$IPSEC_SECRETS")" carol
    [[ ! -e "$EXPORT_DIR/carol.mobileconfig" ]] || fail "the profile of carol is still there"
}

test_renew_cert() {
    local cert key ca
    new_v1_server
    cert=$(cat "$ACTIVE_CERT") key=$(cat "$ACTIVE_KEY") ca=$(cat "$ACTIVE_CA")
    ok renew-cert --yes
    [[ "$(cat "$ACTIVE_CERT")" != "$cert" ]] || fail "the certificate did not change"
    eq "$(cat "$ACTIVE_KEY")" "$key"
    eq "$(cat "$ACTIVE_CA")" "$ca"
    yes openssl verify -CAfile "$ACTIVE_CA" "$ACTIVE_CERT" >/dev/null
    contains "$(calls)" "systemctl restart strongswan-starter"
}

test_status() {
    new_v1_server
    touch "$STUB_DIR/ufw-status"
    printf '500/udp   ALLOW   Anywhere\n4500/udp   ALLOW   Anywhere\n' > "$STUB_DIR/ufw-status"
    vpn status
    eq "$STATUS" 1
    contains "$OUT" "1 problem(s)"          # the stub reports ip_forward = 0
    contains "$OUT" "expires in 18"
    contains "$OUT" "matches 203.0.113.10"
    rm "$STUB_DIR/ufw-status" "$STUB_DIR/service-active"
    vpn status
    contains "$OUT" "not open in ufw"
    contains "$OUT" "not running"
}

test_uninstall() {
    local files
    new_server
    files=$(cat "$IPSEC_CONF" "$IPSEC_SECRETS" "$BEFORE_RULES" "$SYSCTL_UFW")
    ok install --yes --user alice
    ok uninstall --yes
    eq "$(cat "$IPSEC_CONF" "$IPSEC_SECRETS" "$BEFORE_RULES" "$SYSCTL_UFW")" "$files"
    [[ ! -e "$ACTIVE_KEY" && ! -e "$STATE_FILE" && ! -e "$EXPORT_DIR" ]] || fail "files were left behind"
    [[ ! -e "$STUB_DIR/ufw-active" && ! -e "$STUB_DIR/service-active" ]] || fail "something is still on"
    contains "$(calls)" "ufw delete allow 500/udp"
    # Installing again uses the same authority.
    files=$(cat "$ROOT/root/pki/cacerts/ca-cert.pem")
    ok install --yes --user alice
    eq "$(cat "$ACTIVE_CA")" "$files"

    new_v1_server
    ok uninstall --yes
    eq "$(cat "$IPSEC_CONF")" "# default"
    lacks "$(cat "$BEFORE_RULES")" "MASQUERADE"
    [[ -e "$STUB_DIR/ufw-active" ]] || fail "ufw was turned off, though it may have been on before"
}

test_block_ipv6() {
    new_server
    bad install --yes --user alice --block-ipv6
    echo x > "$IPV6_PROC"
    ok install --yes --user alice --block-ipv6
    contains "$(conf_get rightsourceip)" ",$SINK_POOL6"
    contains "$(cat "$EXPORT_DIR/windows-setup.ps1")" "2000::/3"
    ok install --yes
    contains "$(conf_get leftsubnet)" "::/0"
    ok install --yes --allow-ipv6
    eq "$(conf_get leftsubnet)" 0.0.0.0/0
}

test_client_files() {
    local profile python
    new_v1_server
    profile=$(render_mobileconfig vpn.example.com 'a<&"b' "$ACTIVE_CA")
    contains "$profile" "a&lt;&amp;&quot;b"
    eq "$(render_mobileconfig vpn.example.com alice "$ACTIVE_CA")" "$(render_mobileconfig vpn.example.com alice "$ACTIVE_CA")"
    [[ "$(stable_uuid x)" =~ ^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-8[0-9a-f]{3}-[0-9a-f]{12}$ ]] || fail "not a UUID"
    lacks "$(render_windows_ps1 vpn.example.com "$ACTIVE_CA" 0)" "2000::/3"
    python=$(command -v python3 || true)
    if [[ -n "$python" ]] && "$python" -c 'pass' 2>/dev/null; then
        printf '%s\n' "$profile" | "$python" -c '
import plistlib, sys
p = plistlib.loads(sys.stdin.buffer.read())
ca, vpn = p["PayloadContent"]
assert ca["PayloadContent"][:1] == b"\x30"
assert vpn["IKEv2"]["AuthName"] == "a<&\"b"
assert "AuthPassword" not in vpn["IKEv2"]' || fail "the profile is not valid"
    fi
}

test_state_file_is_not_executed() {
    new_server
    printf 'INTERFACE=$(touch %s/pwned)\nHOME=/evil\n' "$ROOT" > "$STATE_FILE"
    load_state
    eq "${STATE[INTERFACE]}" "\$(touch $ROOT/pwned)"
    eq "${#STATE[@]}" 1
    [[ ! -e "$ROOT/pwned" ]] || fail "the state file was executed"
}

# Uses strongSwan's own pki tool where it is installed.
test_real_pki() {
    REAL_PKI=$(PATH="$REAL_PATH" command -v pki || true)
    if [[ -z "$REAL_PKI" ]]; then echo "    (skipped: pki is not installed)"; return 0; fi
    new_server
    pki() { "$REAL_PKI" "$@"; }
    set -e
    reset_run
    load_state
    PKI_DIR="$DEFAULT_PKI"
    create_ca >/dev/null
    issue_server_cert 203.0.113.10 >/dev/null
    set +e
    yes cert_covers "$ACTIVE_CERT" 203.0.113.10
    yes openssl verify -purpose sslserver -CAfile "$CA_CERT" "$ACTIVE_CERT" >/dev/null
    issue_server_cert vpn.example.com >/dev/null
    yes cert_covers "$ACTIVE_CERT" vpn.example.com
}

# ── Runner ─────────────────────────────────────────────────────
REAL_PATH="$PATH"
mkdir "$WORK/bin"
for name in apt-get curl dpkg-query getent ip ipsec iptables sleep ss sshd sysctl systemctl ufw; do
    cp "$HERE/stubs/generic" "$WORK/bin/$name"
done
cp "$HERE/stubs/pki" "$WORK/bin/pki"
chmod +x "$WORK"/bin/*

if (( $# )); then tests=("$@"); else mapfile -t tests < <(declare -F | awk '$3 ~ /^test_/ { print $3 }'); fi
# Every test has its own fake server, so they can run side by side.
jobs_at_once=$(nproc 2>/dev/null || echo 4)
mkdir "$WORK/results"
for name in "${tests[@]}"; do
    while (( $(jobs -rp | wc -l) >= jobs_at_once )); do wait -n || true; done
    { ("$name") > "$WORK/results/$name" 2>&1 && touch "$WORK/results/$name.ok"; } &
done
wait
failed=0
for name in "${tests[@]}"; do
    if [[ -e "$WORK/results/$name.ok" ]]; then
        printf 'ok    %s\n' "$name"
    else
        printf 'FAIL  %s\n' "$name"
        failed=$(( failed + 1 ))
    fi
    cat "$WORK/results/$name"
done
printf '\n%d tests, %d failed\n' "${#tests[@]}" "$failed"
(( failed == 0 ))
