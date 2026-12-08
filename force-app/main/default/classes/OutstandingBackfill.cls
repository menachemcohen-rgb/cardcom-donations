/**
 * ATA-16 (N128) one-off: flags the declined final failures that happened before the feature (Added_To_Outstanding__c), so the next
 * charge of each Active pledge collects them. Only Active pledges; Stopped/Cancelled pledges are left alone.
 * Dry run first (lists pledges, counts and amounts; changes nothing):
 *   System.debug(OutstandingBackfill.run(true));
 * Then, after approval:
 *   System.debug(OutstandingBackfill.run(false));
 * Idempotent: already-flagged or already-recovered attempts are not selected again.
 */
public without sharing class OutstandingBackfill {
  public static List<Charge__c> candidates() {
    String pledgeType = MicroPledges.TYPE;
    String active = MicroPledges.STAGE_ACTIVE;
    Set<String> cats = OutstandingService.CATEGORIES;
    return [
      SELECT Id, Name, Pledge__c, Pledge__r.Pledge_Number__c, Amount__c, Recovered_Amount__c, Scheduled_Date__c, Slot__c, Error_Code__c
      FROM Charge__c
      WHERE
        Status__c = 'Failed'
        AND Is_Final_Failure__c = TRUE
        AND Error_Category__c IN :cats
        AND Needs_Reconciliation__c = FALSE
        AND Added_To_Outstanding__c = FALSE
        AND Recovered_By__c = NULL
        AND Pledge__r.Type = :pledgeType
        AND Pledge__r.StageName = :active
      ORDER BY Pledge__r.Pledge_Number__c, Executed_At__c
      LIMIT 5000
    ];
  }

  /** @return a summary per pledge (number, charges, amount) and the total. dryRun = true changes nothing. */
  public static String run(Boolean dryRun) {
    List<Charge__c> cs = candidates();
    Map<String, Integer> counts = new Map<String, Integer>();
    Map<String, Decimal> sums = new Map<String, Decimal>();
    List<String> order = new List<String>();
    Decimal total = 0;
    for (Charge__c c : cs) {
      String k = c.Pledge__r.Pledge_Number__c;
      if (!counts.containsKey(k)) {
        order.add(k);
        counts.put(k, 0);
        sums.put(k, 0);
      }
      Decimal a = OutstandingService.slotAmount(c);
      counts.put(k, counts.get(k) + 1);
      sums.put(k, sums.get(k) + a);
      total += a;
    }
    List<String> lines = new List<String>{
      (dryRun ? 'DRY RUN' : 'APPLIED') +
      ': ' +
      order.size() +
      ' pledges, ' +
      cs.size() +
      ' charges, ' +
      total +
      ' ILS'
    };
    for (String k : order)
      lines.add(k + ': ' + counts.get(k) + ' charges, ' + sums.get(k) + ' ILS');
    if (!dryRun && !cs.isEmpty()) {
      List<Charge__c> upd = new List<Charge__c>();
      for (Charge__c c : cs)
        upd.add(new Charge__c(Id = c.Id, Added_To_Outstanding__c = true));
      update upd; // ChargeTrigger → PledgeRollupService → Outstanding_Amount__c
    }
    return String.join(lines, '\n');
  }
}
