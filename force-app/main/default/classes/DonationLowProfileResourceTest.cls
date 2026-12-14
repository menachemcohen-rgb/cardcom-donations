@IsTest
private class DonationLowProfileResourceTest {
  @IsTest
  static void returnsIframeUrl() {
    TestDataFactory.settings();
    CardcomMock m = CardcomMock.install().enqueue('LowProfile/Create', 200, CardcomMock.lpCreated('lp-0000000001'));
    TestDataFactory.rest(
      '/services/apexrest/donations/lowprofile',
      new Map<String, Object>{ 'purpose' => 'signup', 'returnUrlBase' => TestDataFactory.RETURN_URL }
    );
    Test.startTest();
    DonationLowProfileResource.create();
    Test.stopTest();
    Assert.areEqual(200, RestContext.response.statusCode);
    Map<String, Object> out = TestDataFactory.responseJson();
    Assert.areEqual('lp-0000000001', out.get('lowProfileId'));
    Assert.isTrue(((String) out.get('url')).startsWith('https://secure.cardcom.solutions/'));
    Assert.isNotNull(out.get('expiresAt'));
    Assert.isTrue(((String) m.lastBody('LowProfile/Create').get('ReturnValue')).startsWith('SIGNUP-'));
    Assert.areEqual(0, [SELECT COUNT() FROM Opportunity], 'no record on page load (7.3)');
  }

  @IsTest
  static void rejectsReturnUrlOutsideAllowedHosts() {
    TestDataFactory.settings();
    for (String bad : new List<String>{ 'http://' + TestDataFactory.HOST + '/x', 'https://evil.example.com/x', null }) {
      TestDataFactory.rest('/services/apexrest/donations/lowprofile', new Map<String, Object>{ 'returnUrlBase' => bad });
      DonationLowProfileResource.create();
      Assert.areEqual(400, RestContext.response.statusCode);
      Assert.areEqual('BAD_RETURN_URL', TestDataFactory.responseJson().get('error'));
    }
  }

  @IsTest
  static void cardcomErrorBecomesCardcomError() {
    TestDataFactory.settings();
    CardcomMock.install().enqueue('LowProfile/Create', 200, new Map<String, Object>{ 'ResponseCode' => 5, 'Description' => 'x' });
    TestDataFactory.rest(
      '/services/apexrest/donations/lowprofile',
      new Map<String, Object>{ 'returnUrlBase' => TestDataFactory.RETURN_URL }
    );
    DonationLowProfileResource.create();
    Assert.areEqual(400, RestContext.response.statusCode);
    Assert.areEqual('CARDCOM_ERROR', TestDataFactory.responseJson().get('error'));
  }

  @IsTest
  static void dinersCardOpensOnTheSecondaryTerminal() {
    // D39
    TestDataFactory.settings().Secondary_Terminal_Number__c = 2002;
    CardcomMock m = CardcomMock.install().enqueue('LowProfile/Create', 200, CardcomMock.lpCreated('lp-0000000001'));
    TestDataFactory.rest(
      '/services/apexrest/donations/lowprofile',
      new Map<String, Object>{ 'purpose' => 'signup', 'returnUrlBase' => TestDataFactory.RETURN_URL, 'terminal' => 'Secondary' }
    );
    Test.startTest();
    DonationLowProfileResource.create();
    Test.stopTest();
    Assert.areEqual(200, RestContext.response.statusCode);
    Assert.areEqual('Secondary', TestDataFactory.responseJson().get('terminal'));
    Assert.areEqual('callout:Cardcom/api/v11/LowProfile/Create', m.requestsTo('LowProfile/Create')[0].getEndpoint());
    Assert.areEqual(2002, m.lastBody('LowProfile/Create').get('TerminalNumber'));
  }

  @IsTest
  static void secondaryTerminalNotConfiguredIsRejected() {
    TestDataFactory.settings();
    TestDataFactory.rest(
      '/services/apexrest/donations/lowprofile',
      new Map<String, Object>{ 'returnUrlBase' => TestDataFactory.RETURN_URL, 'terminal' => 'Secondary' }
    );
    DonationLowProfileResource.create();
    Assert.areEqual(400, RestContext.response.statusCode);
    Assert.areEqual('TERMINAL_NOT_CONFIGURED', TestDataFactory.responseJson().get('error'));
  }

  @IsTest
  static void taxIdFromTheFormIsPrefilledOnTheCardcomPage() {
    TestDataFactory.settings();
    CardcomMock m = CardcomMock.install().enqueue('LowProfile/Create', 200, CardcomMock.lpCreated('lp-0000000001'));
    TestDataFactory.rest(
      '/services/apexrest/donations/lowprofile',
      new Map<String, Object>{
        'purpose' => 'signup',
        'returnUrlBase' => TestDataFactory.RETURN_URL,
        'taxId' => '123456782',
        'cardOwnerName' => 'ישראל ישראלי'
      }
    );
    Test.startTest();
    DonationLowProfileResource.create();
    Test.stopTest();
    Assert.areEqual(200, RestContext.response.statusCode);
    Map<String, Object> ui = (Map<String, Object>) m.lastBody('LowProfile/Create').get('UIDefinition');
    Assert.areEqual('123456782', ui.get('CardOwnerIdentityNumberValue'));
    Assert.areEqual(true, ui.get('IsHideCardOwnerIdentityNumber'));
    Assert.areEqual('ישראל ישראלי', ui.get('CardOwnerNameValue'), 'N121: the card owner name comes from the form');
    Assert.areEqual(true, ui.get('IsHideCardOwnerName'));
  }

