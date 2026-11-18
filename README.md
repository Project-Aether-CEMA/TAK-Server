# TAK Server Setup Guide

A step-by-step guide to installing and configuring a single TAK Server on a Raspberry Pi or Ubuntu machine, including certificates, the firewall, the admin dashboard and client auto-enrolment.

This guide is based on the myTeckNet walkthrough:

- [Let's Build a TAK Server](https://mytecknet.com/lets-build-a-tak-server/#post-configuration-tasks)
- [myTeckNet/installTAK](https://github.com/myTeckNet/installTAK)

## Contents

1. [Requirements](#requirements)
2. [Placeholders used in this guide](#placeholders-used-in-this-guide)
3. [Install the TAK Server](#1-install-the-tak-server)
4. [Create the certificates](#2-create-the-certificates)
5. [Start the TAK Server](#3-start-the-tak-server)
6. [Create the admin certificate](#4-create-the-admin-certificate)
7. [Configure the firewall](#5-configure-the-firewall)
8. [Open the admin dashboard](#6-open-the-admin-dashboard)
9. [Set up certificate auto-enrolment](#7-set-up-certificate-auto-enrolment)
10. [Add TAK channels](#8-add-tak-channels)
11. [Validate and restart](#9-validate-and-restart)
12. [Create users](#10-create-users)
13. [Enrol clients](#11-enrol-clients)
14. [Next steps](#next-steps)

## Requirements

| | |
|---|---|
| **Hardware** | Raspberry Pi 4 or 5 with 8 GB or 16 GB of RAM |
| **Operating system** | Raspberry Pi OS (64-bit) or Ubuntu 22.04 Server. Several have been tested and these two work best. |
| **Account** | A [TAK.gov](https://tak.gov) login, to download the TAK Server package |

Install `nano` if it is not already installed:

```bash
sudo apt install nano -y
```

## Placeholders used in this guide

Replace anything in `<angle brackets>` with your own value.

| Placeholder | Meaning | Example |
|---|---|---|
| `<root-ca-name>` | Name of the root Certificate Authority | `TAK-ROOT-CA-01` |
| `<intermediate-ca-name>` | Name of the intermediate Certificate Authority | `TAK-ID-CA-01` |
| `<server-name>` | Name or IP address of the TAK Server | `takserver` |
| `<admin-name>` | Name of the admin certificate | `webadmin` |
| `<client-name>` | Name of a user/client certificate | `user1` |
| `<username>` / `<usergroup>` | Your Linux user and group on the server | `pi` / `pi` |

> [!NOTE]
> Certificate names cannot contain spaces. Use a dash (`-`) or underscore (`_`) instead.

---

## 1. Install the TAK Server

### 1.1 Raise the open file limit

```bash
echo -e "* soft nofile 32768\n* hard nofile 32768\n" | sudo tee --append /etc/security/limits.conf
```

Confirm the change:

```bash
sudo tail -n 15 /etc/security/limits.conf
```

### 1.2 Add the PostgreSQL/PostGIS 15 repository

```bash
sudo sh -c 'echo "deb https://apt.postgresql.org/pub/repos/apt $(lsb_release -cs)-pgdg main" > /etc/apt/sources.list.d/pgdg.list'
wget -O- https://www.postgresql.org/media/keys/ACCC4CF8.asc | gpg --dearmor | sudo tee /etc/apt/trusted.gpg.d/postgresql.org.gpg > /dev/null
```

### 1.3 Install missing dependencies

```bash
sudo apt install gnupg -y
sudo apt install libxml2-utils
```

### 1.4 Update the system

```bash
sudo apt update && sudo apt upgrade -y
```

### 1.5 Install Java 17

```bash
sudo apt install openjdk-17-jre
```

### 1.6 Install the TAK Server package

1. Log in to [TAK.gov](https://tak.gov) and download the `.deb` package for Pi or Ubuntu. It will be named something like `takserver_5.4-RELEASE19_all.deb`.
2. Install it:

```bash
sudo apt install ./takserver_5.4-RELEASE19_all.deb -y
```

The TAK Server is now installed. The remaining steps configure it.

---

## 2. Create the certificates

> [!IMPORTANT]
> From this point on, whenever you change anything inside `/opt/tak`, switch to the `tak` user first.

### 2.1 Edit the certificate metadata

```bash
sudo su tak
cd /opt/tak/certs
nano cert-metadata.sh
```

Edit these fields to suit your organisation:

```bash
COUNTRY=US
STATE=${STATE}
CITY=${CITY}
ORGANIZATION=${ORGANIZATION:-TAK}
ORGANIZATIONAL_UNIT=${ORGANIZATIONAL_UNIT}

CAPASS=${CAPASS:-atakatak}
PASS=${PASS:-$CAPASS}

# subdirectory to put all the actual certs and keys in
DIR=files
```

| Field | Notes |
|---|---|
| `COUNTRY` | Must not be blank, and must be a 2-letter code such as `UK` or `CY` (Cyprus). |
| `STATE`, `CITY`, `ORGANIZATION`, `ORGANIZATIONAL_UNIT` | Use `""` if you do not want to set them. Blank fields are left out of the certificate. |
| `CAPASS` / `PASS` | The certificate password. The default is `atakatak`. You will need this password later. |

Each value can also be set as an environment variable instead.

### 2.2 Create the root Certificate Authority

```bash
./makeRootCa.sh --ca-name <root-ca-name>
```

### 2.3 Create the intermediate Certificate Authority

```bash
./makeCert.sh ca <intermediate-ca-name>
```

When asked *"Do you want me to move the files around so that future server and client certificates are signed by this new CA? [Y/N]"*, answer `y`.

### 2.4 Create the server certificate

```bash
./makeCert.sh server <server-name>
```

If you used a server name other than `takserver`, update the config file to match:

```bash
sed -i 's/takserver/<server-name>/g' /opt/tak/CoreConfig.example.xml
```

### 2.5 Point the server at the intermediate CA

Replace the default root truststore with your **intermediate** CA (not the root):

```bash
sed -i 's/truststore-root/truststore-<intermediate-ca-name>/g' /opt/tak/CoreConfig.example.xml
```

Verify the change:

```bash
cat /opt/tak/CoreConfig.example.xml | grep truststore-
```

<details>
<summary>Why this step is needed</summary>

`CoreConfig.example.xml` holds the baseline configuration. The first time the TAK Server starts, it uses this file to generate `CoreConfig.xml`, which is the active configuration from then on. Editing the example file means you keep a known-good baseline, even if `CoreConfig.xml` is deleted or a later change stops the server from starting.

Changing the truststore to the intermediate CA does two things:

- It lets the TAK Server start, because the server is a client of itself and must trust whoever signed its certificate.
- It lets the server issue client certificates and trust those clients through the CA chain.

</details>

---

## 3. Start the TAK Server

Leave the `tak` user:

```bash
exit
```

Enable the service so it starts at boot, then start it:

```bash
sudo systemctl enable takserver.service
sudo systemctl start takserver.service
```

Check the log to confirm it started:

```bash
tail -f /opt/tak/logs/takserver-messaging.log
```

Look for at least these three messages:

| Log message | What it means |
|---|---|
| `Successfully Started Netty Server for TlsServerInitializer on Port 8089` | The client-to-server listener is running and accepting clients. |
| `com.bbn.marti.nio.server.NioServer - Server started` | The services have started. |
| `com.bbn.marti.util.VersionBean - TAK Server version ...` | Shows the running version and confirms all services are up. |

---

## 4. Create the admin certificate

The admin certificate is needed to use the web UI, where you create users and groups and administer the server.

### 4.1 Create the certificate

```bash
sudo su tak
cd /opt/tak/certs
./makeCert.sh client <admin-name>
```

### 4.2 Give it administrator access

```bash
java -jar /opt/tak/utils/UserManager.jar certmod -A /opt/tak/certs/files/<admin-name>.pem
```

### 4.3 Copy it somewhere easy to transfer

Leave the `tak` user, then copy the certificate to your Desktop and take ownership of it:

```bash
exit
cd ~/Desktop
sudo cp -v /opt/tak/certs/files/<admin-name>.p12 ~/Desktop
sudo chown -R <username>:<usergroup> /home/<username>
```

---

## 5. Configure the firewall

Install UFW (Uncomplicated Firewall):

```bash
sudo apt install ufw -y
```

Deny incoming connections and allow outgoing ones:

```bash
sudo ufw default deny incoming
sudo ufw default allow outgoing
```

Allow SSH and the TAK ports:

```bash
sudo ufw allow ssh
sudo ufw allow 8089/tcp
sudo ufw allow 8443/tcp
sudo ufw allow 8446/tcp
```

| Port | Used for |
|---|---|
| 8089 | Client-to-server connections |
| 8443 | Admin dashboard (web UI) |
| 8446 | Client certificate enrolment |

Enable the firewall and check its status:

```bash
sudo ufw enable
sudo ufw status
```

---

## 6. Open the admin dashboard

### 6.1 Copy the admin certificate to your computer

Run this on the machine you want to administer the server from:

```bash
scp <username>@<server-name>:~/Desktop/<admin-name>.p12 .
```

### 6.2 Install the certificate in your browser

These steps are for Mozilla Firefox:

1. Go to **Settings > Security > View Certificates > Your Certificates**.
2. Import `<admin-name>.p12`, using the password set in `cert-metadata.sh` (`atakatak` by default).
3. Open the **Authorities** tab and find your root and intermediate CAs (`TAK-ROOT-CA-01` and `TAK-ID-CA-01` by default).
4. For each one, click **Edit Trust** and tick **This certificate can identify websites**.

### 6.3 Open the dashboard

Browse to `https://<server-ip>:8443/Marti`, then accept the risk and continue.

> [!TIP]
> If you added the server to your system's hosts file, as described [here](https://mytecknet.com/lets-build-a-tak-server/#creating-the-server-certificate), you can browse to `https://takserver:8443/Marti` instead and avoid the SSL warning.

---

## 7. Set up certificate auto-enrolment

### 7.1 Find the signing keystore

```bash
ls -l /opt/tak/certs/files/*-signing.jks
```

For example: `/opt/tak/certs/files/TAK-ID-CA-01-signing.jks`

### 7.2 Enable enrolment in the dashboard

1. In the Marti dashboard, go to **Configuration > Security and Authentication**.
2. Under **Security Configuration**, select **Edit Security**.
3. Tick **Enable Certificate Enrollment** and choose **TAK Server CA**.
4. Enter the following:

| Setting | Value |
|---|---|
| **Signing Keystore File** | `certs/files/<intermediate-ca-name>-signing.jks` |
| **Signing Keystore Password** | `atakatak`, or the password set in `cert-metadata.sh` |
| **Validity Days** | How many days a certificate is valid. After that, the client must re-enter their credentials to request a new one. |

### 7.3 Enable certificate revocation

Open the active configuration as the `tak` user:

```bash
sudo su tak
cd /opt/tak
nano CoreConfig.xml
```

Find the line starting `<TAKServerCAConfig` and add the `CAkey` and `CAcertificate` values:

```xml
<TAKServerCAConfig keystore="JKS" keystoreFile="certs/files/<intermediate-ca-name>-signing.jks" keystorePass="atakatak" validityDays="30" signatureAlg="SHA256WithRSA" CAkey="/opt/tak/certs/files/<intermediate-ca-name>" CAcertificate="/opt/tak/certs/files/<intermediate-ca-name>"/>
```

Example using the default name:

```xml
<TAKServerCAConfig keystore="JKS" keystoreFile="certs/files/TAK-ID-CA-01-signing.jks" keystorePass="atakatak" validityDays="30" signatureAlg="SHA256WithRSA" CAkey="/opt/tak/certs/files/TAK-ID-CA-01" CAcertificate="/opt/tak/certs/files/TAK-ID-CA-01"/>
```

Then find the `<auth` line and add `X509checkRevocation="true"`:

```xml
<auth x509groups="true" x509addAnonymous="false" X509checkRevocation="true">
```

This is what allows you to revoke a client's access later.

---

## 8. Add TAK channels

Still in `CoreConfig.xml`, add the `x509useGroupCache` attribute to the same `auth` element and set it to `true`:

```xml
<auth x509useGroupCache="true">
    <File location="UserAuthenticationFile.xml"/>
</auth>
```

---

## 9. Validate and restart

Check that the configuration is valid:

```bash
./validateConfig.sh
```

You should see `CoreConfig.xml validates`. If you do not, fix the errors before continuing.

> [!TIP]
> Run `validateConfig.sh` every time you edit `CoreConfig.xml` directly, before restarting the service. It saves a lot of unnecessary troubleshooting.

Leave the `tak` user, restart the service and watch the log for errors:

```bash
exit
sudo systemctl restart takserver.service
tail -f /opt/tak/logs/takserver-messaging.log
```

> [!IMPORTANT]
> These changes were made to `CoreConfig.xml`, not `CoreConfig.example.xml`, so the example file remains a working backup. Once you are happy with `CoreConfig.xml` and want it to become the known-good baseline, copy it over `CoreConfig.example.xml`.

---

## 10. Create users

Create a client certificate and add it to the `__ANON__` group:

```bash
sudo su tak
cd /opt/tak/certs
./makeCert.sh client <client-name>
java -jar /opt/tak/utils/UserManager.jar certmod -g __ANON__ /opt/tak/certs/files/<client-name>.pem
```

---

## 11. Enrol clients

### 11.1 Copy the truststore

Each device you want to auto-enrol needs the truststore file. Copy it to an accessible location:

```bash
sudo cp -v /opt/tak/certs/files/truststore-<intermediate-ca-name>.p12 ~/Desktop
sudo chown -R <username>:<usergroup> /home/<username>
```

From there, move it to each device, for example on a USB drive.

### 11.2 Create the user in the dashboard

1. In the web UI, open the administrative menu and select **Manage Users**.
2. Create a new user with a password and add them to a group.

### 11.3 Connect the device

Make sure port 8446 is allowed through the firewall, then on the ATAK or WinTAK device:

1. Go to **Network Preferences > Manage Server Connections**.
2. Enter the server IP address and port `8089`.
3. Select **Enrol for Client Certificate**.
4. Install the Certificate Authority. This is the `truststore-<intermediate-ca-name>.p12` file, with the password `atakatak` by default.
5. Select **Use Authentication** and enter the username and password you created in the dashboard.

The device enrols automatically, and its certificate appears in the web UI under **Administrative > Client Certificates**. From there you can manage users and revoke certificates as needed.

---

## Next steps

Continue with the Post Deployment ATAK Setup guide.
