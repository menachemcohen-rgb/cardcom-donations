/** ATA-16 (N128): declined charges accumulate on the pledge and are collected by its next charge. */
@IsTest
private class OutstandingRecoveryTest {
  static final Date WED = Date.newInstance(2026, 11, 4);

  static void setup() {
    TestDataFactory.chargeEngine(TestDataFactory.WED_0800);
    ChargeErrorClassifier.overrideMap = new Map<Integer, String>{ 4 => 'Card_Declined', 36 => 'Card_Dead', 6000 => 'Retryable' };
  }

  static void run(List<Charge__c> cs) {
    List<Id> ids = new List<Id>();
    for (Charge__c c : cs)
      ids.add(c.Id);
    Test.startTest();
    System.enqueueJob(new ChargeQueueable(ids));
    Test.stopTest();
  }

  /** An earlier declined final failure already counted in the outstanding amount (inserted). */
  static Charge__c debt(Opportunity p, Date d, String slot, Decimal amount) {
    Charge__c c = TestDataFactory.charge(p, d, slot);
    c.Amount__c = amount;
    c.Attempt_Number__c = 3;
    c.Attempt_Key__c = c.ExternalUniqTranId__c + '-A3';
    c.Status__c = 'Failed';
    c.Is_Final_Failure__c = true;
    c.Error_Category__c = 'Card_Declined';
    c.Error_Code__c = '4';
    c.Executed_At__c = Datetime.newInstance(d, Time.newInstance(10, 0, 0, 0));
    c.Added_To_Outstanding__c = true;
    insert c;
    return c;
  }

  static Opportunity pledge(Id id) {
    return [SELECT Outstanding_Amount__c, Total_Collected__c, Consecutive_Failures__c FROM Opportunity WHERE Id = :id];
  }

  static Charge__c reload(Id id) {
    return [
      SELECT Status__c, Amount__c, Recovered_Amount__c, Added_To_Outstanding__c, Recovered_By__c, Is_Final_Failure__c
      FROM Charge__c
      WHERE Id = :id
    ];
  }

  static List<String> sentAmounts(CardcomMock m) {
    List<String> out = new List<String>();
    for (HttpRequest r : m.requestsTo('Transactions/Transaction'))
      out.add(fmt((Decimal) ((Map<String, Object>) JSON.deserializeUntyped(r.getBody())).get('Amount')));
    out.sort();
    return out;
  }

  static String fmt(Decimal d) {
    return d == null ? null : d.setScale(2).toPlainString();
  }

  static void money(Decimal expected, Decimal actual) {
    Assert.areEqual(fmt(expected), fmt(actual));
  }

  static void money(Decimal expected, Decimal actual, String msg) {
    Assert.areEqual(fmt(expected), fmt(actual), msg);
  }

  @IsTest
  static void declinedFinalAttemptIsAddedToOutstanding() {
    setup();
    Opportunity p = TestDataFactory.activePledges(1, 'OnceDaily')[0];
    Charge__c a3 = TestDataFactory.pendingCharge(p, WED, 'AM', 3, null);
    CardcomMock.install().always('Transactions/Transaction', 200, TestDataFactory.txFailed(4));
    run(new List<Charge__c>{ a3 });
    Charge__c r = reload(a3.Id);
    Assert.isTrue(r.Is_Final_Failure__c);
    Assert.isTrue(r.Added_To_Outstanding__c);
    money(3, pledge(p.Id).Outstanding_Amount__c);
  }

  /** Runs one attempt of a fresh pledge against a scripted Cardcom answer; returns the attempt. */
  static Charge__c finalAttempt(Integer attempt, Object answer) {
    Opportunity p = TestDataFactory.activePledges(1, 'OnceDaily')[0];
    Charge__c c = TestDataFactory.pendingCharge(p, WED, 'AM', attempt, null);
    CardcomMock.install().always('Transactions/Transaction', 200, answer);
    run(new List<Charge__c>{ c });
    return c;
  }

  @IsTest
  static void blockedCardIsAdded() {
    setup();
    Charge__c c = finalAttempt(1, TestDataFactory.txFailed(36));
    Charge__c r = reload(c.Id);
    Assert.isTrue(r.Is_Final_Failure__c);
    Assert.isTrue(r.Added_To_Outstanding__c, 'blocked/expired card (Card_Dead) is owed');
    money(3, pledge(c.Pledge__c).Outstanding_Amount__c);
  }

