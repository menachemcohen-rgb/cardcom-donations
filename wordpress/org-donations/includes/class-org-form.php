<?php
if (!defined('ABSPATH')) exit;

final class Org_Form {
    // Amounts come from Salesforce (Cardcom_Setting__mdt.Default, N123) through Org_Settings. These defaults, and the
    // wp-config.php constants ORG_DONATION_MIN_AMOUNT / _MAX_AMOUNT / ORG_DONATION_PRESETS, are only the fallback.
    const MIN = Org_Settings::MIN; const MAX = Org_Settings::MAX;
    const PRESETS = Org_Settings::PRESETS;

    // Rate-limit defaults; override in wp-config.php with ORG_DONATION_RL_WINDOW / _SUBMIT_MAX / _LP_MAX.
    const RL_WINDOW = 600;      // seconds, fixed window from the first counted request
    const RL_SUBMIT_MAX = 5;    // pledge submissions per window per IP (validated, non-duplicate ones only)
    const RL_LP_MAX = 10;       // Cardcom card sessions per window per IP (created only for a valid form)

    const LOCK_TTL = 120;       // seconds a submission lock may be held before it is considered stale
    const DONE_TTL = DAY_IN_SECONDS;
    const LP_TAX_TTL = DAY_IN_SECONDS; // the ID number pre-filled on each card page, kept until the form is sent (item 7)

    const MSG_THANKS = 'תודה! הוראת התרומה התקבלה.';
    // N132: result of the first charge, shown right after the card is saved
    const MSG_CHARGE_OK = 'החיוב הראשון בסך %s ₪ עבר בהצלחה. תודה! הוראת התרומה נקלטה.';
    const MSG_CHARGE_FAILED = 'החיוב לא עבר בהצלחה. ניתן לנסות שוב עם אותו כרטיס או עם כרטיס אחר.';
    const MSG_CHARGE_PENDING = 'הכרטיס נקלט והחיוב עדיין בבדיקה מול חברת האשראי. אישור יישלח אליך במייל.';
    const RL_STATUS_MAX = 60;   // charge-status checks per window per IP (the form asks every few seconds for up to a minute)
    const MSG_TOO_MANY = 'בוצעו ניסיונות רבים. נסו שוב בעוד מספר דקות.';
    const MSG_RECONFIRM_CARD = 'נא לאשר שוב את פרטי הכרטיס';

    public static function register(): void {
        add_shortcode('org_donation_form', [self::class, 'render']);
        add_action('wp_ajax_org_donation_lp',             [self::class, 'ajax_lp']);
        add_action('wp_ajax_nopriv_org_donation_lp',      [self::class, 'ajax_lp']);
        add_action('wp_ajax_org_donation_refresh',        [self::class, 'ajax_lp']);   // older cached JS
        add_action('wp_ajax_nopriv_org_donation_refresh', [self::class, 'ajax_lp']);
        add_action('wp_ajax_org_donation_submit',         [self::class, 'ajax_submit']);
        add_action('wp_ajax_nopriv_org_donation_submit',  [self::class, 'ajax_submit']);
        add_action('wp_ajax_org_donation_status',         [self::class, 'ajax_status']);
        add_action('wp_ajax_nopriv_org_donation_status',  [self::class, 'ajax_status']);
    }

    public static function min_amount(): float { return (float) Org_Settings::get()['min']; }
    public static function max_amount(): float { return (float) Org_Settings::get()['max']; }

    /** @return float[] the amount buttons (Salesforce, N123; see Org_Settings for the fallbacks); values outside min..max dropped. */
    public static function presets(): array {
        $min = self::min_amount(); $max = self::max_amount();
        $out = [];
        foreach (Org_Settings::get()['presets'] as $v) {
            if (is_numeric($v) && (float) $v >= $min && (float) $v <= $max) $out[] = $v + 0;
        }
        if (!$out) foreach (self::PRESETS as $v) if ($v >= $min && $v <= $max) $out[] = $v;
        return $out;
    }

    // Card frame heights, ATA-6: defaults 880px / 1150px in donation-form.css; override with ORG_DONATION_FRAME_HEIGHT / ORG_DONATION_FRAME_HEIGHT_MOBILE.