  @IsTest
  static void withoutTaxIdTheCardcomIdFieldIsStillHidden() {
    TestDataFactory.settings();
    CardcomMock m = CardcomMock.install().always('LowProfile/Create', 200, CardcomMock.lpCreated('lp-0000000001'));
    Test.startTest();
    for (Object none : new List<Object>{ null, '' }) {
      TestDataFactory.rest(
        '/services/apexrest/donations/lowprofile',
        new Map<String, Object>{ 'purpose' => 'signup', 'returnUrlBase' => TestDataFactory.RETURN_URL, 'taxId' => none }
      );
      DonationLowProfileResource.create();
      Assert.areEqual(200, RestContext.response.statusCode);
      Map<String, Object> ui = (Map<String, Object>) m.lastBody('LowProfile/Create').get('UIDefinition');
      Assert.areEqual(true, ui.get('IsHideCardOwnerIdentityNumber'), 'N121: hidden with or without an ID');
      Assert.isFalse(ui.containsKey('CardOwnerIdentityNumberValue'));
    }
    Test.stopTest();
  }

  @IsTest
  static void invalidTaxIdIsRejectedBeforeCardcom() {
    TestDataFactory.settings();
    CardcomMock m = CardcomMock.install();
    for (String bad : new List<String>{ '123456789', '12345678901', 'abc' }) {
      TestDataFactory.rest(
        '/services/apexrest/donations/lowprofile',
        new Map<String, Object>{ 'purpose' => 'signup', 'returnUrlBase' => TestDataFactory.RETURN_URL, 'taxId' => bad }
      );
      DonationLowProfileResource.create();
      Assert.areEqual(400, RestContext.response.statusCode, bad);
      Map<String, Object> out = TestDataFactory.responseJson();
      Assert.areEqual('VALIDATION', out.get('error'));
      Assert.areEqual(new List<Object>{ 'taxId' }, (List<Object>) out.get('fields'));
    }
    Assert.areEqual(0, m.requests.size(), 'no call to Cardcom');
  }

  // ---- N131 ----
  static Map<String, Object> lpBody(Object chargeAmount) {
    return new Map<String, Object>{ 'purpose' => 'signup', 'returnUrlBase' => TestDataFactory.RETURN_URL, 'chargeAmount' => chargeAmount };
  }

  @IsTest
  static void chargeAmountOpensAPageThatChargesNow() {
    TestDataFactory.settings().Signup_Charge_Enabled__c = true;
    CardcomMock m = CardcomMock.install().enqueue('LowProfile/Create', 200, CardcomMock.lpCreated('lp-0000000001'));
    TestDataFactory.rest('/services/apexrest/donations/lowprofile', lpBody(3.5));
    Test.startTest();
    DonationLowProfileResource.create();
    Test.stopTest();
    Assert.areEqual(200, RestContext.response.statusCode);
    Assert.areEqual(true, TestDataFactory.responseJson().get('charged'));
    Map<String, Object> b = m.lastBody('LowProfile/Create');
    Assert.areEqual('ChargeAndCreateToken', b.get('Operation'));
    Assert.isTrue((Decimal) b.get('Amount') == 3.5);
    Assert.isTrue(((String) b.get('ReturnValue')).startsWith('SIGNUPC-'));
    Assert.isFalse(((Map<String, Object>) b.get('AdvancedDefinition')).containsKey('JValidateType'), 'no J2/J5 check on a charge');
    Assert.isFalse(b.containsKey('Document'), 'no document per charge');
  }

  @IsTest
  static void chargeAmountOutsideTheRangeIsRejectedBeforeCardcom() {
    TestDataFactory.settings().Signup_Charge_Enabled__c = true;
    CardcomMock m = CardcomMock.install();
    for (Object bad : new List<Object>{ 51, 0.5, '3.333', 'x', -3 }) {
      TestDataFactory.rest('/services/apexrest/donations/lowprofile', lpBody(bad));
      DonationLowProfileResource.create();
      Assert.areEqual(400, RestContext.response.statusCode, String.valueOf(bad));
      Assert.areEqual('VALIDATION', TestDataFactory.responseJson().get('error'));
      Assert.areEqual(new List<Object>{ 'chargeAmount' }, (List<Object>) TestDataFactory.responseJson().get('fields'));
    }
    Assert.areEqual(0, m.requests.size());
  }

  @IsTest
  static void settingOffOrNoAmountKeepsTokenOnly() {
    TestDataFactory.settings(); // Signup_Charge_Enabled__c off
    CardcomMock m = CardcomMock.install()
      .enqueue('LowProfile/Create', 200, CardcomMock.lpCreated('lp-0000000001'))
      .enqueue('LowProfile/Create', 200, CardcomMock.lpCreated('lp-0000000002'));
    TestDataFactory.rest('/services/apexrest/donations/lowprofile', lpBody(3));
    DonationLowProfileResource.create();
    Map<String, Object> b = m.lastBody('LowProfile/Create');
    Assert.areEqual('CreateTokenOnly', b.get('Operation'));
    Assert.isTrue((Decimal) b.get('Amount') == 1);
    Assert.areEqual(false, TestDataFactory.responseJson().get('charged'));
    TestDataFactory.settings().Signup_Charge_Enabled__c = true;
    TestDataFactory.rest('/services/apexrest/donations/lowprofile', lpBody(null));
    DonationLowProfileResource.create();
    Assert.areEqual('CreateTokenOnly', m.lastBody('LowProfile/Create').get('Operation'), 'old plugin (no amount): no charge');
  }
}