  @IsTest
  static void unknownOutcomeIsNotAdded() {
    setup();
    Charge__c c = finalAttempt(3, CardcomMock.TIMEOUT);
    Charge__c r = reload(c.Id);
    Assert.isTrue(r.Is_Final_Failure__c);
    Assert.isFalse(r.Added_To_Outstanding__c, 'timeout: may have been charged');
    money(0, pledge(c.Pledge__c).Outstanding_Amount__c);
  }

  @IsTest
  static void technicalErrorIsNotAdded() {
    setup();
    Charge__c c = finalAttempt(3, TestDataFactory.txFailed(6000));
    Charge__c r = reload(c.Id);
    Assert.isTrue(r.Is_Final_Failure__c);
    Assert.isFalse(r.Added_To_Outstanding__c, 'Retryable (technical) is not a decline');
    money(0, pledge(c.Pledge__c).Outstanding_Amount__c);
  }

  @IsTest
  static void nextSuccessfulChargeCollectsEverything() {
    setup();
    Opportunity p = TestDataFactory.activePledges(1, 'OnceDaily')[0];
    Charge__c d1 = debt(p, WED.addDays(-2), 'AM', 3);
    Charge__c d2 = debt(p, WED.addDays(-1), 'AM', 2.5);
    money(5.5, pledge(p.Id).Outstanding_Amount__c);
    Charge__c c = TestDataFactory.pendingCharge(p, WED, 'AM', 1, null);
    CardcomMock m = CardcomMock.install().always('Transactions/Transaction', 200, TestDataFactory.txSuccess(111, '4321'));
    run(new List<Charge__c>{ c });
    Assert.areEqual(new List<String>{ '8.50' }, sentAmounts(m), 'slot 3 + outstanding 5.5 in one transaction');
    Charge__c r = reload(c.Id);
    Assert.areEqual('Success', r.Status__c);
    money(8.5, r.Amount__c);
    money(5.5, r.Recovered_Amount__c);
    Assert.areEqual(c.Id, reload(d1.Id).Recovered_By__c);
    Assert.areEqual(c.Id, reload(d2.Id).Recovered_By__c);
    Opportunity o = pledge(p.Id);
    money(0, o.Outstanding_Amount__c);
    money(8.5, o.Total_Collected__c, 'collected amount = what was charged');
    Assert.areEqual(0, o.Consecutive_Failures__c.intValue());
  }

  @IsTest
  static void failedRecoveryKeepsTheBalanceAndAddsTheSlot() {
    setup();
    Opportunity p = TestDataFactory.activePledges(1, 'OnceDaily')[0];
    Charge__c d1 = debt(p, WED.addDays(-1), 'AM', 3);
    Charge__c a3 = TestDataFactory.pendingCharge(p, WED, 'AM', 3, null);
    CardcomMock m = CardcomMock.install().always('Transactions/Transaction', 200, TestDataFactory.txFailed(4));
    run(new List<Charge__c>{ a3 });
    Assert.areEqual(new List<String>{ '6.00' }, sentAmounts(m));
    Charge__c r = reload(a3.Id);
    Assert.isTrue(r.Added_To_Outstanding__c);
    Assert.isNull(reload(d1.Id).Recovered_By__c);
    money(6, pledge(p.Id).Outstanding_Amount__c, 'balance 3 + this slot 3 (not the 6 that was attempted)');
  }

  @IsTest
  static void retryOfARecoveryRecomputesTheAmount() {
    setup();
    Opportunity p = TestDataFactory.activePledges(1, 'OnceDaily')[0];
    Charge__c a1 = TestDataFactory.pendingCharge(p, WED, 'AM', 1, null);
    debt(p, WED.addDays(-1), 'AM', 2);
    CardcomMock m = CardcomMock.install().always('Transactions/Transaction', 200, TestDataFactory.txFailed(4));
    run(new List<Charge__c>{ a1 });
    Charge__c a2 = [SELECT Amount__c, Recovered_Amount__c FROM Charge__c WHERE Attempt_Number__c = 2];
    money(5, a2.Amount__c, 'retry carries slot + outstanding');
    money(2, a2.Recovered_Amount__c);
    money(2, pledge(p.Id).Outstanding_Amount__c, 'non-final failure adds nothing');
    // the debt is collected elsewhere before the retry: the retry must send only its slot
    Charge__c other = [
      SELECT Id, Pledge__c, Amount__c, Recovered_Amount__c, Verify_Attempt_Key__c
      FROM Charge__c
      WHERE Attempt_Number__c = 2
    ];
    ChargeQueueable.addOutstanding(other, new Map<Id, Decimal>(), new Map<Id, Set<String>>(), new Set<Id>());
    money(3, other.Amount__c);
    Assert.isNull(other.Recovered_Amount__c);
  }

