# Cardcom ↔ WordPress ↔ Salesforce micro-donations

The spec lives in [`CLAUDE.md`](../CLAUDE.md) (Part A background, Part B authoritative spec, Part C Opportunity override and errata;
precedence **C > B > A**). The client-facing spec is [`spec/cardcom-donations-client-spec.pdf`](../spec/cardcom-donations-client-spec.pdf).
The implementation prompts and their run order are in [`docs/prompts.md`](prompts.md).

## Architecture

A custom WordPress plugin (`org-donations`, shortcode `[org_donation_form]`) renders the donation form. On page load, PHP calls a
Salesforce Apex REST endpoint (External Client App, OAuth 2.0 JWT Bearer) that asks Cardcom (`LowProfile/Create`, `CreateTokenOnly`) for a
hosted card iframe. Terminal credentials exist only in Salesforce (External/Named Credential `Cardcom`). When the donor submits, the
iframe's return page posts a message to the parent, JS sends amount, frequency and donor details plus the `LowProfileId` to PHP, and PHP
posts them to Salesforce, which stores them on a **pledge Opportunity** (`Type = Daily Donation Pledge`, stage
`Pending_Verification`). Cardcom's webhook to a Salesforce Site and a server-side `GetLpResult` call are the source of truth for the
card token. Once both the form data and the verified token exist, an integration-user job matches or creates the donor Contact and
activates the pledge (stage `Active`).

Scheduled Apex (Asia/Jerusalem) charges active pledges once or twice a day with the stored token (`Transactions/Transaction`), never on
Shabbat or holidays; on a Friday or holiday eve it charges the rest days ahead of time. Every attempt is a `Charge__c` (two-phase: plan
`Pending` rows, then Queueables call Cardcom). Retries, roll-ups, consecutive-failure alerts to staff (no auto-suspension, manual stop
only), a thank-you email with signed donor links (card change / amount change), a monthly donation receipt issued through Cardcom
`Documents/CreateDocument`, and a nightly reconciliation against Cardcom `ListTransactions` complete the system.

## Part C decisions (summary)

| # | Decision |
|---|---|
| D23 | The pledge is a standard **Opportunity** with Record Type `Micro_Donation_Pledge`; no `Recurring_Pledge__c` object. |
| D24 | Every trigger, flow, validation rule, query, list view and page is scoped to pledges. Other Opportunities are never touched. |
| D34 | Pledges are identified by `Opportunity.Type = Daily Donation Pledge` ("הוראת תרומה יומית"), replacing the record type of D23/D24. |
| D35 | Labels are **English**; Hebrew is an `iw` translation (Translation Workbench). Hebrew-language users see Hebrew (N101). |
| D25 | Standard `Amount` mirrors `Total_Collected__c`; the per-charge amount is `Charge_Amount__c`. |
| D26 | NPSP is **not installed** in the target org. |
| C1 | Own Sales Process `Micro_Donation_Process` with 5 stages: `Pending_Verification`, `Active`, `Stopped`, `Cancelled`, `Verification_Failed`. |
| E14 | The 5 stages are **added** to the org's existing `OpportunityStage` StandardValueSet; a partial set is never deployed. |
| E15/E16 | Encrypted fields (`Token__c`, `Donor_Tax_Id__c`) are never used in SOQL filters, report/list-view filters or matching rules. ID matching uses `Contact.Tax_Id_Hash__c`. |
| D28 | Monthly receipt (Q14, Q15, decided 2026-11-02): document type `DonationReceipt`; the Israeli ID stays optional (sent when known); payment block = top-level `Cash` = total, `Receipt_Link_Deal_Numbers__c = false`. Section 46 validity is the client's question to Cardcom, outside the Salesforce scope. |
| D33 | Monthly receipt defaults (client, 2026-11-04): receipts are created and sent on the **2nd** of each month (`Receipt_Day_Of_Month__c = 2`), and the payment block is **`DealNumbers`** — top-level `DealNumbers`, one `{ "DealNumber": … }` item per charge, no `CustomFields`, no `Cash` (`Receipt_Payment_Mode__c = DealNumbers`; a blank mode also means DealNumbers), replacing D28's `Cash` and the earlier credit card lines (`CreditCardLines`, November 2026 receipts came out without the tax-authority approval number). Production receipt 23186 (2.12.2026) with `DealNumbers` carries approval number 7052, credit card payment and every transaction with its date (N126). `Cash` / `CreditCardLines` only when chosen explicitly; a receipt without charges fails (`NO_CHARGE_LINES`) and is not sent. Buttons: "הפקת קבלה חודשית" on the Contact and "הפקת קבלות חודשיות לכל התורמים" (N99). |
| E1–E13 | Canonical names for fields and methods that were inconsistent in Parts A/B (see `CLAUDE.md` C3). |

