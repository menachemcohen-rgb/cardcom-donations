// N134 — ONE-OFF, DO NOT RUN without the client's decision.
// Makes up the Mincha run of 14.12.2026 that never ran (deploy 15:12, jobs back 15:15:30).
// For every pledge that is Active now, was Active before 15:15 that day and has a Mincha amount, it creates the missing logical
// charge PLG-{pledgeId}-20261214-PM (attempt 1, Run_Date = today) and starts the dispatcher. It is charged as a separate
// transaction, with retries as usual. Re-running adds nothing (unique Attempt_Key__c).
// Run as the integration user (Asia/Jerusalem), on a working day, outside the charge times.
Date missed = Date.newInstance(2026, 12, 14);
Datetime runAt = Datetime.newInstance(missed, Time.newInstance(15, 15, 0, 0));
Boolean dryRun = true; // set to false to create the charges
List<Charge__c> toInsert = new List<Charge__c>();
Decimal total = 0;
List<Opportunity> pledges = ChargePlanner.queryPledges(Date.today(), null);
Map<Id, Opportunity> activated = new Map<Id, Opportunity>(
  [SELECT Id, Activated_At__c FROM Opportunity WHERE Id IN :new Map<Id, Opportunity>(pledges).keySet() AND Type = :MicroPledges.TYPE]
);
for (Opportunity p : pledges) {
  if (String.isBlank(p.Token__c) || !MicroPledges.hasSlot(p.Frequency__c, MicroPledges.SLOT_MINCHA)
      || MicroPledges.amountFor(p, MicroPledges.SLOT_MINCHA) == null)
    continue;
  Datetime act = activated.get(p.Id).Activated_At__c;
  if (act == null || act > runAt)
    continue; // not Active yet at 15:15 that day
  Charge__c c = ChargePlanner.buildAttempt(p, missed, MicroPledges.SLOT_MINCHA, 1, ChargeCalendar.now(), Date.today());
  toInsert.add(c);
  total += c.Amount__c;
}
System.debug('Mincha 14.12 make-up: ' + toInsert.size() + ' pledges, total ' + total + ' ILS');
if (!dryRun) {
  System.debug('created ' + ChargePlanner.insertAttempts(toInsert));
  if (!ChargeRunLock.isChainActive()) ChargeDispatcher.start();
}