  @IsTest
  static void fridayRunAddsTheBalanceToOneChargeOnly() {
    setup();
    TestDataFactory.chargeEngine(TestDataFactory.FRI_0600);
    Opportunity p = TestDataFactory.activePledges(1, 'TwiceDaily')[0];
    Charge__c d = debt(p, WED, 'AM', 4);
    Date fri = Date.newInstance(2026, 11, 6);
    Charge__c c1 = TestDataFactory.pendingCharge(p, fri, 'PM', 1, null);
    Charge__c c2 = TestDataFactory.pendingCharge(p, fri.addDays(1), 'AM', 1, null);
    Charge__c c3 = TestDataFactory.pendingCharge(p, fri.addDays(1), 'PM', 1, null);
    CardcomMock m = CardcomMock.install()
      .enqueue('Transactions/Transaction', 200, TestDataFactory.txSuccess(201, '4321'))
      .enqueue('Transactions/Transaction', 200, TestDataFactory.txSuccess(202, '4321'))
      .enqueue('Transactions/Transaction', 200, TestDataFactory.txSuccess(203, '4321'));
    run(new List<Charge__c>{ c1, c2, c3 });
    Assert.areEqual(new List<String>{ '3.00', '3.00', '7.00' }, sentAmounts(m), 'the balance goes on one transaction');
    Assert.areEqual(1, [SELECT COUNT() FROM Charge__c WHERE Recovered_Amount__c = 4 AND Status__c = 'Success']);
    Assert.isNotNull(reload(d.Id).Recovered_By__c);
    Opportunity o = pledge(p.Id);
    money(0, o.Outstanding_Amount__c);
    money(13, o.Total_Collected__c);
  }

  @IsTest
  static void cancelledPledgeIsNotCollected() {
    setup();
    Contact ct = TestDataFactory.contact('Dana', 'Levi', 'dana@example.com', '0522222222');
    Opportunity p = TestDataFactory.withToken(TestDataFactory.submittedPledge('lp-cancelled-1', ct.Email, ct.MobilePhone));
    p.Donor_Contact__c = ct.Id;
    p.StageName = MicroPledges.STAGE_CANCELLED;
    p.Stop_Reason__c = 'Donor_Request';
    insert p;
    Charge__c d = debt(p, WED.addDays(-1), 'AM', 3);
    Charge__c c = TestDataFactory.pendingCharge(p, WED, 'AM', 1, null);
    CardcomMock m = CardcomMock.install().always('Transactions/Transaction', 200, TestDataFactory.txSuccess(1, '4321'));
    run(new List<Charge__c>{ c });
    Assert.areEqual(0, m.requestsTo('Transactions/Transaction').size());
    Assert.areEqual('Skipped', reload(c.Id).Status__c);
    Assert.isNull(reload(d.Id).Recovered_By__c);
    money(0, pledge(p.Id).Outstanding_Amount__c);
    Assert.isFalse(OutstandingBackfill.run(true).contains('PLG'), 'migration skips cancelled pledges');
  }

  @IsTest
  static void stageChangeZeroesAndRestoresTheBalance() {
    setup();
    Opportunity p = TestDataFactory.activePledges(1, 'OnceDaily')[0];
    debt(p, WED.addDays(-1), 'AM', 3);
    Opportunity old = new Opportunity(Id = p.Id, Type = MicroPledges.TYPE, StageName = 'Active', Outstanding_Amount__c = 3);
    Opportunity stopped = new Opportunity(Id = p.Id, Type = MicroPledges.TYPE, StageName = 'Stopped', Outstanding_Amount__c = 3);
    OpportunityTriggerHandler.beforeUpdate(new List<Opportunity>{ stopped }, new Map<Id, Opportunity>{ p.Id => old });
    money(0, stopped.Outstanding_Amount__c);
    Opportunity resumed = new Opportunity(Id = p.Id, Type = MicroPledges.TYPE, StageName = 'Active', Outstanding_Amount__c = 0);
    OpportunityTriggerHandler.beforeUpdate(new List<Opportunity>{ resumed }, new Map<Id, Opportunity>{ p.Id => stopped });
    money(3, resumed.Outstanding_Amount__c);
  }

