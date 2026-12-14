/**
 * Cardcom API v11 client. CLAUDE.md B5.9 (authoritative, Part C E8). Credentials come from Named Credential merge fields only.
 * D39: two terminals in one Cardcom account, so one Named Credential (Cardcom) and one API user serve both; only the
 * terminal number differs. PRIMARY (Terminal_Number__c) takes every card except Diners; SECONDARY (Secondary_Terminal_Number__c)
 * is the Diners terminal. A token works only on the terminal that created it, so every call names its terminal; a blank
 * terminal means PRIMARY (pledges older than D39).
 */
public without sharing class CardcomService {
  public class CardcomException extends Exception {
  }
  public class CardcomHttpException extends Exception {
    public Integer status;
    /** ResponseCode from the error body, when Cardcom sent one (null otherwise). */
    public Integer responseCode;
  }
  /**
   * GetTransactionByExternalUniqTran "no successful transaction for this key": Cardcom answers HTTP 400 with this ResponseCode
   * (checked in production 10.11.2026: {"ResponseCode":9998,"Description":"ExternalUniqTranId not found - there is not successful
   * transaction for this ExternalUniqTranId"}).
   */
  public static final Integer EXTERNAL_ID_NOT_FOUND = 9998;
  @TestVisible
  static Cardcom_Setting__mdt settingsOverride;
  /** The terminal has no number in Cardcom_Setting__mdt. Nothing was sent to Cardcom. */
  public class TerminalConfigException extends Exception {
  }
  public static final String PRIMARY = 'Primary';
  public static final String SECONDARY = 'Secondary';

  /** PRIMARY unless the value is exactly SECONDARY (blank, unknown and legacy values → PRIMARY). */
  public static String terminalKey(String t) {
    return t == SECONDARY ? SECONDARY : PRIMARY;
  }
  public static String otherTerminal(String t) {
    return terminalKey(t) == SECONDARY ? PRIMARY : SECONDARY;
  }
  public static Boolean hasSecondary() {
    return settings().Secondary_Terminal_Number__c != null;
  }
  /** Terminals that have a number: PRIMARY, then SECONDARY when configured. */
  public static List<String> terminals() {
    List<String> out = new List<String>{ PRIMARY };
    if (hasSecondary())
      out.add(SECONDARY);
    return out;
  }
  // One account for both terminals (D39): same Named Credential and API user; the terminal is chosen by TerminalNumber.
  static final String API = 'callout:Cardcom/api/v11/';
  static final String AN = '{!$Credential.Cardcom_EC.ApiName}';
  static final String AP = '{!$Credential.Cardcom_EC.ApiPassword}';

  public static Cardcom_Setting__mdt settings() {
    return settingsOverride != null ? settingsOverride : Cardcom_Setting__mdt.getInstance('Default');
  }
  static Long terminalNumber(String t) {
    Decimal n = terminalKey(t) == SECONDARY ? settings().Secondary_Terminal_Number__c : settings().Terminal_Number__c;
    if (n == null)
      throw new TerminalConfigException('Cardcom terminal not configured: ' + terminalKey(t));
    return n.longValue();
  }
  static Map<String, Object> withTerminal(String t) {
    return new Map<String, Object>{ 'TerminalNumber' => terminalNumber(t), 'ApiName' => AN };
  }
  static Boolean isRecurring(String t) {
    return (terminalKey(t) == SECONDARY ? settings().Secondary_Is_Recurring_Terminal__c : settings().Is_Recurring_Terminal__c) == true;
  }

  /** POST; returns parsed body. HTTP 401/400 → CardcomHttpException (Config). HTTP 5xx → CardcomHttpException (Retryable). */
  public static Map<String, Object> post(String path, Map<String, Object> body) {
    return post(PRIMARY, path, body);
  }
  public static Map<String, Object> post(String terminal, String path, Map<String, Object> body) {
    HttpRequest req = new HttpRequest();
    req.setEndpoint(API + path);
    req.setMethod('POST');
    req.setHeader('Content-Type', 'application/json; charset=utf-8');
    req.setTimeout(30000);
    req.setBody(JSON.serialize(body, true)); // suppress nulls
    HttpResponse res = new Http().send(req);
    Integer sc = res.getStatusCode();
    if (sc != 200) {
      CardcomHttpException e = new CardcomHttpException('HTTP ' + sc + ' ' + path + ' ' + res.getBody().left(200));
      e.status = sc;
      e.responseCode = errorCode(res.getBody());
      throw e;
    }
    return (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
  }

  /** ResponseCode of an error body; null when the body isn't JSON or has no numeric ResponseCode. */
  @TestVisible
  static Integer errorCode(String body) {
    try {
      Object c = ((Map<String, Object>) JSON.deserializeUntyped(body)).get('ResponseCode');
      return c == null ? null : Integer.valueOf(String.valueOf(c));
    } catch (Exception e) {
      return null;
    }
  }

  public static Integer code(Map<String, Object> r) {
    Object c = r == null ? null : r.get('ResponseCode');
    return c == null ? -1 : Integer.valueOf(String.valueOf(c));
  }

  // ---- B5.1 ----
  public static Map<String, Object> createTokenLowProfile(String returnValue, String returnUrlBase, String productName) {
    return createTokenLowProfile(PRIMARY, returnValue, returnUrlBase, productName);
  }
  public static Map<String, Object> createTokenLowProfile(String terminal, String returnValue, String returnUrlBase, String productName) {
    return createTokenLowProfile(terminal, returnValue, returnUrlBase, productName, null);
  }
  public static Map<String, Object> createTokenLowProfile(
    String terminal,
    String returnValue,
    String returnUrlBase,
    String productName,
    String taxId
  ) {
    return createTokenLowProfile(terminal, returnValue, returnUrlBase, productName, taxId, null);
  }
  /**
   * N121: the Cardcom page never asks for the card owner's ID or name; both come from our form.
   * taxId: the donor's Israeli ID number. A valid ID is sent pre-filled (UIDefinition.CardOwnerIdentityNumberValue); the ID field
   * is always hidden (IsHideCardOwnerIdentityNumber=true), with or without an ID.
   * ownerName: the donor's name from the form, sent as CardOwnerNameValue with the name field hidden; blank → Cardcom shows its
   * name field.
   */
  public static Map<String, Object> createTokenLowProfile(
    String terminal,
    String returnValue,
    String returnUrlBase,
    String productName,
    String taxId,
    String ownerName
  ) {
    return createLowProfile(terminal, returnValue, returnUrlBase, productName, taxId, ownerName, null);
  }

  /**
   * N131: chargeAmount != null → Operation=ChargeAndCreateToken: the Cardcom page charges this amount (a real debit, captured
   * now) and saves the token in the same step. null → CreateTokenOnly with the J2/J5 check (no charge), as before.
   * No Document is sent either way (the monthly receipt is the only document). JValidateType is sent only for CreateTokenOnly.
   */
  public static Map<String, Object> createLowProfile(
    String terminal,
    String returnValue,
    String returnUrlBase,
    String productName,
    String taxId,
    String ownerName,
    Decimal chargeAmount
  ) {
    Boolean charge = chargeAmount != null;
    String ownerId = ContactMatcher.validIsraeliId(taxId) ? taxId.trim().leftPad(9, '0') : null;
    String name = String.isBlank(ownerName) ? null : ownerName.replaceAll('[\\p{Cntrl}<>]', ' ').normalizeSpace().left(50);
    Map<String, Object> b = withTerminal(terminal);
    b.put('Operation', charge ? OP_CHARGE_AND_TOKEN : 'CreateTokenOnly');
    b.put('ReturnValue', returnValue);
    b.put('Amount', charge ? chargeAmount.setScale(2) : 1); // CreateTokenOnly: required field, nothing is charged (J2)
    b.put('SuccessRedirectUrl', returnUrlBase + '?s=ok');
    b.put('FailedRedirectUrl', returnUrlBase + '?s=fail');
    b.put('CancelRedirectUrl', returnUrlBase + '?s=fail');
    b.put('WebHookUrl', webhookUrl(terminal));
    b.put('ProductName', productName.left(50));
    b.put('Language', 'he');
    b.put('ISOCoinId', 1);
    Map<String, Object> ui = new Map<String, Object>{
      'IsHideCardOwnerName' => String.isNotBlank(name),
      'IsHideCardOwnerEmail' => true,
      'IsHideCardOwnerPhone' => true,
      'IsHideCardOwnerIdentityNumber' => true,
      'IsHideCVV' => false
    };
    if (ownerId != null)
      ui.put('CardOwnerIdentityNumberValue', ownerId);
    if (String.isNotBlank(name))
      ui.put('CardOwnerNameValue', name);
    b.put('UIDefinition', ui);
    Map<String, Object> adv = new Map<String, Object>{ 'ThreeDSecureState' => 'Auto' };
    if (!charge)
      adv.put('JValidateType', settings().Lp_JValidate_Type__c == null ? 2 : settings().Lp_JValidate_Type__c.intValue());
    b.put('AdvancedDefinition', adv);
    Map<String, Object> r = post(terminal, 'LowProfile/Create', b);
    if (code(r) != 0 || String.isBlank((String) r.get('Url')))
      throw new CardcomException('LP_CREATE:' + code(r) + ' ' + r.get('Description'));
    return r; // LowProfileId, Url
  }

  /** The secondary terminal's webhook carries ?terminal=Secondary: a hint for GetLpResult, never trusted (CardcomLpResultJob). */
  @TestVisible
  static String webhookUrl(String terminal) {
    String u = settings().Webhook_Url__c;
    if (terminalKey(terminal) != SECONDARY || String.isBlank(u))
      return u;
    return u + (u.contains('?') ? '&' : '?') + 'terminal=' + SECONDARY;
  }

  // ---- B5.3 ----
  public static Map<String, Object> getLpResult(String lowProfileId) {
    return getLpResult(PRIMARY, lowProfileId);
  }
  public static Map<String, Object> getLpResult(String terminal, String lowProfileId) {
    Map<String, Object> b = withTerminal(terminal);
    b.put('LowProfileId', lowProfileId);
    return post(terminal, 'LowProfile/GetLpResult', b);
  }

  /** A GetLpResult that settles the question for its terminal: a token, or the donor still on the page (5117–5119). */
  public static Boolean isLpKnown(Map<String, Object> r) {
    Integer c = code(r);
    return (c == 0 && cardFrom(r) != null) || (c >= 5117 && c <= 5119);
  }

  public static final String OP_CHARGE_AND_TOKEN = 'ChargeAndCreateToken';

  /** N131: a card page opened with ChargeAndCreateToken (Operation in GetLpResult, or our ReturnValue prefix). */
  public static Boolean isChargeLp(Map<String, Object> r) {
    if (r == null)
      return false;
    if (String.valueOf(r.get('Operation')) == OP_CHARGE_AND_TOKEN)
      return true;
    Object rv = r.get('ReturnValue');
    return rv != null && String.valueOf(rv).startsWith(MicroPledges.SIGNUP_CHARGE_RV_PREFIX);
  }

  /** The first charge made by the card page (N131). */
  public class SignupCharge {
    public String tranzactionId, approvalNumber, last4;
    public Decimal amount;
  }

  /**
   * N131: the completed (captured) charge in a ChargeAndCreateToken GetLpResult, or null. Completed = ResponseCode 0 at the top,
   * TranzactionInfo present with TranzactionId > 0, and TranzactionInfo.ResponseCode 0 when given. A token alone, a J2/J5 check or
   * an authorization (700/701) is never a completed charge.
   */
  public static SignupCharge signupChargeFrom(Map<String, Object> lp) {
    if (code(lp) != 0 || !(lp.get('TranzactionInfo') instanceof Map<String, Object>))
      return null;
    Map<String, Object> tr = (Map<String, Object>) lp.get('TranzactionInfo');
    if (tr.get('ResponseCode') != null && code(tr) != 0)
      return null;
    Object tid = tr.get('TranzactionId');
    if (tid == null || !Pattern.matches('\\d{1,18}', String.valueOf(tid)) || Long.valueOf(String.valueOf(tid)) <= 0)
      return null;
    SignupCharge c = new SignupCharge();
    c.tranzactionId = String.valueOf(tid);
    c.amount = tr.get('Amount') == null ? null : Decimal.valueOf(String.valueOf(tr.get('Amount'))).setScale(2);
    if (c.amount == null || c.amount <= 0)
      return null; // can't be recorded; the nightly reconciliation reports the Cardcom transaction (Missing_In_Salesforce)
    c.approvalNumber = tr.get('ApprovalNumber') == null ? null : String.valueOf(tr.get('ApprovalNumber')).left(20);
    c.last4 = tr.get('Last4CardDigitsString') == null ? null : String.valueOf(tr.get('Last4CardDigitsString'));
    return c;
  }

  /** Parsed card data from GetLpResult (Last4 may be null for CreateTokenOnly — B5.3). */
  public class CardData {
    public String token, expMMYY, last4;
    public Date tokenExpiry;
  }
  public static CardData cardFrom(Map<String, Object> lp) {
    Map<String, Object> ti = (Map<String, Object>) lp.get('TokenInfo');
    if (ti == null || String.isBlank((String) ti.get('Token')))
      return null;
    CardData d = new CardData();
    d.token = (String) ti.get('Token');
    Integer mm = Integer.valueOf(String.valueOf(ti.get('CardMonth')));
    String yy = String.valueOf(ti.get('CardYear')).right(2);
    d.expMMYY = String.valueOf(mm).leftPad(2, '0') + yy;
    String ex = (String) ti.get('TokenExDate');
    if (String.isNotBlank(ex) && ex.length() == 8)
      d.tokenExpiry = Date.newInstance(Integer.valueOf(ex.left(4)), Integer.valueOf(ex.mid(4, 2)), Integer.valueOf(ex.right(2)));
    Map<String, Object> tr = (Map<String, Object>) lp.get('TranzactionInfo'); // normally null for CreateTokenOnly
    if (tr != null && tr.get('Last4CardDigitsString') != null)
      d.last4 = String.valueOf(tr.get('Last4CardDigitsString'));
    return d;
  }

  // ---- B5.4 ----
  public static Map<String, Object> chargeToken(String token, String expMMYY, Decimal amount, String attemptKey) {
    return chargeToken(PRIMARY, token, expMMYY, amount, attemptKey);
  }
  public static Map<String, Object> chargeToken(String terminal, String token, String expMMYY, Decimal amount, String attemptKey) {
    Map<String, Object> b = withTerminal(terminal);
    b.put('Amount', amount.setScale(2));
    b.put('Token', token);
    b.put('CardExpirationMMYY', expMMYY);
    b.put('ExternalUniqTranId', attemptKey);
    b.put('ExternalUniqUniqTranIdResponse', true);
    b.put('ISOCoinId', 1);
    b.put('NumOfPayments', 1);
    Map<String, Object> adv = new Map<String, Object>{ 'SendNote' => false };
    if (isRecurring(terminal))
      adv.put('IsAutoRecurringPayment', true);
    b.put('Advanced', adv);
    return post(terminal, 'Transactions/Transaction', b);
  }

  // ---- B5.5 ----
  /**
   * @return TranzactionInfo map if a SUCCESSFUL transaction exists for the key, else null.
   * "Not found" comes back as HTTP 400 + ResponseCode 9998 → null. Any other HTTP 400 (e.g. a wrong ApiName) is still thrown,
   * so a configuration problem never looks like "not charged" and is never charged again.
   */
  public static Map<String, Object> findSuccessByExternalId(String attemptKey) {
    return findSuccessByExternalId(PRIMARY, attemptKey);
  }
  public static Map<String, Object> findSuccessByExternalId(String terminal, String attemptKey) {
    Map<String, Object> b = withTerminal(terminal);
    b.put('ExternalUniqTranId', attemptKey);
    Map<String, Object> r;
    try {
      r = post(terminal, 'Transactions/GetTransactionByExternalUniqTran', b);
    } catch (CardcomHttpException e) {
      if (e.status == 400 && e.responseCode == EXTERNAL_ID_NOT_FOUND)
        return null;
      throw e;
    }
    Object tid = r.get('TranzactionId');
    return (code(r) == 0 && tid != null && Long.valueOf(String.valueOf(tid)) > 0) ? r : null;
  }

  // ---- B5.6 ----
  public class TxnSummary {
    public String tranzactionId;
    public Decimal amount;
    public Boolean isSuccess, isRefundOrCancel;
    public Datetime created;
  }
  /** One page. Caller loops while result.size() == pageSize. */
  public static List<TxnSummary> listTransactions(Date d, Integer page, Integer pageSize) {
    return listTransactions(PRIMARY, d, page, pageSize);
  }
  public static List<TxnSummary> listTransactions(String terminal, Date d, Integer page, Integer pageSize) {
    String dd = Datetime.newInstance(d, Time.newInstance(12, 0, 0, 0)).format('ddMMyyyy');
    Map<String, Object> b = new Map<String, Object>{
      'ApiName' => AN,
      'ApiPassword' => AP,
      'FromDate' => dd,
      'ToDate' => dd,
      'TranStatus' => 'All',
      'Page' => page,
      'Page_size' => pageSize,
      'LimitForTerminal' => terminalNumber(terminal)
    };
    Map<String, Object> r = post(terminal, 'Transactions/ListTransactions', b);
    if (code(r) != 0)
      throw new CardcomException('LIST:' + code(r) + ' ' + r.get('Description'));
    List<TxnSummary> out = new List<TxnSummary>();
    List<Object> rows = (List<Object>) r.get('Tranzactions');
    if (rows == null)
      return out;
    for (Object o : rows) {
      Map<String, Object> t = (Map<String, Object>) o;
      TxnSummary s = new TxnSummary();
      s.tranzactionId = String.valueOf(t.get('TranzactionId'));
      s.amount = t.get('Amount') == null ? null : Decimal.valueOf(String.valueOf(t.get('Amount')));
      s.isSuccess = code(t) == 0;
      String dt = String.valueOf(t.get('DealType'));
      s.isRefundOrCancel = t.get('IsRefund') == true || dt == 'Cancel' || dt == 'Refund';
      out.add(s);
    }
    return out;
  }

  // ---- B5.7 ----
  /** Documents are issued by the Cardcom account, which owns both terminals (D39), so one receipt covers charges on either. */
  public static Map<String, Object> createDocument(Map<String, Object> body) {
    body.put('ApiName', AN);
    body.put('ApiPassword', AP);
    return post(PRIMARY, 'Documents/CreateDocument', body);
  }

  /** Remove secrets/token before persisting. */
  public static String redact(Map<String, Object> m) {
    if (m == null)
      return null;
    Map<String, Object> c = m.clone();
    for (String k : new List<String>{ 'Token', 'ApiPassword', 'ApiName', 'CardOwnerIdentityNumber' })
      c.remove(k);
    if (c.get('TokenInfo') instanceof Map<String, Object>) {
      Map<String, Object> ti = ((Map<String, Object>) c.get('TokenInfo')).clone();
      ti.remove('Token');
      ti.remove('CardOwnerIdentityNumber');
      c.put('TokenInfo', ti);
    }
    return JSON.serialize(c).left(32768);
  }
}
