# N127 — temporary permission set "View Encrypted Data"

**Done (3.12.2026):** created in production, used for the copy, assignment removed and permission set deleted. Kept for reference.

Only for the one-off `TaxIdTextBackfillBatch` (copy of the Israeli ID from the encrypted `Donor_Tax_Id__c` to
`Donor_Tax_Id_Text__c`). On 3.12.2026 no active production user had View Encrypted Data.

It lives here, in metadata format outside `force-app`, so a full build (`scripts/prod/build-prod.py`) never carries it.
Production: only the deployment team, after approval, after release N127 is deployed, outside the charge times.

## 1. Create

```
sf project deploy validate --target-org prod --metadata-dir deploy-templates/n127-view-encrypted/create --test-level RunSpecifiedTests --tests TaxIdTextBackfillBatchTest
sf project deploy quick --job-id <id> --target-org prod
```

## 2. Assign to one admin (the user who runs the batch)

```
sf org assign permset --name N127_Temp_View_Encrypted_Data --on-behalf-of <admin-username> --target-org prod
```

Then, logged in as that admin (Developer Console → Execute Anonymous):

```
TaxIdTextBackfillBatch.run(true);    // dry run: masked must be 0
TaxIdTextBackfillBatch.run(false);   // copy
```

Check: `sf apex run --target-org prod --file scripts/apex/verify-tax-id-text.apex` (counts only).

## 3. Remove (right after the check)

Remove the assignment (Setup → Users → the admin → Permission Set Assignments → Edit, or):

```
sf data query --target-org prod -q "SELECT Id FROM PermissionSetAssignment WHERE PermissionSet.Name = 'N127_Temp_View_Encrypted_Data'"
sf data delete record --target-org prod --sobject PermissionSetAssignment --record-id <id>
```

Delete the permission set (fails while it is still assigned):

```
sf project deploy start --target-org prod --metadata-dir deploy-templates/n127-view-encrypted/remove --test-level RunSpecifiedTests --tests TaxIdTextBackfillBatchTest
```

Confirm nothing is left: the query of step 3 returns 0 rows and
`sf data query --target-org prod -q "SELECT COUNT() FROM PermissionSet WHERE Name = 'N127_Temp_View_Encrypted_Data'"` returns 0.
