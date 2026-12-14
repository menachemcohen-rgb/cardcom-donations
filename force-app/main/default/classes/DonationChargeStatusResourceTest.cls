@IsTest
private class DonationChargeStatusResourceTest {
  static final String LP = 'lp-0000000001';
  static final String PATH = 'LowProfile/GetLpResult';

  static Map<String, Object> ask() {
    TestDataFactory.rest('/services/apexrest/donations/charge-status', new Map<String, Object>{ 'lowProfileId' => LP });
    DonationChargeStatusResource.check();
    Assert.areEqual(200, RestContext.response.statusCode);
    return TestDataFactory.responseJson();
  }

  static void submitted() {
    TestDataFactory.settings();
    ContactMatcher.skipDuplicateRules = true;
    insert TestDataFactory.submittedPledge(LP, 'donor@example.com', '0521234567');
  }

  @IsTest
  static void completedChargeIsSuccessAndActivatesNow() {
    submitted();
    CardcomMock m = CardcomMock.install().always(PATH, 200, CardcomMock.lpChargeSuccess(LP, 'SIGNUPC-x', 3, 123L));
    Test.startTest();
    Map<String, Object> out = ask();
    Test.stopTest();
    Assert.areEqual('Success', out.get('status'));
    Assert.isTrue((Decimal) out.get('amount') == 3);
    Assert.areEqual('Active', [SELECT StageName FROM Opportunity WHERE LowProfileId__c = :LP].StageName);
    Assert.areEqual(1, [SELECT COUNT() FROM Charge__c WHERE Status__c = 'Success']);
    // asked again (polling): answered from Salesforce, no second call to Cardcom, no second charge record
    Assert.areEqual('Success', ask().get('status'));
    Assert.areEqual(1, m.requestsTo(PATH).size());
    Assert.areEqual(1, [SELECT COUNT() FROM Charge__c]);
  }

  @IsTest
  static void declinedChargeIsFailed() {
    submitted();
    Map<String, Object> declined = CardcomMock.lpChargeSuccess(LP, 'SIGNUPC-x', 3, 55L);
    ((Map<String, Object>) declined.get('TranzactionInfo')).put('ResponseCode', 4);
    CardcomMock m = CardcomMock.install().always(PATH, 200, declined);
    Test.startTest();
    Map<String, Object> out = ask();
    Test.stopTest();
    Assert.areEqual('Failed', out.get('status'));
    Opportunity p = [SELECT StageName, Token__c, Lp_Processed__c FROM Opportunity WHERE LowProfileId__c = :LP];
    Assert.areEqual('Verification_Failed', p.StageName, 'a definite failure fails the pledge now, not after 90 minutes');
    Assert.isTrue(p.Lp_Processed__c);
    Assert.isNull(p.Token__c);
    Assert.areEqual(0, [SELECT COUNT() FROM Charge__c]);
    // asked again, or a late webhook: answered from Salesforce, no second call to Cardcom
    Assert.areEqual('Failed', ask().get('status'));
    Assert.areEqual(1, m.requestsTo(PATH).size());
  }

  @IsTest
  static void declinedChargingPageFailsThePledgeNow() {
    submitted();
    Map<String, Object> declined = CardcomMock.lpFailed(LP);
    declined.put('ReturnValue', 'SIGNUPC-x');
    CardcomMock.install().always(PATH, 200, declined);
    Test.startTest();
    Assert.areEqual('Failed', ask().get('status'));
    Test.stopTest();
    Assert.areEqual('Verification_Failed', [SELECT StageName FROM Opportunity WHERE LowProfileId__c = :LP].StageName);
  }

  @IsTest
  static void cardcomErrorCodeIsFailed() {
    submitted();
    CardcomMock.install().always(PATH, 200, CardcomMock.lpFailed(LP));
    Test.startTest();
    Assert.areEqual('Failed', ask().get('status'));
    Test.stopTest();
    // not a charging page (token-only): the usual 6 checks decide, as before
    Assert.areEqual('Pending_Verification', [SELECT StageName FROM Opportunity WHERE LowProfileId__c = :LP].StageName);
  }

  @IsTest
  static void stillOnThePageOrUnreachableIsPending() {
    submitted();
    CardcomMock.install().enqueue(PATH, 200, CardcomMock.lpPending(LP)).enqueue(PATH, 200, CardcomMock.TIMEOUT);
    Test.startTest();
    Assert.areEqual('Pending', ask().get('status'), 'delayed approval (3DS)');
    Assert.areEqual('Pending', ask().get('status'), 'Cardcom unreachable');
    Test.stopTest();
    Assert.areEqual('Pending_Verification', [SELECT StageName FROM Opportunity WHERE LowProfileId__c = :LP].StageName);
  }

  @IsTest
  static void tokenOnlyPageIsNotCharged() {
    submitted();
    CardcomMock.install().always(PATH, 200, CardcomMock.lpSuccess(LP, 'SIGNUP-x'));
    Test.startTest();
    Assert.areEqual('NotCharged', ask().get('status'));
    Test.stopTest();
  }

  @IsTest
  static void badLowProfileIdIsRejected() {
    TestDataFactory.settings();
    TestDataFactory.rest('/services/apexrest/donations/charge-status', new Map<String, Object>{ 'lowProfileId' => 'x' });
    DonationChargeStatusResource.check();
    Assert.areEqual(400, RestContext.response.statusCode);
  }
}