  @IsTest
  static void unknownOutcomeOfARecoveryBlocksAnotherCollection() {
    setup();
    Opportunity p = TestDataFactory.activePledges(1, 'TwiceDaily')[0];
    debt(p, WED.addDays(-1), 'AM', 3);
    Charge__c c = TestDataFactory.pendingCharge(p, WED, 'AM', 1, null);
    CardcomMock.install().always('Transactions/Transaction', 200, CardcomMock.TIMEOUT);
    run(new List<Charge__c>{ c });
    Charge__c r = [SELECT Recovered_Amount__c, Needs_Reconciliation__c, Attempt_Key__c, Pledge__c FROM Charge__c WHERE Id = :c.Id];
    money(3, r.Recovered_Amount__c);
    Assert.isTrue(r.Needs_Reconciliation__c);
    Map<Id, Set<String>> unknown = OutstandingService.unknownCarriers(new Set<Id>{ p.Id });
    Charge__c pm = TestDataFactory.charge(p, WED, 'PM');
    ChargeQueueable.addOutstanding(pm, OutstandingService.outstanding(new Set<Id>{ p.Id }), unknown, new Set<Id>());
    money(3, pm.Amount__c, 'not collected while the earlier recovery may have been charged');
    Charge__c a2 = [SELECT Pledge__c, Amount__c, Recovered_Amount__c, Verify_Attempt_Key__c FROM Charge__c WHERE Attempt_Number__c = 2];
    ChargeQueueable.addOutstanding(a2, OutstandingService.outstanding(new Set<Id>{ p.Id }), unknown, new Set<Id>());
    money(6, a2.Amount__c, 'the verified retry of that attempt may collect');
  }

  @IsTest
  static void alreadyChargedRecoveryMarksTheDebts() {
    setup();
    Opportunity p = TestDataFactory.activePledges(1, 'OnceDaily')[0];
    Charge__c d = debt(p, WED.addDays(-1), 'AM', 3);
    Charge__c a2 = TestDataFactory.charge(p, WED, 'AM');
    a2.Attempt_Number__c = 2;
    a2.Attempt_Key__c = a2.ExternalUniqTranId__c + '-A2';
    a2.Verify_Attempt_Key__c = a2.ExternalUniqTranId__c + '-A1';
    a2.Amount__c = 6;
    a2.Recovered_Amount__c = 3;
    insert a2;
    CardcomMock m = CardcomMock.install()
      .always('Transactions/GetTransactionByExternalUniqTran', 200, TestDataFactory.txSuccess(555, null));
    run(new List<Charge__c>{ a2 });
    Assert.areEqual(0, m.requestsTo('Transactions/Transaction').size());
    Assert.areEqual(a2.Id, reload(d.Id).Recovered_By__c);
    money(0, pledge(p.Id).Outstanding_Amount__c);
  }

  @IsTest
  static void backfillFlagsOldDeclinesOfActivePledges() {
    setup();
    Opportunity p = TestDataFactory.activePledges(1, 'OnceDaily')[0];
    Charge__c old = debt(p, WED.addDays(-3), 'AM', 3);
    update new Charge__c(Id = old.Id, Added_To_Outstanding__c = false);
    Charge__c tech = debt(p, WED.addDays(-2), 'AM', 3);
    update new Charge__c(Id = tech.Id, Added_To_Outstanding__c = false, Error_Category__c = 'Unknown');
    money(0, pledge(p.Id).Outstanding_Amount__c);
    String dry = OutstandingBackfill.run(true);
    Assert.isTrue(dry.startsWith('DRY RUN: 1 pledges, 1 charges, 3'), dry);
    Assert.isFalse(reload(old.Id).Added_To_Outstanding__c, 'dry run changes nothing');
    OutstandingBackfill.run(false);
    Assert.isTrue(reload(old.Id).Added_To_Outstanding__c);
    Assert.isFalse(reload(tech.Id).Added_To_Outstanding__c);
    money(3, pledge(p.Id).Outstanding_Amount__c);
    Assert.isTrue(OutstandingBackfill.run(true).startsWith('DRY RUN: 0 pledges'), 'idempotent');
  }
}
