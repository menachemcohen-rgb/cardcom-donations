@IsTest
private class CardcomLpResultJobTest {
  static final String PLEDGE_TYPE = MicroPledges.TYPE;

  static void runJob(List<String> lps) {
    Test.startTest();
    System.enqueueJob(new CardcomLpResultJob(lps));
    Test.stopTest();
  }

  static Opportunity byLp(String lp) {
    return [
      SELECT
        Id,
        StageName,
        Lp_Processed__c,
        Lp_Check_Count__c,
        Token__c,
        Donor_Contact__c,
        Match_Method__c,
        Name,
        Verified_At__c,
        Activated_At__c
      FROM Opportunity
      WHERE LowProfileId__c = :lp AND Type = :PLEDGE_TYPE
    ];
  }

  @IsTest
  static void submitThenWebhookActivatesExactlyOnce() {
    TestDataFactory.settings();
    ContactMatcher.skipDuplicateRules = true;
    insert TestDataFactory.submittedPledge('lp-0000000001', 'donor@example.com', '0521234567');
    CardcomMock.install().always('LowProfile/GetLpResult', 200, CardcomMock.lpSuccess('lp-0000000001', 'SIGNUP-x'));
    runJob(new List<String>{ 'lp-0000000001' });
    Opportunity p = byLp('lp-0000000001');
    Assert.areEqual('Active', p.StageName);
    Assert.areEqual('New', p.Match_Method__c);
    Assert.isNotNull(p.Donor_Contact__c);
    Assert.isNotNull(p.Activated_At__c);
    Assert.areEqual(1, [SELECT COUNT() FROM OpportunityContactRole WHERE OpportunityId = :p.Id]);
    Assert.areEqual(1, [SELECT COUNT() FROM Contact WHERE Email = 'donor@example.com']);
  }

  @IsTest
  static void repeatedWebhooksCallCardcomOnce() {
    TestDataFactory.settings();
    ContactMatcher.skipDuplicateRules = true;
    insert TestDataFactory.submittedPledge('lp-0000000001', 'donor@example.com', '0521234567');
    CardcomMock m = CardcomMock.install().always('LowProfile/GetLpResult', 200, CardcomMock.lpSuccess('lp-0000000001', 'SIGNUP-x'));
    Test.startTest();
    for (Integer i = 0; i < 3; i++)
      System.enqueueJob(new CardcomLpResultJob(new List<String>{ 'lp-0000000001' }));
    Test.stopTest();
    Assert.areEqual(1, m.requestsTo('LowProfile/GetLpResult').size(), 'webhook ×3 is a no-op after the first (B6.13 E1)');
    Assert.areEqual(1, [SELECT COUNT() FROM Opportunity WHERE LowProfileId__c = 'lp-0000000001']);
    Assert.areEqual(1, [SELECT COUNT() FROM OpportunityContactRole]);
    Assert.areEqual('Active', byLp('lp-0000000001').StageName);
  }

  @IsTest
  static void stillOnPaymentPageChangesNothing() {
    TestDataFactory.settings();
    insert TestDataFactory.submittedPledge('lp-0000000001', 'donor@example.com', '0521234567');
    CardcomMock.install().always('LowProfile/GetLpResult', 200, CardcomMock.lpPending('lp-0000000001'));
    runJob(new List<String>{ 'lp-0000000001' });
    Opportunity p = byLp('lp-0000000001');
    Assert.areEqual(0, p.Lp_Check_Count__c.intValue());
    Assert.isFalse(p.Lp_Processed__c);
  }

  @IsTest
  static void sixthFailedCheckMarksVerificationFailed() {
    TestDataFactory.settings();
    Opportunity five = TestDataFactory.submittedPledge('lp-0000000001', 'a@example.com', '0521234567');
    five.Lp_Check_Count__c = 5;
    Opportunity zero = TestDataFactory.submittedPledge('lp-0000000002', 'b@example.com', '0527654321');
    insert new List<Opportunity>{ five, zero };
    CardcomMock.install()
      .enqueue('LowProfile/GetLpResult', 200, CardcomMock.lpFailed('lp-0000000001'))
      .enqueue('LowProfile/GetLpResult', 200, CardcomMock.lpFailed('lp-0000000002'));
    runJob(new List<String>{ 'lp-0000000001', 'lp-0000000002' });
    Opportunity p1 = byLp('lp-0000000001');
    Assert.areEqual('Verification_Failed', p1.StageName);
    Assert.areEqual(6, p1.Lp_Check_Count__c.intValue());
    Assert.isTrue(p1.Lp_Processed__c);
    Opportunity p2 = byLp('lp-0000000002');
    Assert.areEqual('Pending_Verification', p2.StageName);
    Assert.areEqual(1, p2.Lp_Check_Count__c.intValue());
  }