## Repository layout

| Path | Contents |
|---|---|
| `force-app/main/default/` | Salesforce source-format metadata (API 62.0). Platform Events live under `objects/` (`*__e`), as SFDX source format requires. |
| `wordpress/org-donations/` | WordPress plugin (Prompt 10): install guide `docs/wp-install.md`, cache/CSP exclusions `docs/wp-cache-exclusions.md`, zip with `scripts/build-plugin.sh`. |
| `docs/` | This README, prompts, consistency check, org discovery, acceptance, runbook (later prompts). |
| `scripts/` | Read-only org discovery script; later the plugin build script. |
| `spec/` | Client spec PDF. |

## Ground rules

- Nothing is deployed to any org and no real Cardcom call is made without explicit approval.
- No secrets in the repo. Credentials are entered in Setup (see below); Named Credential merge-field placeholders are never replaced in Apex.
- Every Apex class has a test class (`TestDataFactory` + `CardcomMock`).

## Manual Setup steps

This list grows with every prompt. Steps are grouped by the B10 deployment order.

### Before the first deploy
Production: the full path (build, validate, quick deploy, manual steps) is in [`docs/production-deployment.md`](production-deployment.md).

1. Run the read-only discovery in [`docs/org-discovery.md`](org-discovery.md) and resolve its risk list (existing Opportunity automation,
   required fields, validation rules, duplicate rules). Sandbox: done 2026-11-02; production: still to do.
2. **Standard value sets (E14).** The repo's `OpportunityStage` and `ContactRole` sets were built from the Ato Dev sandbox's live values
   (2026-11-02) plus the new values. Before deploying to any org, retrieve that org's sets and compare; the only differences must be the
   5 new stages and the `Donor` role. See "Validating Prompt 1" below. Never deploy a partial set.
3. **Enable Opportunity field history** (Setup → Object Manager → Opportunity → Fields & Relationships → Set History Tracking →
   "Enable Opportunity Field History"). It is off in the sandbox, and the fields Part C tracks (`Charge_Amount__c`, `Frequency__c`,
   `Stop_Reason__c`, `Link_Version__c`, `Last4__c`) fail to deploy with `trackHistory=true` until it is on. Limit 20 tracked fields
   (sandbox: 0 tracked before this project).
4. Enable **Translation Workbench** and add Hebrew (`iw`) as an active language. All labels are English (D35); the Hebrew text is
   the `iw` translation in `objectTranslations/*-iw`, `translations/iw.translation-meta.xml` and `standardValueSetTranslations/*-iw`,
   and it fails to deploy without this step. Users who should see Hebrew need **Language = Hebrew** on their user record.
5. Check the action of `Standard_Contact_Duplicate_Rule` in Setup: it must not **Block** (org-discovery R5).

### Integration user
6. Create `integration.donations@<org>`: Salesforce Integration license, profile `Minimum Access - API Only Integrations`,
   **TimeZoneSidKey = Asia/Jerusalem**, Locale `he_IL`. Assign PS `Donations_Integration` (Prompt 2).