    /** Inline CSS variables for the card frame heights, or '' when the defaults in donation-form.css apply. */
    public static function frame_style(): string {
        $out = [];
        foreach (['--orgdon-frame-h' => 'ORG_DONATION_FRAME_HEIGHT', '--orgdon-frame-h-mobile' => 'ORG_DONATION_FRAME_HEIGHT_MOBILE'] as $var => $c) {
            $v = orgdon_const($c);
            if (ctype_digit($v) && (int) $v >= 400 && (int) $v <= 3000) $out[] = $var . ':' . (int) $v . 'px';
        }
        return implode(';', $out);
    }

    public static function window(): int     { return Org_Rate_Limiter::cfg('ORG_DONATION_RL_WINDOW', self::RL_WINDOW); }
    public static function submit_max(): int { return Org_Rate_Limiter::cfg('ORG_DONATION_RL_SUBMIT_MAX', self::RL_SUBMIT_MAX); }
    public static function lp_max(): int     { return Org_Rate_Limiter::cfg('ORG_DONATION_RL_LP_MAX', self::RL_LP_MAX); }

    /**
     * Two Cardcom terminals (D39): the main one doesn't clear Diners cards, so a donor who ticks "כרטיס דיינרס" gets the card page
     * of the second terminal. Turn the option on in wp-config.php with define('ORG_DONATION_DINERS', true) once Salesforce has
     * the second terminal (Cardcom_Setting__mdt.Secondary_Terminal_Number__c).
     */
    public static function diners_enabled(): bool {
        return in_array(strtolower(orgdon_const('ORG_DONATION_DINERS')), ['1', 'true', 'yes', 'on'], true);
    }

    /** Salesforce terminal key for this request: 'Secondary' only when the option is on and the donor ticked the Diners box. */
    public static function terminal(array $in): string {
        return self::diners_enabled() && !empty($in['diners']) ? 'Secondary' : 'Primary';
    }

    /**
     * N121: the Cardcom page never asks for the card owner's ID or name; both come from this form.
     * @param ?string $taxId the validated ID number from the form (9 digits) or null; pre-filled on the Cardcom page when given.
     * @param string $ownerName the donor's first and last name from the form, pre-filled as the card owner's name.
     */
    private static function create_lp(string $terminal, ?string $taxId, string $ownerName = '', ?float $chargeAmount = null): array {
        $r = Org_SF_Client::post('/donations/lowprofile', [
            'purpose' => 'signup',
            'returnUrlBase' => home_url('/cardcom-return/'),
            'terminal' => $terminal,
            'taxId' => $taxId,
            'cardOwnerName' => $ownerName,
            'chargeAmount' => $chargeAmount,
        ]);
        if ($r['code'] !== 200 || empty($r['body']['url'])) throw new RuntimeException('LP');
        return $r['body'];
    }

    /**
     * N132: amount of one regular charge, charged on the card page at signup: Shacharit's amount, or Mincha's for "רק מנחה".
     * Salesforce charges it only when its Signup_Charge_Enabled__c setting is on, and checks it against min/max again.
     */
    public static function signup_charge_amount(array $data): ?float {
        return $data['shacharitAmount'] ?? $data['minchaAmount'] ?? null;
    }

    /** Link of "תנאי ההוראה": ORG_DONATION_TERMS_URL, else the site's /terms/ page. */
    public static function terms_url(): string {
        $u = orgdon_const('ORG_DONATION_TERMS_URL');
        return $u !== '' ? $u : home_url('/terms/');
    }

    /** Renders the form only. The Cardcom card session is created later, by ajax_lp, once the form is valid (no token for an invalid form). */
    public static function render(): string {
        if (!orgdon_configured()) return '<p class="orgdon-error">הטופס אינו זמין כרגע.</p>';
        wp_enqueue_style('orgdon-form', ORGDON_URL . 'assets/donation-form.css', [], ORGDON_VER);
        wp_enqueue_script('orgdon-form', ORGDON_URL . 'assets/donation-form.js', [], ORGDON_VER, true);
        wp_localize_script('orgdon-form', 'ORGDON', [
            'ajaxUrl'       => admin_url('admin-ajax.php'),
            'nonce'         => wp_create_nonce('org_donation'),
            'cardcomOrigin' => orgdon_const('ORG_CARDCOM_ORIGIN', 'https://secure.cardcom.solutions'),
            'selfOrigin'    => ORG_DONATION_ORIGIN,
            'min' => self::min_amount(), 'max' => self::max_amount(),
            'diners' => self::diners_enabled(),
            'parentOrigin' => orgdon_const('ORG_DONATION_PARENT_ORIGIN', '*'),   // page that embeds the form (Elementor iframe)
        ]);
        ob_start();
        $frame_style = self::frame_style();
        $presets = self::presets(); $terms_url = self::terms_url(); $diners = self::diners_enabled();
        include ORGDON_DIR . 'templates/form.php';
        return ob_get_clean();
    }