  @IsTest
  static void webhookBeforeSubmitCreatesVerifiedPendingPledge() {
    TestDataFactory.settings();
    insert new Cardcom_Webhook_Log__c(LowProfileId__c = 'lp-0000000001', Received_At__c = Datetime.now());
    CardcomMock.install().always('LowProfile/GetLpResult', 200, CardcomMock.lpSuccess('lp-0000000001', 'SIGNUP-x'));
    runJob(new List<String>{ 'lp-0000000001' });
    Opportunity p = byLp('lp-0000000001');
    Assert.areEqual('Pending_Verification', p.StageName);
    Assert.isTrue(p.Lp_Processed__c);
    Assert.isNotNull(p.Verified_At__c);
    Assert.areEqual(MicroPledges.initialName('lp-0000000001'), p.Name);
    Assert.isTrue([SELECT Processed__c FROM Cardcom_Webhook_Log__c].Processed__c);
  }

  @IsTest
  static void otherOpportunitiesAreNeverSelectedOrModified() {
    TestDataFactory.settings();
    Opportunity other = TestDataFactory.otherOpportunity();
    if (other == null)
      return; // no non-pledge Opportunity record type for this user: nothing else to protect
    other.LowProfileId__c = 'lp-0000000009';
    update other;
    Datetime before = [SELECT LastModifiedDate FROM Opportunity WHERE Id = :other.Id].LastModifiedDate;
    CardcomMock.install().always('LowProfile/GetLpResult', 200, CardcomMock.lpSuccess('lp-0000000009', 'SIGNUP-x'));
    runJob(new List<String>{ 'lp-0000000009' });
    Opportunity after = [SELECT StageName, Token__c, Lp_Processed__c, LastModifiedDate, Type FROM Opportunity WHERE Id = :other.Id];
    Assert.areEqual('Prospecting', after.StageName);
    Assert.isNull(after.Token__c);
    Assert.isFalse(after.Lp_Processed__c);
    Assert.areEqual(before, after.LastModifiedDate);
    Assert.areEqual(
      0,
      [SELECT COUNT() FROM Opportunity WHERE Type = :PLEDGE_TYPE],
      'the unique LowProfileId blocks a pledge copy; the insert failure is swallowed'
    );
  }

  @IsTest
  static void calloutFailureLeavesEverythingForTheSweeper() {
    TestDataFactory.settings();
    insert TestDataFactory.submittedPledge('lp-0000000001', 'donor@example.com', '0521234567');
    CardcomMock.install().always('LowProfile/GetLpResult', 200, CardcomMock.TIMEOUT);
    runJob(new List<String>{ 'lp-0000000001' });
    Opportunity p = byLp('lp-0000000001');
    Assert.areEqual(0, p.Lp_Check_Count__c.intValue());
    Assert.isFalse(p.Lp_Processed__c);
  }

  @IsTest
  static void cardChangeResultsGoToCardChangeService() {
    TestDataFactory.settings();
    Contact c = TestDataFactory.contact('Avi', 'Cohen', 'avi@example.com', '0521111111');
    Opportunity p = TestDataFactory.activePledge(c, 'lp-0000000001');
    insert new Card_Change_Request__c(Pledge__c = p.Id, LowProfileId__c = 'lp-card-000001', Status__c = 'Pending');
    CardcomMock.install()
      .enqueue('LowProfile/GetLpResult', 200, CardcomMock.lpSuccess('lp-card-000001', 'CARD-x'))
      .enqueue('LowProfile/GetLpResult', 200, CardcomMock.lpSuccess('lp-card-000002', 'CARD-y'));
    runJob(new List<String>{ 'lp-card-000001', 'lp-card-000002' });
    Assert.areEqual(1, [SELECT COUNT() FROM Opportunity], 'card-change results never create pledges');
  }

  // ---- D39: two terminals ----
  static String terminalOf(String lp) {
    return [SELECT Cardcom_Terminal__c FROM Opportunity WHERE LowProfileId__c = :lp AND Type = :PLEDGE_TYPE].Cardcom_Terminal__c;
  }

