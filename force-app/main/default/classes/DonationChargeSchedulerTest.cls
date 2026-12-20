@IsTest
private class DonationChargeSchedulerTest {
  static final Date WED = Date.newInstance(2026, 11, 4);
  static final Date FRI = Date.newInstance(2026, 11, 6);
  static final Date SAT = Date.newInstance(2026, 11, 7);

  static void setup() {
    TestDataFactory.settings();
    ChargeCalendar.todayOverride = Date.newInstance(2026, 11, 1);
    ChargeCalendar.manualOverridesForTest = new List<Charge_Holiday__mdt>();
    ChargeSettings.overrideValue = ChargeSettings.defaults();
  }

  @IsTest
  static void runsOnlyOnItsDays() {
    setup();
    Assert.isTrue(new DonationChargeScheduler('AM').run(WED));
    Assert.isTrue(new DonationChargeScheduler('PM').run(WED));
    Assert.isFalse(new DonationChargeScheduler('EveAM').run(WED));
    Assert.isTrue(new DonationChargeScheduler('EveAM').run(FRI));
    Assert.isTrue(new DonationChargeScheduler('EvePM').run(FRI));
    Assert.isFalse(new DonationChargeScheduler('AM').run(FRI));
    Assert.isFalse(new DonationChargeScheduler('EveAM').run(SAT));
    Assert.isFalse(new DonationChargeScheduler('AM').run(Date.newInstance(2026, 9, 12)), 'Rosh Hashana (TC14)');
  }

  @IsTest
  static void emergencySwitchStopsEveryRun() {
    setup();
    ChargeSettings.overrideValue.Charging_Enabled__c = false;
    Assert.isFalse(new DonationChargeScheduler('AM').run(WED));
    Assert.isFalse(new DonationChargeScheduler('EveAM').run(FRI));
  }

  @IsTest
  static void oneRunPerDaySkipsEveningRuns() {
    setup();
    ChargeSettings.overrideValue.Runs_Per_Day__c = 1;
    Assert.isFalse(new DonationChargeScheduler('PM').run(WED));
    Assert.isFalse(new DonationChargeScheduler('EvePM').run(FRI));
    Assert.isTrue(new DonationChargeScheduler('AM').run(WED));
    Assert.isTrue(new DonationChargeScheduler('EveAM').run(FRI));
  }

  @IsTest
  static void rejectsUnknownKind() {
    try {
      new DonationChargeScheduler('Noon');
      Assert.fail('expected IllegalArgumentException');
    } catch (IllegalArgumentException e) {
      Assert.isTrue(e.getMessage().contains('Noon'));
    }
  }

  @IsTest
  static void executesWhenScheduled() {
    setup();
    Test.startTest();
    String id = System.schedule('Test charge run', '0 0 8 ? * SUN-FRI', new DonationChargeScheduler('AM'));
    Test.stopTest();
    Assert.isNotNull(id);
  }

  // ---- N134: catch-up of runs missed while the jobs were unscheduled ----
  static Integer chargesOf(Date d, String slot) {
    return [SELECT COUNT() FROM Charge__c WHERE Scheduled_Date__c = :d AND Slot__c = :slot];
  }

  @IsTest
  static void missedMinchaRunsAfterReschedule() {
    TestDataFactory.chargeEngine(Datetime.newInstance(2026, 11, 4, 20, 30, 0)); // Wed 20:30, Mincha (20:00) missed
    TestDataFactory.activePledges(2, 'TwiceDaily');
    Assert.isTrue(new DonationChargeScheduler('AM').run(WED), 'the morning run did happen');
    Integer am = chargesOf(WED, 'AM');
    Test.startTest();
    List<String> done = DonationChargeScheduler.catchUpMissed();
    Test.stopTest();
    Assert.areEqual(new List<String>{ 'PM' }, done, 'only the missed run');
    Assert.areEqual(2, chargesOf(WED, 'PM'));
    Assert.areEqual(am, chargesOf(WED, 'AM'), 'the morning run is not repeated');
  }

  @IsTest
  static void nothingBeforeTheRunTimeOrTwice() {
    TestDataFactory.chargeEngine(Datetime.newInstance(2026, 11, 4, 7, 0, 0)); // Wed 07:00, before 08:00
    TestDataFactory.activePledges(1, 'TwiceDaily');
    Assert.areEqual(0, DonationChargeScheduler.catchUpMissed().size(), 'not due yet');
    ChargeCalendar.nowOverride = Datetime.newInstance(2026, 11, 4, 21, 0, 0);
    Assert.areEqual(new List<String>{ 'AM', 'PM' }, DonationChargeScheduler.catchUpMissed());
    Assert.areEqual(0, DonationChargeScheduler.catchUpMissed().size(), 'second call: both runs already planned');
    Assert.areEqual(1, chargesOf(WED, 'PM'));
  }

  @IsTest
  static void eveMinchaCatchUpCoversTheRestDays() {
    TestDataFactory.chargeEngine(Datetime.newInstance(2026, 11, 6, 15, 0, 0)); // Fri 15:00 (Eve PM 11:00 missed)
    TestDataFactory.activePledges(1, 'TwiceDaily');
    Assert.isTrue(new DonationChargeScheduler('EveAM').run(FRI));
    Assert.areEqual(new List<String>{ 'EvePM' }, DonationChargeScheduler.catchUpMissed());
    Assert.areEqual(1, chargesOf(FRI, 'PM'));
    Assert.areEqual(1, chargesOf(SAT, 'AM'), 'Shabbat goes with the eve Mincha run');
    Assert.areEqual(1, chargesOf(SAT, 'PM'));
  }

  @IsTest
  static void signupChargeDoesNotCountAsARun() {
    TestDataFactory.chargeEngine(Datetime.newInstance(2026, 11, 4, 9, 0, 0));
    Opportunity p = TestDataFactory.activePledges(1, 'OnceDaily')[0];
    Charge__c c = TestDataFactory.charge(p, WED, 'AM');
    c.ExternalUniqTranId__c = MicroPledges.signupExtId(p.Id);
    c.Attempt_Key__c = c.ExternalUniqTranId__c + '-A1';
    insert c;
    Assert.isFalse(DonationChargeScheduler.planned(WED, 'AM'));
    Assert.areEqual(new List<String>{ 'AM' }, DonationChargeScheduler.catchUpMissed());
    Assert.isTrue(DonationChargeScheduler.planned(WED, 'AM'));
  }

  @IsTest
  static void noCatchUpWhenChargingIsOff() {
    TestDataFactory.chargeEngine(Datetime.newInstance(2026, 11, 4, 21, 0, 0));
    TestDataFactory.activePledges(1, 'TwiceDaily');
    ChargeSettings.overrideValue.Charging_Enabled__c = false;
    Assert.areEqual(0, DonationChargeScheduler.catchUpMissed().size());
    Assert.areEqual(0, [SELECT COUNT() FROM Charge__c]);
  }
}