### Credentials (values never in the repo)
7. **Cardcom credentials.** Setup → Named Credentials → External Credentials → `Cardcom_EC` → Principals → `CardcomTerminal` →
   Authentication Parameters: add `ApiName` and `ApiPassword` (exact names; the request body uses
   `{!$Credential.Cardcom_EC.ApiName}` / `{!$Credential.Cardcom_EC.ApiPassword}`). The named principal and the Named Credential
   `Cardcom` (`https://secure.cardcom.solutions`, formulas allowed in the body only) are deployed as metadata; the values never are.
   - Sandbox: Cardcom's public test terminal — terminal number, ApiName and ApiPassword are in `CLAUDE.md` B5.0א (terminal `1001`).
     They're public, but B5.0א says not to copy them anywhere else in the repo, so this README only points to them.
   - Production: the client's terminal.
   - Principal access is granted only through `Donations_Integration`.
   - **Second terminal (D39, optional).** The client's main terminal doesn't clear Diners cards, and their second terminal doesn't
     clear American Express. Both terminals are in one Cardcom account, so the same `Cardcom_EC` credential (ApiName/ApiPassword)
     serves both; nothing more to enter here. To take both: set
     `Cardcom_Setting__mdt.Default.Secondary_Terminal_Number__c`, and turn the Diners option on in WordPress
     (`ORG_DONATION_DINERS`, `docs/wp-install.md`). Empty `Secondary_Terminal_Number__c` = one terminal, nothing else changes.
     A token is charged only on the terminal that created it: the pledge keeps it in `Cardcom_Terminal__c`.
8. **Donor-link secret.** Setup → Custom Metadata Types → Donor Link Setting → Manage Records → `Default`: set `Secret__c` to 64
   random hex characters (for example `openssl rand -hex 32`). Leave `Previous_Secret__c` empty until the first rotation.
   The type is Protected and the deployed record has an empty secret.
