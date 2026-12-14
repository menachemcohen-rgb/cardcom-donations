@RestResource(urlMapping='/donations/lowprofile')
global without sharing class DonationLowProfileResource {
  public class BadTaxIdException extends Exception {
  }
  public class BadAmountException extends Exception {
  }
  /**
   * Contract: B4. Body {purpose:'signup', returnUrlBase, terminal?, taxId?}. Response {lowProfileId, url, expiresAt, terminal}.
   * D39: terminal 'Secondary' opens the card page of the Diners terminal; anything else → the primary terminal.
   * taxId: the ID number from the WordPress form. A valid Israeli ID is pre-filled on the Cardcom page; an invalid one
   * → 400 VALIDATION {fields:['taxId']} with no call to Cardcom. The Cardcom ID field is always hidden (N121).
   * cardOwnerName: the donor's name from the form, pre-filled as the card owner's name (the Cardcom name field is hidden).
   * chargeAmount (N131): the amount of one regular charge. With Cardcom_Setting__mdt.Signup_Charge_Enabled__c the card page charges
   * it now (ChargeAndCreateToken, ReturnValue SIGNUPC-…); outside Min..Max or more than 2 decimals → 400 VALIDATION
   * {fields:['chargeAmount']}. Missing, or the setting off → CreateTokenOnly (no charge), as before.
   */
  @HttpPost
  global static void create() {
    RestResponse res = RestContext.response;
    res.addHeader('Content-Type', 'application/json; charset=utf-8');
    Map<String, Object> out;
    try {
      Map<String, Object> b = (Map<String, Object>) JSON.deserializeUntyped(RestContext.request.requestBody.toString());
      String returnUrlBase = (String) b.get('returnUrlBase');
      assertAllowedReturnUrl(returnUrlBase);
      String terminal = CardcomService.terminalKey((String) b.get('terminal'));
      String taxId = b.get('taxId') == null ? null : String.valueOf(b.get('taxId')).trim();
      if (String.isNotBlank(taxId) && !ContactMatcher.validIsraeliId(taxId))
        throw new BadTaxIdException('taxId');
      String ownerName = b.get('cardOwnerName') == null ? null : String.valueOf(b.get('cardOwnerName'));
      Decimal chargeAmount = signupChargeAmount(b.get('chargeAmount'));
      String rv = (chargeAmount != null ? MicroPledges.SIGNUP_CHARGE_RV_PREFIX : 'SIGNUP-') + UUID.randomUUID().toString();
      Map<String, Object> r = CardcomService.createLowProfile(
        terminal,
        rv,
        returnUrlBase,
        'הוראת תרומה יומית',
        taxId,
        ownerName,
        chargeAmount
      ); // B5.1
      out = new Map<String, Object>{
        'lowProfileId' => r.get('LowProfileId'),
        'url' => r.get('Url'),
        'terminal' => terminal,
        'charged' => chargeAmount != null,
        // LP page lifetime is not documented → WP refreshes the iframe after 20 minutes (safe default)
        'expiresAt' => Datetime.now().addMinutes(20).formatGmt('yyyy-MM-dd\'T\'HH:mm:ss\'Z\'')
      };
      res.statusCode = 200;
    } catch (BadTaxIdException e) {
      res.statusCode = 400;
      out = new Map<String, Object>{ 'error' => 'VALIDATION', 'fields' => new List<String>{ 'taxId' } };
    } catch (BadAmountException e) {
      res.statusCode = 400;
      out = new Map<String, Object>{ 'error' => 'VALIDATION', 'fields' => new List<String>{ 'chargeAmount' } };
    } catch (IllegalArgumentException e) {
      res.statusCode = 400;
      out = new Map<String, Object>{ 'error' => 'BAD_RETURN_URL' };
    } catch (CardcomService.TerminalConfigException e) {
      res.statusCode = 400;
      out = new Map<String, Object>{ 'error' => 'TERMINAL_NOT_CONFIGURED' };
    } catch (Exception e) {
      System.debug(LoggingLevel.ERROR, 'LP create ' + e.getMessage());
      res.statusCode = 400;
      out = new Map<String, Object>{ 'error' => 'CARDCOM_ERROR' };
    }
    res.responseBody = Blob.valueOf(JSON.serialize(out));
  }

  /** N131: the amount to charge on the card page, or null for no charge (setting off or no amount sent). */
  @TestVisible
  static Decimal signupChargeAmount(Object raw) {
    if (CardcomService.settings().Signup_Charge_Enabled__c != true || raw == null || String.isBlank(String.valueOf(raw)))
      return null;
    Cardcom_Setting__mdt st = CardcomService.settings();
    Decimal a;
    try {
      a = Decimal.valueOf(String.valueOf(raw).trim());
    } catch (Exception e) {
      throw new BadAmountException('chargeAmount');
    }
    if (a.scale() > 2 || a <= 0 || a < st.Min_Amount__c || a > st.Max_Amount__c)
      throw new BadAmountException('chargeAmount');
    return a.setScale(2);
  }

  /** https + host in Cardcom_Setting__mdt.Allowed_Return_Hosts__c (comma separated). Used also by DonorPortalResource. */
  public static void assertAllowedReturnUrl(String u) {
    if (String.isBlank(u) || !u.startsWith('https://'))
      throw new IllegalArgumentException('return url');
    String host = new Url(u).getHost().toLowerCase();
    Set<String> ok = new Set<String>();
    for (String h : CardcomService.settings().Allowed_Return_Hosts__c.split(','))
      ok.add(h.trim().toLowerCase());
    if (!ok.contains(host))
      throw new IllegalArgumentException('return url');
  }
}
