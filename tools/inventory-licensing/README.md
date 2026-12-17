# Hosted Inventory subscriptions (phase 1)

Provision a separate IIS application **and SQL database** for each customer;
never point two customers at the same database. Use separate least-privileged
database credentials and a unique customer ID per deployment. The license
gate does not supply shared-database tenant isolation. Do not ship the signing
tool, private signing key, production configuration, or customer data with the
application. Keep the operator private key in a restricted directory outside
Git, CI, and the web server; back it up securely.

1. In Windows PowerShell 5.1, run `Issue-License.ps1 -GenerateKey -PrivateKeyPath <private.xml> -PublicKeyPath <public.xml>`.
2. For a first subscription, issue with `Issue-License.ps1 -PrivateKeyPath <private.xml> -CustomerId <id> -Months 3 -OutFile <new-file>`. Allowed durations: 1, 2, 3, 6, 12 calendar months. Start and expiration are UTC; expiration is exclusive.
3. Set the appSettings `Inventory.LicensingMode=Required`, `Inventory.CustomerId=<id>` and `Inventory.LicensePublicKey=<public XML>`. Escape the XML when placing it inside an XML attribute. Place the issued token at `App_Data/inventory-license.txt`. The web worker should only have read access to the token. Do not enable license mode without a valid token. Legacy installs with none of these settings are unchanged.
4. Renew using `-RenewFromLicense <current-file>` with the same customer ID and the new duration. Renewal extends an unexpired subscription from its current expiration; a lapsed term restarts at the current time. Back up the old token outside the web root and replace it atomically with the new token.
5. In isolated QA, test valid login and normal writes, expiry with an already open session, rejection of missing/invalid/other-customer licenses, renewal after expiry, clean customer A/B databases, and the unchanged unconfigured dev instance. Keep dev and production unchanged until QA passes.

An expired license blocks MVC actions without deleting customer data. This first
phase is manual issuance, not online billing, a customer admin portal, or a
license scheme for customer-controlled servers.
