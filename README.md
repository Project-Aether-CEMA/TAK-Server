**Hardware -**  
Raspberry pi 4 or 5 with either 8 or 16 Gb
   

**Software -**  
Raspberry Pi server has been tested with several OS but generally the PasberryPi OS 64 bit or Ubuntu 22.04 server has seemed to work best
 
Install nano if not already installed. - sudo apt install nano -y
 
Guide. - [https://mytecknet.com/lets-build-a-tak-server/#post-configuration-tasks](https://mytecknet.com/lets-build-a-tak-server/#post-configuration-tasks) - 
https://github.com/myTeckNet/installTAK

Single Server Setup
   
**Instructions**
 
- Sudo nano /etc/security/limits.conf
- echo -e "* soft nofile 32768\n* hard nofile 32768\n" | sudo tee --append /etc/security/limits.conf  
Can be confirmed with
- sudo tail -n 15 /etc/security/limits.conf
Install PostgreSQL/PostGIS 15 for Ubuntu/Raspberry Pi O
- ￼sudo sh -c 'echo "deb [https://apt.postgresql.org/pub/repos/apt](https://apt.postgresql.org/pub/repos/apt) $(lsb_release -cs)-pgdg main" \> /etc/apt/sources.list.d/pgdg.list'￼
- wget -O- [https://www.postgresql.org/media/keys/ACCC4CF8.asc](https://www.postgresql.org/media/keys/ACCC4CF8.asc) | gpg --dearmor | sudo tee /etc/apt/trusted.gpg.d/postgresql.org.gpg \> /dev/null
 Install any missing independencies such as
- sudo apt install gnupg -y  
- sudo apt install libxml2-utils

Then update and upgrade the system and all dependencies
- sudo apt update && sudo apt upgrade -y
Install Java 17 for Ubuntu/Raspberry Pi OS
- sudo apt install openjdk-17-jre
   
Login to Tak.Gov using your credentials and download something similar to "takserver-5.4-RELEASE19_all.deb (for Pi or Ubuntu )
- Install TAK Server 5.x in Ubuntu/Raspberry Pi OS
- sudo apt install ./takserver_5.4-RELEASE19_all.deb -y

This is your Tak Server now installed and next step is configuration
 
**Post Configuration Setup** 
**Attention**: From this point forward, anytime we modify anything within the /opt/tak directory, we will switch to the tak user.
 - Sudo su tak
 - Cd /opt/tak/certs
 - Nano cert-metadata.sh
 
 Common configuration for all certificates

Edit these fields to be appropriate for your organization  
If they are left blank, they will not be included. Do not leave COUNTRY  
blank (you may set it to "XX" if you want to be obtuse).
 
Values for each may be optionally set as environment variables.  
Replace variables such as ${STATE} and ${CITY} as needed.
 
COUNTRY=US  
STATE=${STATE}  
CITY=${CITY}  
ORGANIZATION=${ORGANIZATION:-TAK}  
ORGANIZATIONAL_UNIT=${ORGANIZATIONAL_UNIT}
 
CAPASS=${CAPASS:-atakatak}  
PASS=${PASS:-$CAPASS}
 
subdirectory to put all the actual certs and keys in  
DIR=files
Note - Country code has to be a 2 letter designation such as UK or CY (For Cyprus) and use "" for State City Organisation and Organisational Unit
 
 **Create Root Certificate Authority**
- ./makeRootCa.sh --ca-name \<CaCommonName\>
Note - The CAcommonName cannot contain spaces as the Linux namespace does not like them as much. Replace spaces with a dash (-) or underscore (_) when executing this command.
 
**Create an intermediate Certificate Authority**
- ./makeCert.sh ca \<CAcommonName\>
Note - When prompted Do you want me to move the files around so that future server and client certificates are signed by this new CA? [Y/N] type y as this is our desired outcome.
 
**Create the Server Certificate**
- ./makeCert.sh server \<commonName\>
Note - If you change the name of the server then you need to change the config file using  

```
sed -i 's/takserver/\<TAKserverIPaddress/server name \>/g' /opt/tak/CoreConfig.example.xml
```
   
Modify the Core Configuration file with the trust certificate

At this point, we have created the basic configuration to start our TAK Server. To summarize we have created both our root and intermediate CA and then our server certificate. Next, we need to modify the CoreConfig.example.xml which contains the baseline configuration for our TAK Server. Once we start the TAK Server this CoreConfig.example.xml will create the CoreConfig.xml which is the active configuration that our TAK Server will reference for all operations. By editing, CoreConfig.example.xml we ensure we have the same baseline even if we delete the CoreConfig.xml accidentally or make a change and our TAK Server fails to start. Within the CoreConfig.example.xml we need to change the default value stored for our CA from the root CA to our newly created intermediate CA.
This does two things, it allows our TAK Server to start successfully since the TAK Server is essentially a client of itself, and as such must trust who signed the certificate. Additionally, our TAK Server is going to issue client certificates and must trust the clients themselves via the trusted CA chain. This is known as our client keystore and then we have our server truststore. To modify our CoreConfig.example.xml to our new CA we will use the sed command which we will use to filter and modify text.

```
sed -i 's/truststore-root/truststore-\<CACommonName\>/g' /opt/tak/CoreConfig.example.xml - This should be the Intermediate Certificate not the ROOT
```
`Note - When we start the server the CoreConfig.example.xml will generate the CoreConfig.xml. From then on we will change the CoreConfig.xml meaning we have a backup to boot from (CoreConfig.examle.xml).`
 
Verify the change`
```
cat /opt/tak/CoreConfig.example.xml | grep truststore-
```

**`Starting the TAK Server`**
 - Exit sudo tak
 Enable the takserver.service, allowing it to start at system startup￼
 - sudo systemctl enable takserver.service

Start the TAK Server service￼
- sudo systemctl start takserver.service

To verify that our TAK Server is started we want to consult the logs to view its status.`
- tail -f /opt/tak/logs/takserver-messaging.log 
OR 
- cat /opt/tak/logs/takserver-messaging.log
`Note - Within the log, we are looking for a few messages at minimum:`

- `INFO c.b.marti.nio.netty.NioNettyBuilder - Successfully Started Netty Server for TlsServerInitializer on Port 8089 with watermark WriteBufferWaterMark(low: 2048, high: 4096)`
	- `This lets us know that the client-to-server listener is started and is accepting clients`
- `INFO com.bbn.marti.nio.server.NioServer - Server started`
	- `This tells us the services have started`
- `INFO com.bbn.marti.util.VersionBean - TAK Server version 5.0-RELEASE-29-HEAD`
	- `This lets me know what version is running and that all services have started`
   
**Create the Admin Certificate**
Note - We need the admin certificate for the webUI in order to create users groups and generally administer the server itself 
- Sudo su tak`
- Cd /opt/tak/certs`
 
 Make the Administrator Certificate￼
 - ./makeCert.sh client \<commonName\>
Note - After creating the client certificate we need to assign this certificate to our TAK Server administrator. This requires us to use the UserManager.jar tool located in the /opt/tak/utils/ directory.
 
 Modify the certificate to provide administrator access￼
 - java -jar /opt/tak/utils/UserManager.jar certmod -A /opt/tak/certs/files/\<commonName\>.pem
 Now that we have created our administrator certificate, we need to move it so that we can copy and install it on our administrative workstation to manage the TAK Server remotely.
 - Exit (sudo su tak)
 - Change to the directory easy to transfer the certificate e.g Desktop
 - Cd ~/Desktop
 Move the administrative certificate to that directory ￼
 - sudo cp -v /opt/tak/certs/files/\<CommonName\>.p12 ~/Desktop 3. Change the ownership to our Linux user￼sudo chown -R \<userName\>:\<userGroup\> /home/\<username\>
   
**Configure the Firewall**
Install UFW (Uncomplicated Firewall)
- sudo apt install ufw -y

Deny all incoming connections, allow all outgoing connections￼
- sudo ufw default deny incoming￼
- sudo ufw default allow outgoing

Allow ssh connections￼sudo 
- ufw allow ssh

Allow TAK ports for client-to-server communications￼sudo 
- ufw allow 8089/tcp￼
- sudo ufw allow 8443/tcp
- sudo ufw allow 8446/tcp

Enable UFW and check status
- sudo ufw enable  
- sudo ufw status

**The Admin Dashboard**
 Send the webui admin certificate to what ever machine you wish to acccess it on
 - scp \<username\>@\<takserver\>:~/\<commonName\>.p12 .
Install the certificate on your web browser e.g Mozilla FireFox

Settings - Security - View Certificates - Your Certificates  
Import certificate \<CommonName\>.p12 and use password you set in cert-metadata.sh (atakatak as default)  
Then click on authorities and find the certificate  
Click on Edit Trust and tick "This Certificate can identify websites" for both Root and Intermediate authoroties (TAK-ROOT-CA-01 and TAK-ID-CA-01 as default)
 7. Now access the URL on [https://\<IPaddress\>:8443/Marti](https://<IPaddress>:8443/Marti)

Accept the risk and continue
     
Note - If you modified your systems hosts file as referenced [here](https://mytecknet.com/lets-build-a-tak-server/#creating-the-server-certificate) you could alternatively browse to [https://takserver:8443/Martiand](https://takserver:8443/Martiand) not get this SSL error.
   

`Certificate AutoEnrollment`
 
1. Identify our signing truststore

ls -l /opt/tak/certs/files/*-signing.jks  
E.g /opt/tak/certs/files/TAK-ID-CA-01-signing.jks
 4. Open Marti dashboard and navigate to Configuration - Security and Authentication
	- **Signing Keystore File** = certs/files/\<CACommonName\>-signing.jks
	- **Signing Keystore Password** = default atakatak or the password defined within the cert-metadata.sh file
	- **Validity Days** = Enter the days the certificate is to be valid for. When the certificate period has passed the client will have to re-enter their credentials to request a new certificate 6. Sudu su tak

Cd /opt/tak
  
Under Security Configuration, select Edit Security. Check the Enable Certificate Enrollment and from the options click on TAK Server CA. Enter the following configuration information:
   

Next we need to change the CoreConfig.xml to update with the file path for the CAKey and CAcertificate
 
1. Sudo nano CoreConfig.xml (Looking for the line ref \<TAKServerCAConfig Keystore\>

Add the CAkey and CAcertificate values to support certificate revocations
 
\<TAKServerCAConfig keystore="JKS" keystoreFile="certs/files/TAK-ID-CA-01-signing.jks" keystorePass="atakatak" validityDays="30" signatureAlg="SHA256WithRSA" CAkey="/opt/tak/certs/files/\<CAcommonName\>" CAcertificate="/opt/tak/certs/files/\<CAcommonName\>"/\>
 
# EXAMPLE￼# \<TAKServerCAConfig keystore="JKS" keystoreFile="certs/files/TAK-ID-CA-01-signing.jks" keystorePass="atakatak" validityDays="30" signatureAlg="SHA256WithRSA" CAkey="/opt/tak/certs/files/TAK-ID-CA-01" CAcertificate="/opt/tak/certs/files/TAK-ID-CA-01"/\>
 8. Add X509checkRevocation="true" to the line \<auth x509groups="true" x509addAnonymous="false"

\<auth x509groups="true" x509addAnonymous="false" X509checkRevocation="true"\>
      

Note - This is how we revoke access in future
   

Adding Tak Channels
 
==Within the== _CoreConfig.xml_ ==navigate down to the auth element then add the== **x509useGroupCache** ==attribute and set its value to== _true_==.==
 
```
\<auth x509useGroupCache="true"\>￼    \<File location="UserAuthenticationFile.xml"/\>￼\</auth\>
```
   

1. Check that the CoreConfig.xml file validates

./validateConfig.sh
 
Should get a line returned "CoreConfig.xml validates" - if you don't some fault finding will be required
    

**Note**: validateConfig.sh is a very underutilized tool in many TAK deployments. When making changes to the CoreConfig.xml directly it is recommended to run this command before restarting the takserver.service to prevent unnecessary troubleshooting.
 
1. Exit the tak user

Exit
 
1. Restart the takserver.service

sudo systemctl restart takserver.service
 4. Monitor the log for errors

tail -f /opt/tak/logs/takserver-messaging.log
   
    
**Attention**: If you noticed we applied these changes directly to the CoreConfig.xml and not the CoreConfig.example.xml. This ensures that if we ever delete the CoreConfig.xml we have a working backup. If you have a working CoreConfig.xml that you want to convert to a known good, either copy the new contents to the CoreConfig.example.xml or copy the CoreConfig.xml to CoreConfig.example.xml directly overwriting the original.
 
**Creating Users**
 
1. Sudo su tak
2. Cd /opt/tak/certs
3. **.**/makeCert.sh client \<commonName\>
4. java -jar /opt/tak/utils/UserManager.jar certmod -g __ANON__ /opt/tak/certs/files/\<commonName\>.pem
   

**Enrolling Clients**
 
1. Navigate to /opt/tak/certs/files and locate truststore-\<CommonName\>.p12
2. Move this to an accessible location such as /home/tak/Desktop

sudo cp -v /opt/tak/certs/files/\<truststore-CommonName\>.p12 ~/Desktop  
sudo chown -R \<userName\>:\<userGroup\> /home/\<username\>
 
Note - This can be used to a USB drive or similar as it will need to be sent to each device that you want to auto enrol
 
1. Switch back to the WebUI and under the administrative menu look for Manage Users
 
1. Add a user including password and add them to a group
2. Create new user
 
1. Ensure port 8446 is allowed through the firewall
 
1. Go to your ATAK or WinTak device and navigate to network preferences - Manage Server Connections
 ![[README - ATAK image b8396ca9eafee87b.png|Preferences Manage Server Connections Rocky 8 TAK ...]]   
1. Input the server IP address port 8089

Click Enrol for client Certificate  
Install the Certificate Authority - This will be the Truststore-\<CommonName\>.p12 and password will be atakatak by defualt  
Click use Authentication and input the username and password that was created on the webUI above
 
1. This will then auto enrol the certificate and pull through the certificate to the WebUI under Administrative - Client Certificates

Note - From the WebUi you can now manage users and revoke certificates as required

Post Configuration [[Post Deployment ATAK Setup]]