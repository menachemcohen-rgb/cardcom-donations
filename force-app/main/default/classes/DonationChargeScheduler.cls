/**
 * Scheduled charge run (B9, Part C E6): one job per kind — AM, PM, EveAM, EvePM — all on SUN-FRI crons;
 * ChargeCalendar.shouldRun decides whether today is a run day for this kind.
 */
public with sharing class DonationChargeScheduler implements Schedulable {
  final String kind;

  public DonationChargeScheduler(String kind) {
    if (!ChargeCalendar.KINDS.contains(kind))
      throw new IllegalArgumentException('Unknown schedule kind: ' + kind);
    this.kind = kind;
  }

  public void execute(SchedulableContext sc) {
    run(Date.today());
  }

  /** @return true if a planning run was started. */
  @TestVisible
  Boolean run(Date today) {
    Charge_Settings__c s = ChargeSettings.get();
    if (s.Charging_Enabled__c != true)
      return false; // emergency switch (B2.6)
    Boolean oneRun = s.Runs_Per_Day__c == 1;
    if ((kind == 'PM' || kind == 'EvePM') && oneRun)
      return false; // one run a day: the morning run plans every slot (D36)
    if (!ChargeCalendar.shouldRun(kind, today))
      return false;
    ChargePlanner.plan(today, ChargeCalendar.slotFor(kind), oneRun);
    return true;
  }

  /**
   * N134: runs today's charge runs that were missed while the jobs were not scheduled (a redeploy unschedules them, or a new time
   * was applied after it had already passed today). Called by DonationSetup after SCHEDULE_ALL / RESCHEDULE.
   * A run counts as missed when its time today has passed, it is a run day for its kind (shouldRun, Charging_Enabled__c,
   * Runs_Per_Day__c — the same checks as the scheduled run) and no scheduled charge of today's date and slot exists
   * (signup charges don't count). Planning is idempotent (unique Attempt_Key__c), so a run that did happen is never doubled.
   * Runs of earlier days are not made up.
   * @return the kinds that were run now, in order.
   */
  public static List<String> catchUpMissed() {
    Datetime now = ChargeCalendar.now();
    Date today = now.date();
    Charge_Settings__c s = ChargeSettings.get();
    Map<String, String> timeOf = new Map<String, String>{
      'AM' => s.AM_Time__c,
      'EveAM' => s.Eve_AM_Time__c,
      'PM' => s.PM_Time__c,
      'EvePM' => s.Eve_PM_Time__c
    };
    List<String> done = new List<String>();
    for (String kind : new List<String>{ 'AM', 'EveAM', 'PM', 'EvePM' }) {
      if (!ChargeCalendar.shouldRun(kind, today))
        continue;
      Integer[] hm = ChargeSettings.hm(timeOf.get(kind));
      if (now.time() < Time.newInstance(hm[0], hm[1], 0, 0))
        continue; // not due yet: the scheduled job will run it
      if (planned(today, ChargeCalendar.slotFor(kind)))
        continue;
      if (new DonationChargeScheduler(kind).run(today))
        done.add(kind);
    }
    return done;
  }

  /** Whether a scheduled run already planned (date, slot): ExternalUniqTranId PLG-{pledgeId}-{yyyyMMdd}-{slot}. */
  @TestVisible
  static Boolean planned(Date d, String slot) {
    String pattern = 'PLG-%-' + Datetime.newInstance(d, Time.newInstance(12, 0, 0, 0)).format('yyyyMMdd') + '-' + slot;
    return [SELECT COUNT() FROM Charge__c WHERE Scheduled_Date__c = :d AND ExternalUniqTranId__c LIKE :pattern LIMIT 1] > 0;
  }
}