    /**
     * Creates (or renews) the Cardcom card session for a form that passes the same validation as the final submit, card excepted.
     * Invalid input → 422 and nothing is counted or created.
     */
    public static function ajax_lp(): void {
        check_ajax_referer('org_donation', 'nonce');
        $in = wp_unslash($_POST);
        $v = Org_Validator::signup($in, self::min_amount(), self::max_amount(), false);
        if ($v['errors']) wp_send_json_error(['fields' => $v['errors'], 'message' => 'נא לתקן את השדות המסומנים.'], 422);
        if (!Org_Rate_Limiter::allowed('lp', self::lp_max())) wp_send_json_error(['message' => self::MSG_TOO_MANY], 429);
        Org_Rate_Limiter::count('lp', self::window());
        $taxId = $v['data']['taxId'];
        $ownerName = trim($v['data']['firstName'] . ' ' . $v['data']['lastName']);
        try { $lp = self::create_lp(self::terminal($in), $taxId, $ownerName, self::signup_charge_amount($v['data'])); }
        catch (Throwable $t) { wp_send_json_error(['message' => 'לא ניתן לטעון כעת את טופס התשלום.'], 502); }
        set_transient(self::lp_tax_key($lp['lowProfileId']), $taxId ?? '', self::LP_TAX_TTL);
        wp_send_json_success(['lpId' => $lp['lowProfileId'], 'url' => $lp['url'], 'expiresAt' => $lp['expiresAt'] ?? null,
            'charged' => !empty($lp['charged'])]);   // N132: the card page charges the first charge
    }

    /** Salesforce returns VALIDATION fields as a list of API names (B4); the form expects field => message (spec-consistency N63). */
    public static function sf_fields(array $fields): array {
        $map = ['firstName' => 'first_name', 'lastName' => 'last_name', 'email' => 'email', 'phone' => 'phone', 'taxId' => 'tax_id',
                'shacharitAmount' => 'shacharit_amount', 'minchaAmount' => 'mincha_amount', 'frequency' => 'frequency', 'termsAccepted' => 'terms', 'lowProfileId' => 'card'];
        $out = [];
        foreach ($fields as $f) {
            if (is_string($f) && isset($map[$f])) $out[$map[$f]] = 'נא לבדוק שדה זה';
        }
        return $out;
    }

    /** Transient holding the ID number sent to Cardcom for a LowProfileId ('' = none). */
    public static function lp_tax_key(string $lp): string { return 'orgdon_lptax_' . md5(strtolower($lp)); }

    private static function done_key(string $lp): string { return 'orgdon_done_' . md5(strtolower($lp)); }
    private static function lock_key(string $lp): string { return 'orgdon_lock_' . md5(strtolower($lp)); }

    /** One submission per LowProfileId at a time. add_option is a single INSERT on a unique key, so only one request wins. */
    private static function lock(string $lp): bool {
        $k = self::lock_key($lp);
        if (add_option($k, time(), '', false)) return true;
        if ((int) get_option($k) < time() - self::LOCK_TTL) {      // left behind by a crashed request
            delete_option($k);
            return add_option($k, time(), '', false);
        }
        return false;
    }

    public static function ajax_submit(): void {
        check_ajax_referer('org_donation', 'nonce');
        $in = wp_unslash($_POST);
        $lp = is_string($in['lp_id'] ?? null) && preg_match('/^[0-9a-fA-F-]{20,64}$/', $in['lp_id']) ? $in['lp_id'] : null;

        // Idempotency: a retry or double click for a LowProfileId already accepted gets the same answer, without a new call.
        if ($lp && get_transient(self::done_key($lp))) wp_send_json_success(['message' => self::MSG_THANKS]);
        if ($lp && !self::lock($lp)) wp_send_json_error(['message' => 'שומרים...', 'pending' => true], 409);

        [$ok, $data, $status] = self::submit_once($in, $lp);
        if ($lp) delete_option(self::lock_key($lp));          // before sending: wp_send_json_* ends the request
        if ($ok) wp_send_json_success($data);
        wp_send_json_error($data, $status);
    }