  @IsTest
  static void webhookHintAsksTheSecondaryTerminalFirst() {
    TestDataFactory.settings().Secondary_Terminal_Number__c = 2002;
    ContactMatcher.skipDuplicateRules = true;
    CardcomMock m = CardcomMock.install().always('LowProfile/GetLpResult', 200, CardcomMock.lpSuccess('lp-0000000001', 'SIGNUP-x'));
    Test.startTest();
    System.enqueueJob(
      new CardcomLpResultJob(new List<String>{ 'lp-0000000001' }, new Map<String, String>{ 'lp-0000000001' => 'Secondary' })
    );
    Test.stopTest();
    List<HttpRequest> reqs = m.requestsTo('LowProfile/GetLpResult');
    Assert.areEqual(1, reqs.size());
    Assert.areEqual(2002, ((Map<String, Object>) JSON.deserializeUntyped(reqs[0].getBody())).get('TerminalNumber'));
    Assert.areEqual('Secondary', terminalOf('lp-0000000001'), 'the token is charged on the terminal that created it');
  }

  @IsTest
  static void unknownOnTheFirstTerminalFallsBackToTheOther() {
    TestDataFactory.settings().Secondary_Terminal_Number__c = 2002;
    ContactMatcher.skipDuplicateRules = true;
    insert TestDataFactory.submittedPledge('lp-0000000001', 'donor@example.com', '0521234567'); // no terminal → primary first
    CardcomMock m = CardcomMock.install()
      .enqueue('LowProfile/GetLpResult', 200, CardcomMock.lpFailed('lp-0000000001'))
      .enqueue('LowProfile/GetLpResult', 200, CardcomMock.lpSuccess('lp-0000000001', 'SIGNUP-x'));
    runJob(new List<String>{ 'lp-0000000001' });
    List<HttpRequest> reqs = m.requestsTo('LowProfile/GetLpResult');
    Assert.areEqual(2, reqs.size());
    Assert.areEqual(1001, ((Map<String, Object>) JSON.deserializeUntyped(reqs[0].getBody())).get('TerminalNumber'));
    Assert.areEqual(2002, ((Map<String, Object>) JSON.deserializeUntyped(reqs[1].getBody())).get('TerminalNumber'));
    Assert.areEqual('Active', byLp('lp-0000000001').StageName);
    Assert.areEqual('Secondary', terminalOf('lp-0000000001'));
  }

  @IsTest
  static void pledgeTerminalIsAskedFirst() {
    TestDataFactory.settings().Secondary_Terminal_Number__c = 2002;
    ContactMatcher.skipDuplicateRules = true;
    Opportunity p = TestDataFactory.submittedPledge('lp-0000000001', 'donor@example.com', '0521234567');
    p.Cardcom_Terminal__c = 'Secondary'; // set by the form submit (DonationPledgeResource)
    insert p;
    CardcomMock m = CardcomMock.install().always('LowProfile/GetLpResult', 200, CardcomMock.lpSuccess('lp-0000000001', 'SIGNUP-x'));
    runJob(new List<String>{ 'lp-0000000001' });
    List<HttpRequest> reqs = m.requestsTo('LowProfile/GetLpResult');
    Assert.areEqual(1, reqs.size());
    Assert.areEqual(2002, ((Map<String, Object>) JSON.deserializeUntyped(reqs[0].getBody())).get('TerminalNumber'));
    Assert.areEqual('Secondary', terminalOf('lp-0000000001'));
  }

  // ---- N131: first charge at signup (ChargeAndCreateToken) ----
  static List<Charge__c> signupCharges() {
    return [
      SELECT Pledge__c, Contact__c, Amount__c, Status__c, Slot__c, Attempt_Key__c, Cardcom_Tranzaction_Id__c, Cardcom_Deal_Number__c
      FROM Charge__c
    ];
  }

  @IsTest
  static void completedSignupChargeActivatesAndIsRecordedOnce() {
    TestDataFactory.settings();
    ContactMatcher.skipDuplicateRules = true;
    insert TestDataFactory.submittedPledge('lp-0000000001', 'donor@example.com', '0521234567');
    CardcomMock m = CardcomMock.install()
      .always('LowProfile/GetLpResult', 200, CardcomMock.lpChargeSuccess('lp-0000000001', 'SIGNUPC-x', 3, 123456789L));
    Test.startTest();
    for (Integer i = 0; i < 3; i++)
      System.enqueueJob(new CardcomLpResultJob(new List<String>{ 'lp-0000000001' })); // webhook ×3
    Test.stopTest();
    Opportunity p = byLp('lp-0000000001');
    Assert.areEqual('Active', p.StageName, 'Active only after the completed charge');
    Assert.areEqual(1, m.requestsTo('LowProfile/GetLpResult').size());
    List<Charge__c> cs = signupCharges();
    Assert.areEqual(1, cs.size(), 'one signup charge, whatever the number of webhooks');
    Assert.areEqual('Success', cs[0].Status__c);
    Assert.areEqual('123456789', cs[0].Cardcom_Tranzaction_Id__c);
    Assert.areEqual('123456789', cs[0].Cardcom_Deal_Number__c);
    Assert.areEqual(MicroPledges.signupExtId(p.Id) + '-A1', cs[0].Attempt_Key__c);
    Assert.areEqual(p.Donor_Contact__c, cs[0].Contact__c, 'attached to the donor on activation (monthly receipt)');
    Assert.isTrue(cs[0].Amount__c == 3);
    Opportunity after = [SELECT Signup_Charge_Skip_Pending__c, Successful_Charge_Count__c, Last4__c FROM Opportunity WHERE Id = :p.Id];
    Assert.isTrue(after.Signup_Charge_Skip_Pending__c, 'the first charge run skips one planned charge');
    Assert.areEqual(1, after.Successful_Charge_Count__c.intValue());
    Assert.areEqual('4321', after.Last4__c);
  }

