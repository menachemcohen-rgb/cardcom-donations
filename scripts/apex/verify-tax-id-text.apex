// N127 — check after TaxIdTextBackfillBatch. Read-only. Prints COUNTS only, never an ID number.
// Run (Execute Anonymous): sf apex run --target-org <alias> --file scripts/apex/verify-tax-id-text.apex
// Expected: every "starts with *" count = 0, "not 9 digits" = 0, and Contact text count = Contact hash count.
// In production most hashes come from the org's Israeli_Id__c (decision D-1, ~4,750 of 4,808 on 3.12.2026), so the raw counts
// differ by design; the line "hash without Israeli_Id__c" is the comparable number (Contacts hashed from the form's ID only).
// Any other gap = Contacts not copied (see the batch's debug line: masked / invalid / failed).
String t = MicroPledges.TYPE;
Integer cText = [SELECT COUNT() FROM Contact WHERE Donor_Tax_Id_Text__c != NULL];
Integer cStar = [SELECT COUNT() FROM Contact WHERE Donor_Tax_Id_Text__c LIKE '*%'];
Integer cHash = [SELECT COUNT() FROM Contact WHERE Tax_Id_Hash__c != NULL];
Integer cTextNoHash = [SELECT COUNT() FROM Contact WHERE Donor_Tax_Id_Text__c != NULL AND Tax_Id_Hash__c = NULL];
Integer cHashNoText = [SELECT COUNT() FROM Contact WHERE Donor_Tax_Id_Text__c = NULL AND Tax_Id_Hash__c != NULL];
Integer cHashFormOnly = -1;
try {
  cHashFormOnly = Database.countQuery('SELECT COUNT() FROM Contact WHERE Tax_Id_Hash__c != NULL AND Israeli_Id__c = NULL');
} catch (Exception e) { /* org without Israeli_Id__c */ }
Integer cTextNoLegacy = -1;
try {
  cTextNoLegacy = Database.countQuery('SELECT COUNT() FROM Contact WHERE Donor_Tax_Id_Text__c != NULL AND Israeli_Id__c = NULL');
} catch (Exception e) { /* org without Israeli_Id__c */ }
Integer oText = [SELECT COUNT() FROM Opportunity WHERE Type = :t AND Donor_Tax_Id_Text__c != NULL];
Integer oStar = [SELECT COUNT() FROM Opportunity WHERE Type = :t AND Donor_Tax_Id_Text__c LIKE '*%'];
Integer cBad = 0, oBad = 0;
for (Contact c : [SELECT Donor_Tax_Id_Text__c FROM Contact WHERE Donor_Tax_Id_Text__c != NULL LIMIT 40000])
  if (!Pattern.matches('[0-9]{9}', c.Donor_Tax_Id_Text__c)) cBad++;
for (Opportunity o : [SELECT Donor_Tax_Id_Text__c FROM Opportunity WHERE Type = :t AND Donor_Tax_Id_Text__c != NULL LIMIT 9000])
  if (!Pattern.matches('[0-9]{9}', o.Donor_Tax_Id_Text__c)) oBad++;
System.debug(LoggingLevel.WARN, 'N127 Contact: text=' + cText + ' startsWithStar=' + cStar + ' not9digits=' + cBad
  + ' hash=' + cHash + ' textWithoutHash=' + cTextNoHash + ' hashWithoutText=' + cHashNoText
  + ' => text==hash: ' + (cText == cHash)
  + ' | without Israeli_Id__c: text=' + cTextNoLegacy + ' hash=' + cHashFormOnly + ' => equal: ' + (cTextNoLegacy == cHashFormOnly));
System.debug(LoggingLevel.WARN, 'N127 Opportunity (pledges): text=' + oText + ' startsWithStar=' + oStar + ' not9digits=' + oBad);
