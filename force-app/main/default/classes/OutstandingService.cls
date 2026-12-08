/**
 * ATA-16 (N128): declined charges are collected by the pledge's next charge, in one transaction.
 * - A final failure declined by the card company (Error_Category__c Card_Declined / Card_Dead) is flagged Added_To_Outstanding__c
 *   (ChargeOutcomeHandler.finalFailure). Technical failures (Unknown: timeout, 5xx, exception; Config) are never flagged: they may
 *   have been charged, or nothing reached Cardcom. Only Active pledges are charged, so only they accumulate.
 * - At send time (ChargeQueueable) the first attempt per pledge in a link carries every unrecovered flagged amount:
 *   Amount__c = slot amount + Recovered_Amount__c. No cap. Retries recompute at their own send.
 *   No collection while another attempt that carried a recovery has an unknown outcome (could have been charged).
 * - When an attempt carrying Recovered_Amount__c becomes Success (charge, ALREADY_CHARGED or ReconciliationJob), the oldest
 *   unrecovered flagged charges up to that amount get Recovered_By__c = that attempt (ChargeTrigger → markRecovered).
 *   When it fails, nothing is recovered and its slot amount (Amount__c − Recovered_Amount__c) is what gets flagged.
 * - Opportunity.Outstanding_Amount__c = sum of unrecovered flagged slot amounts; 0 when the pledge is not Active (Stopped/Cancelled
 *   pledges are never charged or collected). Donor emails and receipts are unchanged: they show the amount charged.
 */
public without sharing class OutstandingService {
  public static final Set<String> CATEGORIES = new Set<String>{ 'Card_Declined', 'Card_Dead' };

  /** A final failure that the donor owes (declined by the card company, not a technical/unknown outcome). */
  public static Boolean isOwed(Charge__c c) {
    return c.Status__c == 'Failed' &&
      c.Is_Final_Failure__c == true &&
      CATEGORIES.contains(c.Error_Category__c) &&
      c.getPopulatedFieldsAsMap().get('Needs_Reconciliation__c') != true; // not always selected (ChargeQueueable)
  }

  /** The slot's own amount: what was charged minus the part that collected earlier debts. */
  public static Decimal slotAmount(Charge__c c) {
    Decimal a = c.Amount__c == null ? 0 : c.Amount__c;
    return a - (c.Recovered_Amount__c == null ? 0 : c.Recovered_Amount__c);
  }

  /** Unrecovered owed attempts per pledge, oldest first. */
  public static Map<Id, List<Charge__c>> openDebts(Set<Id> pledgeIds) {
    Map<Id, List<Charge__c>> out = new Map<Id, List<Charge__c>>();
    if (pledgeIds == null || pledgeIds.isEmpty())
      return out;
    for (Charge__c c : [
      SELECT Id, Pledge__c, Amount__c, Recovered_Amount__c, Executed_At__c
      FROM Charge__c
      WHERE Pledge__c IN :pledgeIds AND Added_To_Outstanding__c = TRUE AND Recovered_By__c = NULL AND Status__c = 'Failed'
      ORDER BY Executed_At__c ASC NULLS FIRST, Id ASC
      LIMIT 10000
    ]) {
      if (!out.containsKey(c.Pledge__c))
        out.put(c.Pledge__c, new List<Charge__c>());
      out.get(c.Pledge__c).add(c);
    }
    return out;
  }

  public static Map<Id, Decimal> totals(Map<Id, List<Charge__c>> debts) {
    Map<Id, Decimal> out = new Map<Id, Decimal>();
    for (Id pid : debts.keySet()) {
      Decimal s = 0;
      for (Charge__c c : debts.get(pid))
        s += slotAmount(c);
      out.put(pid, s);
    }
    return out;
  }

  public static Map<Id, Decimal> outstanding(Set<Id> pledgeIds) {
    return totals(openDebts(pledgeIds));
  }

  /** Attempt keys per pledge of attempts that carried a recovery and whose outcome is still unknown. */
  public static Map<Id, Set<String>> unknownCarriers(Set<Id> pledgeIds) {
    Map<Id, Set<String>> out = new Map<Id, Set<String>>();
    if (pledgeIds == null || pledgeIds.isEmpty())
      return out;
    for (Charge__c c : [
      SELECT Pledge__c, Attempt_Key__c
      FROM Charge__c
      WHERE Pledge__c IN :pledgeIds AND Recovered_Amount__c > 0 AND Status__c = 'Failed' AND Needs_Reconciliation__c = TRUE
    ]) {
      if (!out.containsKey(c.Pledge__c))
        out.put(c.Pledge__c, new Set<String>());
      out.get(c.Pledge__c).add(c.Attempt_Key__c);
    }
    return out;
  }

  /** ChargeTrigger (after update): attempts that became Success while carrying a recovery mark the debts they collected. */
  public static void markRecovered(List<Charge__c> news, Map<Id, Charge__c> olds) {
    List<Charge__c> carriers = new List<Charge__c>();
    Set<Id> pledgeIds = new Set<Id>();
    for (Charge__c c : news) {
      Charge__c o = olds == null ? null : olds.get(c.Id);
      if (
        c.Status__c == 'Success' &&
        (o == null ||
        o.Status__c != 'Success') &&
        c.Recovered_Amount__c != null &&
        c.Recovered_Amount__c > 0
      ) {
        carriers.add(c);
        pledgeIds.add(c.Pledge__c);
      }
    }
    if (carriers.isEmpty())
      return;
    Map<Id, List<Charge__c>> debts = openDebts(pledgeIds);
    Map<Id, Charge__c> upd = new Map<Id, Charge__c>();
    for (Charge__c carrier : carriers) {
      Decimal remaining = carrier.Recovered_Amount__c;
      for (Charge__c d : debts.containsKey(carrier.Pledge__c) ? debts.get(carrier.Pledge__c) : new List<Charge__c>()) {
        if (upd.containsKey(d.Id) || d.Id == carrier.Id)
          continue;
        Decimal a = slotAmount(d);
        if (a > remaining)
          break; // oldest first: the debts sent with this attempt are the oldest ones
        upd.put(d.Id, new Charge__c(Id = d.Id, Recovered_By__c = carrier.Id));
        remaining -= a;
      }
      if (remaining != 0)
        System.debug(LoggingLevel.WARN, 'Recovery ' + carrier.Id + ': ' + remaining + ' not matched to declined charges');
    }
    if (!upd.isEmpty())
      update upd.values(); // ChargeTrigger → PledgeRollupService (Outstanding_Amount__c)
  }
}
