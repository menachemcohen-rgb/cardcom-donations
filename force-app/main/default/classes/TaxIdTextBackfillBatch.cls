/**
 * N127 — one-off copy of the Israeli ID from the encrypted Donor_Tax_Id__c to the text Donor_Tax_Id_Text__c, first on Contact,
 * then (chained from finish) on the pledge Opportunities (Type = Daily Donation Pledge, D24).
 *
 * A record is copied only when the text field is blank and the encrypted one is not. Only exactly 9 digits are copied: Apex reads
 * an encrypted field masked (e.g. *****6782) for a user without "View Encrypted Data", and a mask must never become the ID.
 * Therefore it refuses to run unless the running user has "View Encrypted Data" (profile or permission set).
 *
 * Run (Execute Anonymous, as a user with View Encrypted Data):
 *   TaxIdTextBackfillBatch.run(false);   // copy
 *   TaxIdTextBackfillBatch.run(true);    // dry run: counts only, no update
 * Counts (never values) go to the debug log (finish). Check the result with scripts/apex/verify-tax-id-text.apex.
 * Encrypted fields are never filtered in SOQL (E15/E16): the check is done in Apex.
 */
public without sharing class TaxIdTextBackfillBatch implements Database.Batchable<SObject>, Database.Stateful {
  public class BackfillException extends Exception {
  }

  @TestVisible
  static Boolean viewEncryptedOverride;

  final String objectName; // 'Contact' | 'Opportunity'
  final Boolean dryRun;
  final Boolean canView; // checked when the job is created (as the user who starts it)
  @TestVisible
  Integer copied = 0,
    masked = 0,
    invalid = 0,
    failed = 0;

  public TaxIdTextBackfillBatch(String objectName, Boolean dryRun) {
    if (objectName != 'Contact' && objectName != 'Opportunity')
      throw new BackfillException('objectName must be Contact or Opportunity');
    this.objectName = objectName;
    this.dryRun = dryRun == true;
    this.canView = canViewEncrypted();
  }

  /** Starts with Contact; Opportunity follows from finish(). */
  public static Id run(Boolean dryRun) {
    assertCanViewEncrypted();
    return Database.executeBatch(new TaxIdTextBackfillBatch('Contact', dryRun), 200);
  }

  public static Boolean canViewEncrypted() {
    if (viewEncryptedOverride != null)
      return viewEncryptedOverride;
    // Profile permissions are included: every profile owns a permission set with an assignment.
    return [
        SELECT COUNT()
        FROM PermissionSetAssignment
        WHERE AssigneeId = :UserInfo.getUserId() AND PermissionSet.PermissionsViewEncryptedData = TRUE
      ] > 0;
  }

  static void assertCanViewEncrypted() {
    if (!canViewEncrypted())
      throw new BackfillException('The running user needs the "View Encrypted Data" permission. Nothing was copied.');
  }

  public Database.QueryLocator start(Database.BatchableContext bc) {
    if (!canView)
      throw new BackfillException('The running user needs the "View Encrypted Data" permission. Nothing was copied.');
    if (objectName == 'Contact')
      return Database.getQueryLocator([SELECT Id, Donor_Tax_Id__c FROM Contact WHERE Donor_Tax_Id_Text__c = NULL]);
    String pledgeType = MicroPledges.TYPE;
    return Database.getQueryLocator([SELECT Id, Donor_Tax_Id__c FROM Opportunity WHERE Type = :pledgeType AND Donor_Tax_Id_Text__c = NULL]);
  }

  public void execute(Database.BatchableContext bc, List<SObject> scope) {
    List<SObject> upd = new List<SObject>();
    for (SObject r : scope) {
      String old = (String) r.get('Donor_Tax_Id__c');
      if (String.isBlank(old))
        continue;
      old = old.trim();
      if (old.startsWith('*')) {
        masked++;
        continue;
      }
      if (!Pattern.matches('[0-9]{9}', old)) {
        invalid++;
        continue;
      }
      SObject u = r.getSObjectType().newSObject(r.Id);
      u.put('Donor_Tax_Id_Text__c', old);
      upd.add(u);
    }
    if (upd.isEmpty())
      return;
    if (dryRun) {
      copied += upd.size();
      return;
    }
    Database.DMLOptions o = new Database.DMLOptions();
    o.DuplicateRuleHeader.allowSave = true;
    o.OptAllOrNone = false;
    Database.SaveResult[] res = Database.update(upd, o);
    for (Integer i = 0; i < res.size(); i++) {
      if (res[i].isSuccess()) {
        copied++;
      } else {
        failed++;
        // Id and error only — never the value
        System.debug(LoggingLevel.ERROR, 'TaxIdTextBackfill failed ' + upd[i].Id + ': ' + res[i].getErrors()[0].getMessage());
      }
    }
  }

  public void finish(Database.BatchableContext bc) {
    System.debug(
      LoggingLevel.WARN,
      'TaxIdTextBackfill ' +
        objectName +
        (dryRun ? ' (dry run)' : '') +
        ': copied=' +
        copied +
        ' masked=' +
        masked +
        ' invalid=' +
        invalid +
        ' failed=' +
        failed
    );
    if (objectName == 'Contact' && !Test.isRunningTest())
      Database.executeBatch(new TaxIdTextBackfillBatch('Opportunity', dryRun), 200);
  }
}