    /** @return array{0:bool,1:array,2:int} */
    private static function submit_once(array $in, ?string $lp): array {
        if (!Org_Rate_Limiter::allowed('submit', self::submit_max())) return [false, ['message' => 'בוצעו ניסיונות רבים. נסו שוב מאוחר יותר.'], 429];
        $v = Org_Validator::signup($in, self::min_amount(), self::max_amount());
        if ($v['errors']) return [false, ['fields' => $v['errors'], 'message' => 'נא להשלים את פרטי הטופס וללחוץ "סיום".'], 422];
        // The card page was opened with an ID number pre-filled (and hidden). If the form now has another one, or this card page is
        // unknown here, the card must be confirmed again on a new card page carrying the current ID.
        $sentTax = get_transient(self::lp_tax_key($v['data']['lowProfileId']));
        if ($sentTax === false || (string) $sentTax !== (string) ($v['data']['taxId'] ?? '')) {
            return [false, ['message' => self::MSG_RECONFIRM_CARD, 'renewCard' => true, 'fields' => ['card' => self::MSG_RECONFIRM_CARD]], 409];
        }
        Org_Rate_Limiter::count('submit', self::window());     // only real (valid) submissions are counted
        $payload = $v['data'] + ['clientIp' => Org_Rate_Limiter::ip(), 'terminal' => self::terminal($in)];
        try { $r = Org_SF_Client::post('/donations/pledge', $payload); }
        catch (Throwable $t) { return [false, ['message' => 'אירעה שגיאה בשמירה. נסו שוב. אם הבעיה חוזרת – פנו אלינו.'], 502]; }
        $err = $r['body']['error'] ?? '';
        if ($r['code'] === 200 || $err === 'LP_ALREADY_USED') {
            set_transient(self::done_key($v['data']['lowProfileId']), 1, self::DONE_TTL);
            return $r['code'] === 200
                ? [true, ['message' => self::MSG_THANKS], 200]
                : [false, ['message' => 'ההוראה כבר נקלטה. תודה!', 'done' => true], 409];
        }
        if ($err === 'VALIDATION') return [false, ['fields' => self::sf_fields($r['body']['fields'] ?? []), 'message' => 'נא לתקן את השדות המסומנים.'], 422];
        return [false, ['message' => 'אירעה שגיאה בשמירה. נסו שוב. אם הבעיה חוזרת – פנו אלינו.'], 502];
    }

    /**
     * N132: result of the first charge right after the card was saved. Salesforce asks Cardcom (GetLpResult) when it hasn't
     * processed the card page yet. Answer: status Success | Failed | Pending | NotCharged, with the message to show.
     */
    public static function ajax_status(): void {
        check_ajax_referer('org_donation', 'nonce');
        $in = wp_unslash($_POST);
        $lp = is_string($in['lp_id'] ?? null) && preg_match('/^[0-9a-fA-F-]{20,64}$/', $in['lp_id']) ? $in['lp_id'] : null;
        if (!$lp) wp_send_json_error(['message' => 'שגיאה.'], 400);
        if (!Org_Rate_Limiter::allowed('status', self::RL_STATUS_MAX)) wp_send_json_success(['status' => 'Pending', 'message' => self::MSG_CHARGE_PENDING]);
        Org_Rate_Limiter::count('status', self::window());
        try { $r = Org_SF_Client::post('/donations/charge-status', ['lowProfileId' => $lp, 'terminal' => self::terminal($in)]); }
        catch (Throwable $t) { wp_send_json_success(['status' => 'Pending', 'message' => self::MSG_CHARGE_PENDING]); }
        $st = $r['code'] === 200 ? (string) ($r['body']['status'] ?? '') : '';
        if ($st === 'Success') {
            $amount = isset($r['body']['amount']) ? number_format((float) $r['body']['amount'], 2) : '';
            wp_send_json_success(['status' => 'Success', 'message' => sprintf(self::MSG_CHARGE_OK, $amount)]);
        }
        if ($st === 'Failed')     wp_send_json_success(['status' => 'Failed', 'message' => self::MSG_CHARGE_FAILED]);
        if ($st === 'NotCharged') wp_send_json_success(['status' => 'NotCharged', 'message' => self::MSG_THANKS]);
        wp_send_json_success(['status' => 'Pending', 'message' => self::MSG_CHARGE_PENDING]);
    }
}