9. **`Cardcom_Setting__mdt.Default` values.** The deployed record has the B2.6 defaults. Fill in by hand per org:
   `Terminal_Number__c` (sandbox `1001`, production the client's), `Integration_User_Id__c` (18-char Id of the integration user),
   `Failure_Notify_Emails__c` (Q7), `Org_Wide_Email_Address__c`, `Terms_Url__c` (Q8), and replace the `ORG` placeholders in
   `Donor_Portal_Base_Url__c`, `Webhook_Url__c` and `Allowed_Return_Hosts__c`. `Default_Account_Id__c` stays empty (org-discovery D-3).

### External Client App, Site, email
10. **External Client App `WP_Donations`** (Part C D27, replaces B3.2's Connected App). Created in Setup, not deployed: its OAuth
    policies name the org's integration user, and its global OAuth settings hold the consumer key.
    1. Setup → External Client App Manager → New External Client App. Name `WP Donations`, API name `WP_Donations`, contact email,
       Distribution State **Local**.
    2. API (Enable OAuth): callback URL `https://login.salesforce.com/services/oauth2/success` (not used), OAuth scope
       "Manage user data via APIs (`api`)" only. Flow Enablement: **Enable JWT Bearer Flow** and upload the public certificate
       (`server.crt`, see 5). Create.
    3. Policies → Edit → OAuth Policies: Permitted Users = "Admin approved users are pre-authorized", select permission set
       `Donations_Integration` (assigned to the integration user, step 6); IP Relaxation = **Enforce IP restrictions**. Save.
    4. Network access for the WP server's outgoing IP (Q11): Setup → Network Access, or the integration user's profile Login IP Ranges.
    5. Key pair (D31), made once on a trusted machine:
       `openssl req -x509 -newkey rsa:2048 -nodes -keyout server.key -out server.crt -days 730 -subj "/CN=WP_Donations"`.
       `server.crt` goes into the app (2). `server.key` goes only to the WordPress server, **outside the web root, `chmod 600`, never
       committed** (`*.key` is in `.gitignore`). No client secret is used.
       Settings → OAuth Settings → Consumer Key → `wp-config.php` (B7.3):
       ```php
       define('ORG_SF_LOGIN_URL', 'https://test.salesforce.com');   // production: https://login.salesforce.com
       define('ORG_SF_CLIENT_ID', '<Consumer Key of ECA WP_Donations>');
       define('ORG_SF_USERNAME',  'integration.donations@ato770.com.atosandbox');
       define('ORG_SF_KEY_PATH',  '/path/outside/webroot/server.key');
       ```
    6. Check: the donation form page loads the Cardcom iframe; a failure logs `[orgdon] SF token failure: <HTTP code>` or
       `[orgdon] SF key unreadable` (never the key, JWT or token). The Apex REST base is the `instance_url` returned with the token.
11. **Salesforce Site `cardcom`** (B3.3), created in Setup (its guest user is org-specific):
    1. Setup → Sites: register a Sites domain if there is none, then New: label `cardcom`, name `cardcom`, default web address `cardcom`,
       Active Site Home Page `InMaintenance`, Clickjack Protection "Allow framing by the same origin only". Activate.
    2. Public Access Settings: leave the guest profile with no object access. Assign permission set `Donations_Site_Guest` to the site's
       guest user (it grants only: create `Cardcom_Webhook_Log__c` rows, publish `Cardcom_Lp_Event__e`, run `CardcomWebhookResource`).
    3. Setup → Sharing Settings: keep "Secure guest user record access" on; no sharing rules for the guest.
    4. Put the webhook URL `https://<domain>.my.salesforce-sites.com/cardcom/services/apexrest/cardcom/webhook` into
       `Cardcom_Setting__mdt.Default.Webhook_Url__c` (step 9). Check: a POST with `{"LowProfileId":"test-0000000001"}` returns 200
       and creates a `Cardcom_Webhook_Log__c` row.
12. Verify an **Org-Wide Email Address** for staff alerts and donor emails and allow the integration user to use it. Email
    Deliverability = All email.

### After deploy
13. **Custom-setting defaults.** Custom-setting data isn't metadata, so the deploy can't create the Org Default records. Run once per org
    (it skips records that already exist):

```bash
sf apex run --target-org <alias> --file scripts/apex/init-settings.apex
```

14. **Permission sets** (B2.7): assign `Donations_Integration` to the integration user, `Donations_Admin` to the data/finance managers,
      `Donations_Staff` to fundraising staff, and `Donations_Site_Guest` to the guest user of Site `cardcom` (Prompt 3).
    `Donations_Internal_Read` (optional) is for internal users who only need to look at the data (support, BI, auditors): read on
    pledge Opportunities (`Type = Daily Donation Pledge`), Contact donor fields, `Charge__c`, `Monthly_Receipt__c`,
    `Card_Change_Request__c`, `Pledge_Card_History__c`, `Pledge_Change_Log__c`, `Donor_Link_Use__c`, `Reconciliation_Issue__c` and
    `Cardcom_Webhook_Log__c`; nothing editable, no actions. It never includes `Token__c` (pledge and card history), the Israeli ID
    (`Donor_Tax_Id__c`) or its hash, and no settings, custom metadata or the donor-link secret. Give the
    integration user the "Salesforce API Integration" permission set license first, then check it can be assigned `Donations_Integration`.
15. **Opportunity record type and sales process (D34).** Pledges are identified by `Type = Daily Donation Pledge`, not by a record type.
    The org's only Opportunity record type is the former `Micro_Donation_Pledge` (renamed "הזדמנות"; Salesforce won't deactivate the
    last active one), so every Opportunity uses it. Its sales process `Micro_Donation_Process` must list **every** stage: Setup →
    Object Manager → Opportunity → Sales Processes → `Micro_Donation_Process` → Edit → move the standard stages (Prospecting … Closed
    Won/Lost) into Selected Values next to the 5 pledge stages, default Prospecting. The API can't change a sales process (manual).
    In a new org: either reuse an existing record type or deploy `Micro_Donation_Pledge` with a process that has all stages.
16. **Page layout assignment.** Setup → Object Manager → Opportunity → Page Layouts → Page Layout Assignment: the layout assigned to
    the record type is shown for every Opportunity. Use a layout that has both the pledge fields and the regular deal fields (or keep
    the org's layout and add the pledge section). Layout assignments live in profiles, which this repo doesn't deploy.
17. **Activate the record page.** Lightning App Builder → `Pledge_Record_Page` (label "עמוד הוראת תרומה יומית") → Activation →
    assign it to the Opportunity record type (D34). The actions הפסקת חיובים / חידוש חיובים / ביטול הוראה / ביטול קישורי תורם and the
    failure banner show only when `Type = Daily Donation Pledge`, by stage, and only to users with `Stop_Pledge_Charges`
    (`Donations_Admin`). Regular Opportunities see the details and tabs only.
18. **Field history on `StageName`** (optional). Part C lists it, but Opportunity already records every stage change in Stage History
    (`OpportunityHistory`) automatically. Turn on Field History for `StageName` in Setup only if you also want it in the field-history
    list; it counts toward the limit of 20.
19. **Contact layout section** (B2.8): add a "תורם מיקרו" section to the existing "Contact Layout" with `Donor_Source__c`,
    `Needs_Review__c`, `Review_Reason__c`, the org's existing `Israeli_Id__c` (not `Donor_Tax_Id__c`, N106), and the related list
    "הוראות תרומה יומית" (`Donor_Pledges`). Done by hand because deploying the repo's Contact layout would overwrite the org's existing one;
    or retrieve the org's own layout and let `scripts/prod/patch-contact-layout.py` add only these parts (+ Monthly Receipts and the
    action "Create Monthly Receipt"), then deploy that one file (N107).
20. **Platform event subscribers** (B6.3, B6.9.2, N42). `CardcomLpEventTrigger`, `ChargeSuccessTrigger` and
    `DonationSetupCommandTrigger` must run as the integration user: the first so its job can use the Cardcom credential, the second so
    donor emails go out from the org-wide address, the third so scheduled jobs belong to that user. PlatformEventSubscriberConfig has no Setup page and names an org-specific user, so it is a template outside
    `force-app`. Deploy it once per org (a real deploy, after the trigger is deployed):

```bash
scripts/deploy-pe-subscriber.sh <alias> integration.donations@<org>
```

21. **Normalize existing Contacts, then activate the donor rules** (B10 step 12). Matching Rule `Donor_Contact_Match` and Duplicate
    Rule `Donor_Contact_Duplicate` are deployed **inactive**. First run the backfill as an admin and wait for it to finish:

```bash
sf apex run --target-org <alias> --file scripts/apex/normalize-contacts.apex
```

    Then Setup → Matching Rules → `Donor Contact Match` → Activate (wait for the activation email), then Setup → Duplicate Rules →
    `Donor Contact Duplicate` → Activate.
22. **Scheduling runs as the integration user** (spec-consistency N42). Scheduled jobs run as the user who schedules them, and the
    jobs call Cardcom, which only the integration user may. Nobody schedules directly: `DonationSetup.request(...)` publishes a
    `Donation_Setup_Command__e` whose trigger runs as the integration user (subscriber config `DonationSetupSubscriber`, step 20).
    Check after step 20: Setup → Platform Events → Donation Setup Command → Subscriptions shows `DonationSetupCommandTrigger` running as
    the integration user, and that user's TZ is Asia/Jerusalem (step "Integration user").
23. **Charge schedule** (B9). Before the first run, allow deploys while jobs are scheduled: Setup → Deployment Settings → "Allow
    deployments of components when corresponding Apex jobs are pending or in progress". Otherwise every later deploy of a class used by
    a scheduled job fails. Then, as any admin:

```bash
sf apex run --target-org <alias> --file scripts/apex/schedule-donations.apex
```

    It asks the integration user to schedule all 14 jobs: the 4 charge runs (AM, PM, Eve AM, Eve PM on SUN-FRI;
    `ChargeCalendar.shouldRun` decides), retries, the 4 LP sweepers, receipts, reconciliation, daily alerts and log clean-up. Staff get
    "זמני חיוב עודכנו", or "זמני החיוב לא עודכנו" with the reason. Check in Setup → Scheduled Jobs that the jobs are submitted by the
    integration user. (`scripts/apex/schedule-lp-sweeper.apex` is only for a partial set-up and must run as the integration user.)
24. **"Apply charge schedule" button** (B9.1). Times in `Charge_Settings__c` only take effect after re-scheduling. Add the screen flow
    `Apply_Charge_Schedule` ("החלת זמני חיוב") where admins work, for example: App Manager → the app → Utility Items → Add → Flow →
    `Apply_Charge_Schedule`. It runs only for users with `Manage_Charge_Schedule` (in `Donations_Admin`). It checks the settings at once
    and hands the re-schedule to the integration user (same event as step 23); the result arrives by email within a minute.

25. **Reports and dashboard** (Prompt 11, folder `Donations`). Deployed as metadata: 13 reports, 4 custom report types, and the
    dashboard "תרומות מיקרו". Then by hand:
    - **Folder access:** both folders are shared View with all internal users; give `Donations_Admin` users "Manage Reports in Public
      Folders" (or Manage access on the folders) if they should edit them. Report rows still follow object/field permissions.
    - **Dashboard running user:** it is a dynamic dashboard ("view as the logged-in user"). If the org has no dynamic dashboards left
      (Enterprise edition: 5), edit it and set a fixed running user — the integration user is not a good choice (API only).
    - **Duplicate contacts report** ("רשומות כפולות"): Reports → New → report type "רשומות כפולות" (`Duplicate_Contacts`) → filter
      Duplicate Rule = `Donor_Contact_Duplicate`, group by Duplicate Record Set → save in `Donations`. Not shipped as metadata because
      columns of reports on custom report types can't be checked without the org (N83).
    - **Report types `Micro_Pledges_With_Charges` and `Donors_With_Pledges` (D34):** they now offer the Opportunity `Type` column
      instead of `RecordTypeId`. The API can't update a report type, so deploy them with `sf project deploy start` or add `Type` to
      the Opportunity section by hand (Setup → Report Types → Edit Layout). Reports built on them must filter `Type = Daily Donation Pledge`.
    - **Repeated failures threshold:** the report and list view use 3 (the default of `Max_Consecutive_Failures__c`); change their filter if X changes.
    - **Dashboard on the home page / app:** optional, Lightning App Builder → Dashboard component → "תרומות מיקרו".

### Operations (charge engine)
- **Emergency stop:** set `Charge_Settings__c.Charging_Enabled__c = false`. No run plans charges and the dispatcher sends nothing,
  retries included; Pending charges wait. Setting it back to true resumes with the next scheduled run or retry sweep.
- **After a Cardcom configuration error** (wrong API user/password, B6.13 E21): fix the credential, then as the integration user
  `ChargeAdmin.requeueFailedConfig(Date.today());` — it creates one new attempt per Config-failed charge of that day and starts the chain.
- **Simulated run** (sandbox, B11): `ChargePlanner.plan(Date.newInstance(2026, 11, 4), 'AM');` plans and starts charging immediately.
- **Nightly reconciliation** (B6.12, 02:30 by default, `Charge_Settings__c.Reconcile_Time__c`): compares yesterday's Success charges with
  Cardcom `ListTransactions` by TranzactionId. Open issues are in the report "פערי התאמה פתוחים" (folder Donations) and the list view of the
  same name on Reconciliation Issues; staff set `Status__c` to Resolved or Ignored (a re-run never reopens them). Staff get one email a day
  while issues are open. To re-run a day: `ReconciliationJob.enqueue(Date.newInstance(2026, 11, 5));`. If the terminal
  also carries non-donation sales, set `Cardcom_Setting__mdt.Default.Recon_Report_Unknown__c = false` to stop "Missing_In_Salesforce" issues.
  If Cardcom's list holds none of the day's TranzactionIds (empty, or another terminal's deals — seen in the sandbox, N86), nothing is
  compared against it: each Success charge is looked up by its key instead (`GetTransactionByExternalUniqTran`, chained 40 per job),
  issues open only for charges Cardcom doesn't find, and staff get the email "התאמה לילית: רשימת העסקאות מ-Cardcom לא זמינה" once a day.
- **Monthly receipt** (B6.11, daily at `Receipt_Time__c` from `Receipt_Day_Of_Month__c` to the 10th, skipping Shabbat and holidays): one Cardcom
  donation receipt per donor for last month's successful charges. Failed receipts are in the list view "קבלות שנכשלו" and the daily staff
  email; after fixing the cause press "שליחה חוזרת" on the receipt (safe — the same ExternalId returns the same document). Go-live checks:
  `docs/receipt-go-live-checklist.md`.
- **Log clean-up** (Sunday 03:00): deletes webhook logs older than 90 days and empties `Raw_Response__c`/`Raw_Request__c` on charges and
  receipts older than 90 days (B9, N73).

### Donor emails and links (Prompt 8)
- **Texts:** Setup → Custom Labels → category `Donations`: `Donation_Org_Name`, `Donation_Impact_Sentence`, `Donation_Contact_Phone`,
  `Donation_Contact_Email`, `Donation_Signer_Name` (placeholders from B13.0; final wording Q8). The thank-you email layout is the Classic
  email template `Donor_Charge_Thanks` (folder Donations); keep its `{{…}}` placeholders.
- **Sender:** `Cardcom_Setting__mdt.Default.Org_Wide_Email_Address__c` = a verified Org-Wide Email Address the integration user may use.
- **Deliverability:** Setup → Deliverability → All email (sandboxes default to "System email only", which blocks donor emails).
- **Links:** `Donor_Portal_Base_Url__c` = the WordPress page with `[org_donor_portal]`; `Donor_Link_Setting__mdt.Default.Secret__c` must be
  set (step 8) — without it no email is sent (the charges get `Donor_Email_Status__c = Failed`).
- **Daily budget:** when fewer than 200 single emails are left for the day, thank-you emails are skipped (Failed) and staff get one alert (B6.9.5, Q9).
- **Rotating the link secret** (B6.9.1): copy `Secret__c` into `Previous_Secret__c`, put a new value in `Secret__c`; after a month clear
  `Previous_Secret__c` (old links stop working). To revoke one donor's links use the "ביטול קישורי תורם" button.

### Org settings to record (do not change)
Recorded from the Ato Dev sandbox on 2026-11-02 (`docs/org-discovery.md`); re-check on production.
- OWD: Opportunity **Public Read Only**, Account **Public Read/Write**, Contact **Controlled by Parent** (C2 rule 5).
- No Shield Platform Encryption detected: encrypted fields use **Classic Encrypted Text** (max 175 chars, not filterable, masked).
  `MetadataSmokeTest.encryptedFieldsAreNotFilterable` records the scheme in its debug log and fails if a field is filterable.
- Every new Contact gets a "{First} {Last} Household" Account from the org's flow `Create_New_Account_When_Creating_A_Contact`.
- All users have language `en_US`, so they see the English stage labels ("Pending_Verification", "Active"…; a stage label can't be renamed by a deploy, so the repo keeps the label the org already has). The Hebrew labels from
  C1 appear only for users whose language is Hebrew.

## Validating (no deploy)

`sf project deploy validate` is a check-only deploy: it compiles and runs the tests in the target org, then rolls everything back.
Do this only against a sandbox, and only after manual steps 3 and 4 above (field history, Translation Workbench).

1. Retrieve the org's standard value sets into a scratch folder and compare them with the repo (E14):

```bash
sf project retrieve start --target-org <alias> --manifest manifest/retrieve-standard-value-sets.xml --output-dir /tmp/svs-check
```

```bash
diff -r "$(find /tmp/svs-check -type d -name standardValueSets)" force-app/main/default/standardValueSets
```

   Apart from formatting, the diff must show only added values: 5 stages in `OpportunityStage`, `Donor` in `ContactRole`. Anything
   else (a value missing from the repo, a changed probability) means the org changed since 2026-11-02: update the repo file from the
   retrieved one first.

2. Validate the whole source tree and run all local tests (Prompts 1 and 2 together; the layout and record page need Prompt 2's
   `Charge__c` and `Pledge_Change_Log__c`):

```bash
sf project deploy validate --target-org <alias> --source-dir force-app --test-level RunLocalTests
```

Credentials, CMDT values and custom-setting records are post-deploy steps (7–9, 13); the validation doesn't need them.
