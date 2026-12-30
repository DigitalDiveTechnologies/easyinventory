# Operator-run Inventory notices

No task runs on deployment or application startup. This is a separate command-line utility in the repository. The web app remains a single site. Use only for new managed invitations on the matching schema. Never install the worker on a web-accessible path. No signing key, machine key, owner password or portable license is used.

## Prepare one approved tenant

1. Approve the isolated SQL server, database, service broker GUID, exact tenant ID, recipient process, sender identity and outbound relay independently. Verify the customer is enrolled and the scheduling transaction has created a matching InventoryDelivery row. Keep backups consistent. Stop dispatch during restore or migration. Reconcile provider records before enabling a restored queue.
2. Create a dedicated Windows service identity with integrated SQL access to that catalog alone. Grant SELECT on dbo.InventoryDispatchState and dbo.InventoryNotice and UPDATE of only Status, Attempt, AttemptUtc and FinishedUtc on dbo.InventoryNotice. Keep view and underlying tables under the same owner for ownership chaining. Do not grant access to raw enrollment, employee, setup, application or delivery tables. Confirm visibility of the current database in sys.databases. Protect SQL with a validated server certificate. No operator DDL or database creation privilege belongs to this account.
3. Build in a controlled .NET Framework 4.8 build environment from the reviewed tools/inventory-onboarding directory. Compile only Dispatch.cs using the framework compiler. For example, in a Developer Command Prompt run `csc /nologo /target:exe /r:System.Configuration.dll /r:System.Data.dll /out:InventoryDispatch.exe Dispatch.cs`. Verify and publish that executable privately, in its own directory for this catalog. Only trusted deployment operators may replace code or configuration. Do not ship DispatchTests.
4. Provision InventoryDispatch.exe.config directly through approved protected configuration tooling on the worker. Require both connectionStrings and appSettings sections to be encrypted using an existing .NET protected configuration provider accessible to the service identity. Restrict file ACLs to that identity for reads and authorized operators for provisioning. No secrets in scripts, process arguments, CI, transcripts or source control. Do not generate keys in the website. Use a trusted, dedicated STARTTLS relay authorized by source address, with validated certificates, strict sender and network allowlists, no integrated SMTP credentials and no mail tracing. If this is unavailable, leave the worker off until a transport is approved.

| Protected section | Name | Required value |
| --- | --- | --- |
| connectionStrings | ApprovedTenant | SQL Server connection with explicit approved server and database, Integrated Security and Encrypt enabled, TrustServerCertificate disabled. No user ID, password or attached file. |
| appSettings | TenantId | Exact approved tenant ID |
| appSettings | CatalogGuid | Independently verified service_broker_guid |
| appSettings | RelayHost | Approved relay DNS name |
| appSettings | RelayPort | STARTTLS port |
| appSettings | Sender | Approved mailbox |
| appSettings | Enabled | Set to true only for an authorized run |

5. Launch `InventoryDispatch.exe` without arguments under the approved identity. Each invocation processes at most 20 due rows. Exit 0 indicates normal completion, 1 requires delivery review, 2 indicates configuration or execution failure. Only state names and generic errors are printed. Inspect persistent state even after exit 0. Repeated launches never select non-Pending rows. Operators can authorize a periodic invocation separately after testing. No scheduler, live mail or real configuration is part of this change.

## Protocol and recovery

The app atomically updates the queue and a minimal projection with the current protected policy. The view requires matching enrollment revision, tenant and SHA-256 digest of the stored protected bytes. The worker trusts the restricted application writer and SQL security boundary. It does not decrypt the policy or validate a portable signature. Permission-only edits refresh the projection without moving reminder dates. Suspension and renewal invalidate the activation and earlier schedule. Reactivation creates a new schedule.

SQL UTC selects a due Pending row under an update lock. A unique attempt ID and Uncertain state commit before submission. A second serializable transaction checks catalog, tenant, current schedule, recipient, suspension, expiry and time window again under locks held through transport return. A racing policy change either commits first or waits. A bounded relay timeout limits blocking. Do not hold a web request open to run this command.

| State | Operator interpretation |
| --- | --- |
| Pending | Not claimed. Future rows wait until due. |
| Cancelled | Obsolete or outside its delivery window. |
| Failed | Definite pre-submission failure. Correct the cause before authorizing another attempt. |
| Uncertain | In flight, crashed, timed out or ambiguous. Never automatically retry. |
| Accepted | SMTP acknowledged submission. This is not mailbox delivery. |
| Delivered | Confirmed by a delivery-capable adapter or independently verified receipt. |

For manual review stop workers for that tenant, confirm no process is in flight and check the provider ledger against the attempt time and stable correlation ID. The ID is the catalog GUID in lowercase N format, a hyphen, schedule revision in decimal, a hyphen and notice kind. SMTP carries X-Inventory-Notice for correlation only. Preserve an access-controlled incident record with the previous state, attempt ID and evidence. An authorized SQL operator may acknowledge a verified result or reset to Pending only after proving non-submission, comparing the previous status, revision, kind and exact attempt ID. Never reset on absence of evidence. Recheck the recipient and latest policy. Keep unresolved cases Uncertain. No automated retries or exactly-once guarantee.

For another approved provider implement ITransport.Send. Supply the key argument unchanged as the provider's idempotency key on every submission and operator-authorized retry. Return Delivered only with proof, Accepted on submission, Failed only before submission and Uncertain otherwise. The fake transport in DispatchTests.cs exercises all outcomes in disposable LocalDB, without connecting to a relay.
