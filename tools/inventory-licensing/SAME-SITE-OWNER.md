# Owner account on the existing Inventory site

The separate owner sign-in is at `/SubscriptionAdmin/Login`; the normal Employee login does not authorize the owner dashboard. The owner settings are stored in protected App_Data, not in Git, not in the public web root configuration, and not in the regular Employee table.

1. Keep the RSA issuer's private key outside the repo and website, in a restricted operator folder. If no issuer key exists, run `Issue-License.ps1 -GenerateKey` with public and private paths outside the repo.
2. On a trusted Windows computer signed into GitHub CLI as a repository admin, run `Set-OwnerConfig.ps1 -OwnerUsername <your-owner-id> -RegistryPublicKeyPath <issuer-public-key.xml>`. Choose a unique password. The password prompt is hidden. The script uploads only the salted verifier and public key as the GitHub Actions secret, never the password or the issuer's private key.
3. After both the separate-login code and this workflow are merged and the regular application deploy succeeds, run the **Inventory owner configuration** workflow on main. It uses the existing scoped FTPS secret, verifies certificate and destination, checks that IIS denies App_Data, creates the private registry directory, writes just the owner configuration, and verifies its bytes. No SmarterASP control-panel login or root Web.config change is needed for this existing site.
4. Visit `https://digitaldivetech-001-site6.gtempurl.com/SubscriptionAdmin/Login`, sign in with the new owner password, check the count, sign out again, and confirm the normal Inventory account alone cannot enter the owner portal. Do not send owner credentials or private keys in chat or put them in Git.
5. Store signed customer licenses as `App_Data/InventorySubscriptions/<customer-id>.license` on the operator instance only. A newly created empty registry correctly shows zero recorded subscriptions. Repeat steps 2–4 to change the owner password; it invalidates existing owner sessions.

Manual alternative: put the identical verifier JSON at `App_Data/InventoryOwnerPortal.json` inside the scoped Inventory FTPS root, and create the registry folder. Do not use unencrypted FTP or the root hosting account.


## Private setup and handover

There is one owner slot. Before setup or replacement, verify the incoming owner through a separate trusted channel and record approval by the business owner or designated recovery authority. Restrict repository secret and workflow administration to authorized operators. For a handover repeat steps 2–4 with the incoming username and fresh private password, retaining the same verified issuer public key. For reset retain the username. Changing the secret alone does not rotate the installed verifier. Confirm the old session returns to login, old credentials fail and the incoming owner sees the expected records. Revoke outgoing operator access to hosting, repository and backups separately. No Employee promotion or signup is involved.

## Recording and delivering

On the operator instance only, grant the worker Modify on InventorySubscriptions alone, keeping the verifier read-only and App_Data inaccessible over HTTP. Confirm backup and atomic replace support. Use a single writer and avoid concurrent manual transfers. Keep dated backups outside the website.

Follow README.md on the offline issuer. For renewals reconcile the deployed and registered token against the secure operator copy first. Sign from that copy with -RenewFromLicense. At /SubscriptionAdmin/Login select Add or Renew, exact customer ID and purchased months, then submit the signed output. Add checks from the signed start. Renew checks from previous expiry for extensions or the new start for a lapse. Version 1 signs dates, not a purchase history. A cumulative term cannot always be imported as a first purchase. Restore verified historical records from backup under operator control in that case. Counts describe signed registry dates only.

Separately back up and atomically replace App_Data/inventory-license.txt via authenticated encrypted transfer in just the matching tenant application. Verify its customer ID, dedicated database, login and new expiry against the issued file. Track delivery separately and investigate any discrepancy before further issuance. Never copy the registry or owner configuration into customer deployments.
