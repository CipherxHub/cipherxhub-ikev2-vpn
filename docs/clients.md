# Connect your devices

Replace `<your-server-ip>` with the address you gave the script.

## First: import the CA certificate

Before configuring any VPN client, you must import the CA certificate to establish trust. The CA cert is located at:
- **Server**: `/etc/ipsec.d/cacerts/ca-cert.pem`
- **Exported**: `/root/vpn-export/ca-cert.pem`

## Windows 10 / 11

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

## macOS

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

## iOS / iPadOS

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

## Android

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

## Linux (Ubuntu/Debian)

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
