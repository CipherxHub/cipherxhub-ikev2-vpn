# Connect your devices

Replace `<your-server-ip>` with the address or hostname you gave the script.

The script puts everything a device needs in `/root/vpn-export/` on the server. Copy the files with `scp`, a USB stick or AirDrop. They contain no passwords. If the folder is out of date, write it again:

```bash
sudo bash setup-vpn.sh export
```

| Device | Easiest way |
|---|---|
| Windows 10 / 11 | Run `windows-setup.ps1` as Administrator |
| macOS, iOS, iPadOS | Open `NAME.mobileconfig` |
| Android | Import `ca-cert.crt` in the strongSwan app |
| Linux | NetworkManager or strongSwan |

Every device must trust the certificate authority in `ca-cert.pem` before it can connect. The Windows script and the Apple profile install it for you.

## Windows 10 / 11

**Option A: the script**

1. Copy `windows-setup.ps1` to the PC.
2. Open PowerShell as Administrator in that folder and run:

```powershell
powershell -ExecutionPolicy Bypass -File .\windows-setup.ps1
```

3. Connect from **Settings → Network & Internet → VPN** and enter your username and password.

It trusts the certificate, adds "CipherxHub VPN" (replacing one with the same name), sends all traffic through it and turns on stronger encryption than Windows uses by default.

**Option B: by hand**

Import the certificate:

```powershell
# Run PowerShell as Administrator
Import-Certificate -FilePath .\ca-cert.pem -CertStoreLocation Cert:\LocalMachine\Root
```

Or double-click `ca-cert.crt` → **Install Certificate** → **Local Machine** → **Place all certificates in the following store** → **Trusted Root Certification Authorities** → **Finish**.

Then add the VPN:

1. Go to **Settings → Network & Internet → VPN → Add a VPN connection**
2. Fill in:
   - **VPN provider**: Windows (built-in)
   - **Connection name**: CipherxHub VPN
   - **Server name**: `<your-server-ip>`
   - **VPN type**: IKEv2
   - **Sign-in info**: Username and password
3. Click **Save** and connect

A connection added this way offers only 1024-bit key exchange, and may send only part of your traffic through the VPN. To fix both:

```powershell
Set-VpnConnection -Name "CipherxHub VPN" -SplitTunneling $false
Set-VpnConnectionIPsecConfiguration -ConnectionName "CipherxHub VPN" `
    -EncryptionMethod AES256 -IntegrityCheckMethod SHA256 -DHGroup Group14 `
    -CipherTransformConstants AES256 -AuthenticationTransformConstants SHA256128 `
    -PfsGroup None -Force
```

If the server uses `--modern-crypto`, this step is required.

## macOS

**Option A: the profile**

1. Copy `NAME.mobileconfig` to the Mac and open it
2. Open **System Settings**, search for **Profiles** (on older versions, **System Preferences → Profiles**), select the profile and click **Install**
3. Enter your VPN password when asked
4. Connect from **System Settings → VPN**

macOS shows the profile as unsigned. That is expected.

**Option B: by hand**

1. Double-click `ca-cert.pem`. **Keychain Access** opens and adds it
2. Find the certificate "VPN root CA" → right-click → **Get Info**
3. Expand **Trust** → set **IP Security (IPsec)** to **Always Trust**
4. Go to **System Settings → VPN** (or **Network** on older macOS)
5. Click **Add VPN Configuration** → select **IKEv2**
6. Fill in:
   - **Display name**: CipherxHub VPN
   - **Server address**: `<your-server-ip>`
   - **Remote ID**: `<your-server-ip>`
   - **Local ID**: (leave empty)
   - **Authentication**: Username
   - **Username**: Your VPN username
   - **Password**: Your VPN password
7. Save and connect

## iOS / iPadOS

**Option A: the profile**

1. Send `NAME.mobileconfig` to the device (AirDrop, or open it in the Files app)
2. Go to **Settings → General → VPN & Device Management** and tap the downloaded profile
3. Tap **Install** and enter your device passcode, then your VPN password when asked
4. Connect from **Settings → General → VPN & Device Management → VPN**

iOS shows the profile as not signed. That is expected.

**Option B: by hand**

1. Send `ca-cert.pem` to the device and open it
2. Go to **Settings → General → VPN & Device Management**, tap the profile → **Install**
3. In the same place, tap **VPN → Add VPN Configuration** and select **IKEv2**
4. Fill in:
   - **Description**: CipherxHub VPN
   - **Server**: `<your-server-ip>`
   - **Remote ID**: `<your-server-ip>`
   - **Local ID**: (leave empty)
   - **User Authentication**: Username
   - **Username**: Your VPN username
   - **Password**: Your VPN password
5. Tap **Done** and connect

There is no field for the CA certificate: iOS uses the one you installed.

## Android

Using the **strongSwan** app (recommended):

1. Copy `ca-cert.crt` to the device
2. Install **strongSwan VPN Client** from the Google Play Store
3. In the app, open the menu → **CA certificates** → menu → **Import certificate**, and pick the file
4. Go back and tap **Add VPN Profile**
5. Fill in:
   - **Server**: `<your-server-ip>`
   - **VPN Type**: IKEv2 EAP (Username/Password)
   - **Username**: Your VPN username
   - **Password**: Your VPN password
   - **CA certificate**: turn off **Select automatically** and choose "VPN root CA"
   - **Profile name**: CipherxHub VPN
6. Tap **Save** and connect

Importing it in the app is enough. You don't need to install it in Android's own settings.

## Linux (Ubuntu/Debian)

**Option A: NetworkManager**

1. Install the packages:
```bash
sudo apt-get update
sudo apt-get install -y network-manager-strongswan libcharon-extra-plugins libcharon-extauth-plugins
```

2. Open **Settings → Network → VPN**, click **+** → **IPsec/IKEv2 (strongswan)** and fill in:
   - **Name**: CipherxHub VPN
   - **Address** (gateway): `<your-server-ip>`
   - **Certificate** (gateway): `ca-cert.pem`
   - **Authentication**: EAP (Username/Password)
   - **Username**: Your VPN username
   - **Request an inner IP address**: on

3. Click **Add** and turn it on, or connect from a terminal:
```bash
nmcli --ask connection up "CipherxHub VPN"
```

**Option B: strongSwan on the command line**

1. Install the packages:
```bash
sudo apt-get install -y strongswan strongswan-starter libcharon-extra-plugins libcharon-extauth-plugins
```

2. Copy the CA certificate:
```bash
sudo cp ca-cert.pem /etc/ipsec.d/cacerts/
```

3. Add to `/etc/ipsec.conf`:
```
conn cipherxhub-vpn
    keyexchange=ikev2
    leftsourceip=%config4
    leftauth=eap-mschapv2
    eap_identity=<your-username>
    right=<your-server-ip>
    rightid=<your-server-ip>
    rightauth=pubkey
    rightsubnet=0.0.0.0/0
    auto=add
```

`rightid` makes your computer check that the certificate belongs to your server. Don't set it to `%any`.

4. Add to `/etc/ipsec.secrets`:
```
<your-username> : EAP "<your-password>"
```

5. Load the settings and connect:
```bash
sudo ipsec restart
sudo ipsec up cipherxhub-vpn
sudo ipsec down cipherxhub-vpn     # to disconnect
```

## Check that it works

Visit a site that shows your address, such as <https://api.ipify.org>. It should show the server's address.

By default the VPN carries only IPv4. If your network also has IPv6, sites that use it still see your own IPv6 address. Set up the server with `--block-ipv6`, or turn off IPv6 on the device.

On the server, `sudo bash setup-vpn.sh status` lists who is connected.
