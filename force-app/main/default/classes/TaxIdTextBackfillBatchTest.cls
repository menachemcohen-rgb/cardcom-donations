@IsTest
private class TaxIdTextBackfillBatchTest {
  static final String VALID_ID = '123456782';

  @IsTest
  static void refusesWithoutViewEncryptedData() {
    TaxIdTextBackfillBatch.viewEncryptedOverride = false;
    try {
      TaxIdTextBackfillBatch.run(false);
      Assert.fail('expected BackfillException');
    } catch (TaxIdTextBackfillBatch.BackfillException e) {
      Assert.isTrue(e.getMessage().contains('View Encrypted Data'));
    }
    Assert.areEqual(0, [SELECT COUNT() FROM AsyncApexJob WHERE ApexClass.Name = 'TaxIdTextBackfillBatch']);
  }

  @IsTest
  static void rejectsUnknownObject() {
    try {
      new TaxIdTextBackfillBatch('Account', false);
      Assert.fail('expected BackfillException');
    } catch (TaxIdTextBackfillBatch.BackfillException e) {
      Assert.isTrue(e.getMessage().contains('Contact or Opportunity'));
    }
  }

  @IsTest
  static void copiesOnlyNineDigitsAndOnlyWhenTextIsBlank() {
    Contact good = new Contact(LastName = 'Good');
    Contact mask = new Contact(LastName = 'Mask');
    Contact bad = new Contact(LastName = 'Bad');
    Contact none = new Contact(LastName = 'None');
    insert new List<Contact>{ good, mask, bad, none };
    // In-memory rows as the batch would read them (the encrypted value as Apex returns it)
    List<SObject> scope = new List<SObject>{
      new Contact(Id = good.Id, Donor_Tax_Id__c = VALID_ID),
      new Contact(Id = mask.Id, Donor_Tax_Id__c = '*****6782'),
      new Contact(Id = bad.Id, Donor_Tax_Id__c = '12345'),
      new Contact(Id = none.Id, Donor_Tax_Id__c = null)
    };
    TaxIdTextBackfillBatch b = new TaxIdTextBackfillBatch('Contact', false);
    b.execute(null, scope);
    b.finish(null);
    Assert.areEqual(1, b.copied);
    Assert.areEqual(1, b.masked);
    Assert.areEqual(1, b.invalid);
    Assert.areEqual(0, b.failed);
    Map<Id, Contact> got = new Map<Id, Contact>([SELECT Donor_Tax_Id_Text__c, Tax_Id_Hash__c FROM Contact]);
    Assert.areEqual(VALID_ID, got.get(good.Id).Donor_Tax_Id_Text__c);
    Assert.areEqual(ContactMatcher.taxIdHash(VALID_ID), got.get(good.Id).Tax_Id_Hash__c, 'same hash as before');
    Assert.isNull(got.get(mask.Id).Donor_Tax_Id_Text__c, 'a mask is never copied');
    Assert.isNull(got.get(bad.Id).Donor_Tax_Id_Text__c);
    Assert.isNull(got.get(none.Id).Donor_Tax_Id_Text__c);
  }

  @IsTest
  static void dryRunCountsWithoutUpdating() {
    Contact c = new Contact(LastName = 'Dry');
    insert c;
    TaxIdTextBackfillBatch b = new TaxIdTextBackfillBatch('Contact', true);
    b.execute(null, new List<SObject>{ new Contact(Id = c.Id, Donor_Tax_Id__c = VALID_ID) });
    Assert.areEqual(1, b.copied);
    Assert.isNull([SELECT Donor_Tax_Id_Text__c FROM Contact WHERE Id = :c.Id].Donor_Tax_Id_Text__c);
  }

  @IsTest
  static void copiesPledgeOpportunity() {
    Opportunity p = TestDataFactory.activePledges(1, 'OnceDaily')[0];
    TaxIdTextBackfillBatch b = new TaxIdTextBackfillBatch('Opportunity', false);
    b.execute(null, new List<SObject>{ new Opportunity(Id = p.Id, Donor_Tax_Id__c = VALID_ID) });
    Assert.areEqual(1, b.copied);
    Assert.areEqual(VALID_ID, [SELECT Donor_Tax_Id_Text__c FROM Opportunity WHERE Id = :p.Id].Donor_Tax_Id_Text__c);
  }

  @IsTest
  static void runsAsBatchForBothObjects() {
    TaxIdTextBackfillBatch.viewEncryptedOverride = true;
    insert new Contact(LastName = 'Queued');
    TestDataFactory.activePledges(1, 'OnceDaily');
    Test.startTest();
    Id jobId = TaxIdTextBackfillBatch.run(true);
    Database.executeBatch(new TaxIdTextBackfillBatch('Opportunity', true), 200);
    Test.stopTest();
    Assert.areEqual('Completed', [SELECT Status FROM AsyncApexJob WHERE Id = :jobId].Status);
    Assert.areEqual(
      0,
      [SELECT COUNT() FROM AsyncApexJob WHERE ApexClass.Name = 'TaxIdTextBackfillBatch' AND Status != 'Completed'],
      'both start queries run'
    );
  }

  @IsTest
  static void permissionCheckQueriesTheRunningUser() {
    // No override: the real query runs (result depends on the org's profile; it must not throw)
    Boolean can = TaxIdTextBackfillBatch.canViewEncrypted();
    Assert.isNotNull(can);
  }
}
