/**
 * N132: result of the first charge, asked by the WordPress form right after the donor saved the card.
 * POST /donations/charge-status {lowProfileId, terminal?} → 200 {status, amount?}
 *   Success     the card page charged and Cardcom confirmed a completed charge (TranzactionId > 0, ResponseCode 0)
 *   Failed      Cardcom answered and there is no completed charge (declined, token only on a charging page, unknown page).
 *               On a charging page the pledge goes to Verification_Failed at once (not after 6 checks / 90 minutes).
 *   Pending     the donor is still on the Cardcom page (5117–5119) or Cardcom couldn't be reached: ask again shortly
 *   NotCharged  a token-only card page (Signup_Charge_Enabled__c off or an old plugin): no charge was expected
 * A pledge not processed yet is checked with Cardcom now (GetLpResult) and processed through CardcomLpResultJob.apply, the same
 * idempotent path as the webhook and the sweeper. A processed pledge is answered from Salesforce without calling Cardcom.
 */
@RestResource(urlMapping='/donations/charge-status')
global without sharing class DonationChargeStatusResource {
  public static final String SUCCESS = 'Success', FAILED = 'Failed', PENDING = 'Pending', NOT_CHARGED = 'NotCharged';

  @HttpPost
  global static void check() {
    RestResponse res = RestContext.response;
    res.addHeader('Content-Type', 'application/json; charset=utf-8');
    Map<String, Object> out;
    try {
      Map<String, Object> b = (Map<String, Object>) JSON.deserializeUntyped(RestContext.request.requestBody.toString());
      String lp = b.get('lowProfileId') == null ? null : String.valueOf(b.get('lowProfileId')).trim();
      if (String.isBlank(lp) || !Pattern.matches('[A-Za-z0-9-]{10,64}', lp)) {
        res.statusCode = 400;
        out = new Map<String, Object>{ 'error' => 'VALIDATION', 'fields' => new List<String>{ 'lowProfileId' } };
      } else {
        out = statusFor(lp, b.get('terminal') == null ? null : String.valueOf(b.get('terminal')));
        res.statusCode = 200;
      }
    } catch (Exception e) {
      System.debug(LoggingLevel.ERROR, 'charge status ' + e.getMessage() + ' ' + e.getStackTraceString());
      res.statusCode = 500;
      out = new Map<String, Object>{ 'error' => 'INTERNAL' };
    }
    res.responseBody = Blob.valueOf(JSON.serialize(out));
  }

  public static Map<String, Object> statusFor(String lp, String terminalHint) {
    Opportunity p = find(lp);
    if (p != null && p.Lp_Processed__c)
      return fromSalesforce(p);
    // Not processed yet: ask Cardcom now. No DML happened in this request, so the callout is allowed.
    String t = p != null && p.Cardcom_Terminal__c != null ? p.Cardcom_Terminal__c : CardcomService.terminalKey(terminalHint);
    if (!CardcomService.hasSecondary())
      t = CardcomService.PRIMARY;
    Map<String, Object> r = lpResult(t, lp);
    if (CardcomService.hasSecondary() && (r == null || !CardcomService.isLpKnown(r))) {
      Map<String, Object> r2 = lpResult(CardcomService.otherTerminal(t), lp); // D39: the page may be on the other terminal
      if (r2 != null && CardcomService.isLpKnown(r2)) {
        r = r2;
        t = CardcomService.otherTerminal(t);
      }
    }
    if (r == null)
      return result(PENDING, null); // Cardcom unreachable: the form asks again, the sweeper keeps checking
    Integer code = CardcomService.code(r);
    if (code >= 5117 && code <= 5119)
      return result(PENDING, null);
    CardcomLpResultJob.apply(new Map<String, Map<String, Object>>{ lp => r }, new Map<String, String>{ lp => t }, new Set<String>());
    if (CardcomService.isChargeLp(r)) {
      CardcomService.SignupCharge sc = code == 0 ? CardcomService.signupChargeFrom(r) : null;
      if (sc != null)
        return result(SUCCESS, sc.amount);
      failNow(lp); // a charging page that Cardcom answered without a completed charge: no reason to wait 6 checks
      return result(FAILED, null);
    }
    if (code == 0 && CardcomService.cardFrom(r) != null)
      return result(NOT_CHARGED, null);
    return result(FAILED, null);
  }

  /**
   * Definite failure of the first charge: the pledge goes to Verification_Failed now (Lp_Processed__c = true, so the webhook,
   * the sweeper and later status checks leave it alone). Only a pledge still pending; runs after the GetLpResult callout.
   */
  static void failNow(String lp) {
    String pledgeType = MicroPledges.TYPE, pending = MicroPledges.STAGE_PENDING;
    List<Opportunity> ps = [
      SELECT Id
      FROM Opportunity
      WHERE LowProfileId__c = :lp AND Type = :pledgeType AND StageName = :pending
      LIMIT 1
      FOR UPDATE
    ];
    if (ps.isEmpty())
      return;
    update new Opportunity(Id = ps[0].Id, StageName = MicroPledges.STAGE_VERIFICATION_FAILED, Lp_Processed__c = true);
  }

  static Map<String, Object> fromSalesforce(Opportunity p) {
    String key = MicroPledges.signupExtId(p.Id) + '-A1';
    List<Charge__c> c = [SELECT Amount__c FROM Charge__c WHERE Attempt_Key__c = :key AND Status__c = 'Success' LIMIT 1];
    if (!c.isEmpty())
      return result(SUCCESS, c[0].Amount__c);
    if (p.StageName == MicroPledges.STAGE_VERIFICATION_FAILED || String.isBlank(p.Token__c))
      return result(FAILED, null);
    return result(NOT_CHARGED, null);
  }

  static Opportunity find(String lp) {
    String pledgeType = MicroPledges.TYPE;
    List<Opportunity> ps = [
      SELECT Id, StageName, Lp_Processed__c, Token__c, Cardcom_Terminal__c
      FROM Opportunity
      WHERE LowProfileId__c = :lp AND Type = :pledgeType
      LIMIT 1
    ];
    return ps.isEmpty() ? null : ps[0];
  }

  static Map<String, Object> lpResult(String terminal, String lp) {
    try {
      return CardcomService.getLpResult(terminal, lp);
    } catch (Exception e) {
      System.debug(LoggingLevel.WARN, 'GetLpResult (' + terminal + ') failed for ' + lp + ': ' + e.getMessage());
      return null;
    }
  }

  static Map<String, Object> result(String status, Decimal amount) {
    Map<String, Object> m = new Map<String, Object>{ 'status' => status };
    if (amount != null)
      m.put('amount', amount);
    return m;
  }
}
