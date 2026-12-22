// N134, one-off, production. Run as a user with Donations Integration, outside a charge run:
//   sf apex run -o prod -f scripts/apex/fix-recon-gaps-n134.apex      (or paste into Developer Console > Execute Anonymous)
// 1. CHG-00004664 and CHG-00004786: Amount__c 12.833 -> 12.83 (what Cardcom charged). VR_Charge_Immutable_After_Final blocks an
//    amount change on a Success charge, so they go Success -> Processing -> Success; this also recalculates the pledge roll-up.
// 2. REC-001136 and REC-001137 -> Resolved.
// 3. Open Missing_In_Salesforce issues of 9-16.11.2026 -> Ignored.
// One transaction: any failed check throws and nothing is saved. A second run changes nothing (it stops at the first check).
List<Charge__c> charges = [
  SELECT Id, Name, Pledge__c, Amount__c, Status__c
  FROM Charge__c
  WHERE Cardcom_Tranzaction_Id__c IN ('274601522', '274658017') AND Name IN ('CHG-00004664', 'CHG-00004786')
  AND Status__c = 'Success' AND Monthly_Receipt__c = NULL
  FOR UPDATE
];
Assert.areEqual(2, charges.size(), 'Expected the 2 charges, Success and without a receipt');
for (Charge__c c : charges) {
  Assert.areEqual(12.833, c.Amount__c, c.Name + ': already fixed or changed');
  c.Status__c = 'Processing';
}
update charges;
for (Charge__c c : charges) {
  c.Amount__c = 12.83;
  c.Status__c = 'Success';
}
update charges;

List<Reconciliation_Issue__c> mismatches = [
  SELECT Id, Charge__r.Name
  FROM Reconciliation_Issue__c
  WHERE Name IN ('REC-001136', 'REC-001137') AND Issue_Type__c = 'Amount_Mismatch' AND Status__c = 'Open'
];
Assert.areEqual(2, mismatches.size(), 'Expected 2 open Amount_Mismatch issues');
for (Reconciliation_Issue__c r : mismatches) {
  r.Status__c = 'Resolved';
  r.Resolution_Notes__c = 'בהוראה הוזן סכום עם 3 ספרות אחרי הנקודה (12.833); קארדקום חייב 12.83. סכום החיוב ' + r.Charge__r.Name + ' תוקן ל-12.83.';
}
update mismatches;

List<Reconciliation_Issue__c> unknown = [
  SELECT Id
  FROM Reconciliation_Issue__c
  WHERE Issue_Type__c = 'Missing_In_Salesforce' AND Status__c = 'Open'
  AND Business_Date__c >= 2026-11-09 AND Business_Date__c <= 2026-11-16
];
Assert.areEqual(1136, unknown.size(), 'Expected 1136 open Missing_In_Salesforce issues');
for (Reconciliation_Issue__c r : unknown) {
  r.Status__c = 'Ignored';
  r.Resolution_Notes__c = 'עסקה במסוף שאינה מחיובי התרומה היומית; נרשמה לפני צמצום ההתאמה (9–16.11.2026). נסגר 22.12.2026.';
}
update unknown;

for (Charge__c c : [SELECT Name, Amount__c, Status__c FROM Charge__c WHERE Id IN :charges]) {
  Assert.areEqual(12.83, c.Amount__c, c.Name);
  Assert.areEqual('Success', c.Status__c, c.Name);
}
Opportunity p = [SELECT Pledge_Number__c, Total_Collected__c FROM Opportunity WHERE Id = :charges[0].Pledge__c];
Assert.areEqual(p.Total_Collected__c.setScale(2), p.Total_Collected__c, 'Pledge total not recalculated');
System.debug('DONE ' + p.Pledge_Number__c + ' total ' + p.Total_Collected__c + '; closed ' + (mismatches.size() + unknown.size()));