  @IsTest
  static void tokenWithoutACompletedChargeIsNotVerified() {
    TestDataFactory.settings();
    insert TestDataFactory.submittedPledge('lp-0000000001', 'donor@example.com', '0521234567');
    Map<String, Object> r = CardcomMock.lpChargeSuccess('lp-0000000001', 'SIGNUPC-x', 3, 0L); // no transaction id
    Map<String, Object> declined = CardcomMock.lpChargeSuccess('lp-0000000002', 'SIGNUPC-y', 3, 55L);
    ((Map<String, Object>) declined.get('TranzactionInfo')).put('ResponseCode', 4); // declined by the card company
    Map<String, Object> authOnly = CardcomMock.lpChargeSuccess('lp-0000000003', 'SIGNUPC-z', 3, 56L);
    ((Map<String, Object>) authOnly.get('TranzactionInfo')).put('ResponseCode', 700); // authorization, not a capture
    insert new List<Opportunity>{
      TestDataFactory.submittedPledge('lp-0000000002', 'b@example.com', '0527654321'),
      TestDataFactory.submittedPledge('lp-0000000003', 'c@example.com', '0527654322')
    };
    CardcomMock.install()
      .enqueue('LowProfile/GetLpResult', 200, r)
      .enqueue('LowProfile/GetLpResult', 200, declined)
      .enqueue('LowProfile/GetLpResult', 200, authOnly);
    runJob(new List<String>{ 'lp-0000000001', 'lp-0000000002', 'lp-0000000003' });
    for (String lp : new List<String>{ 'lp-0000000001', 'lp-0000000002', 'lp-0000000003' }) {
      Opportunity p = byLp(lp);
      Assert.areEqual('Pending_Verification', p.StageName, lp);
      Assert.isNull(p.Token__c, lp + ': no token without a completed charge');
      Assert.isFalse(p.Lp_Processed__c, lp + ': the sweeper keeps checking');
      Assert.areEqual(1, p.Lp_Check_Count__c.intValue(), lp);
    }
    Assert.areEqual(0, [SELECT COUNT() FROM Charge__c]);
  }

  @IsTest
  static void delayedChargeStaysPendingUntilCompleted() {
    TestDataFactory.settings();
    ContactMatcher.skipDuplicateRules = true;
    insert TestDataFactory.submittedPledge('lp-0000000001', 'donor@example.com', '0521234567');
    CardcomMock.install()
      .enqueue('LowProfile/GetLpResult', 200, CardcomMock.lpPending('lp-0000000001')) // donor still on the page (3DS)
      .enqueue('LowProfile/GetLpResult', 200, CardcomMock.lpChargeSuccess('lp-0000000001', 'SIGNUPC-x', 3, 77L));
    Test.startTest();
    System.enqueueJob(new CardcomLpResultJob(new List<String>{ 'lp-0000000001' }));
    System.enqueueJob(new CardcomLpResultJob(new List<String>{ 'lp-0000000001' }));
    Test.stopTest();
    Assert.areEqual('Active', byLp('lp-0000000001').StageName);
    Assert.areEqual(1, [SELECT COUNT() FROM Charge__c WHERE Status__c = 'Success']);
  }

  @IsTest
  static void signupChargeBeforeSubmitWaitsForTheDonorDetails() {
    TestDataFactory.settings();
    CardcomMock.install().always('LowProfile/GetLpResult', 200, CardcomMock.lpChargeSuccess('lp-0000000001', 'SIGNUPC-x', 5, 88L));
    runJob(new List<String>{ 'lp-0000000001' });
    Opportunity p = byLp('lp-0000000001');
    Assert.areEqual('Pending_Verification', p.StageName, 'no donor details yet');
    List<Charge__c> cs = signupCharges();
    Assert.areEqual(1, cs.size());
    Assert.areEqual(p.Id, cs[0].Pledge__c);
    Assert.isNull(cs[0].Contact__c, 'attached on activation');
  }
}
