<?php
use PHPUnit\Framework\TestCase;

/** E2E fixes 1, 4, 5: no card session for an invalid form; one pledge per LowProfileId; only real submissions are rate-counted. */
final class FormAjaxTest extends TestCase
{
    private const LP = '0f3c2b1a-1111-2222-3333-444455556666';

    protected function setUp(): void
    {
        $GLOBALS['orgdon_test_transients'] = ['orgdon_sf_token' => 'tok', 'orgdon_sf_instance' => 'https://org.my.salesforce.com'];
        $GLOBALS['orgdon_test_options'] = [];
        $GLOBALS['orgdon_test_http'] = [];
        $GLOBALS['orgdon_test_http_reply'] = function ($url, $args) {
            if (str_ends_with($url, '/donations/lowprofile'))
                return ['code' => 200, 'body' => json_encode(['lowProfileId' => self::LP, 'url' => 'https://secure.cardcom.solutions/EA/x', 'expiresAt' => '2030-01-01T00:00:00Z'])];
            return ['code' => 200, 'body' => json_encode(['pledgeId' => '006x', 'status' => 'Pending_Verification'])];
        };
        $_SERVER['REMOTE_ADDR'] = '203.0.113.9';
        $_POST = [];
    }

    private function form(array $over = []): array
    {
        return array_merge(['first_name' => 'ישראל', 'last_name' => 'ישראלי', 'email' => 'a@example.com', 'phone' => '0521234567',
            'tax_id' => '123456782', 'shacharit_amount' => '3', 'frequency' => 'OnceDaily', 'terms' => '1'], $over);
    }

    /** Older tests submit without opening a card page first: record the page as opened with the form's ID (see the item 7 tests). */
    private bool $autoSeedLp = true;

    private function call(string $method, array $post): OrgdonTestJson
    {
        if ($method === 'ajax_submit' && $this->autoSeedLp && !empty($post['lp_id'])) {
            $k = Org_Form::lp_tax_key($post['lp_id']);
            if (get_transient($k) === false) set_transient($k, Org_Validator::il_id((string) ($post['tax_id'] ?? '')) ?? '', 60);
        }
        $_POST = $post;
        try { Org_Form::$method(); } catch (OrgdonTestJson $j) { return $j; }
        $this->fail('no JSON response');
    }

    private function sfCalls(string $path): int
    {
        return count(array_filter($GLOBALS['orgdon_test_http'], fn($u) => str_ends_with($u, $path)));
    }

    public function testNoCardSessionForAnInvalidForm(): void
    {
        foreach (['0', '3.333', ''] as $amount) {
            $r = $this->call('ajax_lp', $this->form(['shacharit_amount' => $amount]));
            $this->assertFalse($r->ok, "amount $amount");
            $this->assertSame(422, $r->status);
            $this->assertArrayHasKey('shacharit_amount', $r->data['fields']);
            $this->assertSame('סכום לא תקין – נא לבחור סכום בין 1 ל-40 ₪', $r->data['fields']['shacharit_amount'], 'existing message text');
        }
        $r = $this->call('ajax_lp', $this->form(['shacharit_amount' => '41']));
        $this->assertSame(422, $r->status);
        $this->assertSame('הסכום המקסימלי הוא 40 ₪ ליום', $r->data['fields']['shacharit_amount'], 'ATA-6: above the maximum');
        $r = $this->call('ajax_lp', $this->form(['email' => 'nope', 'phone' => '12345', 'first_name' => '']));
        $this->assertSame(422, $r->status);
        $this->assertEqualsCanonicalizing(['email', 'phone', 'first_name'], array_keys($r->data['fields']));
        $this->assertSame(0, $this->sfCalls('/donations/lowprofile'), 'Cardcom session never created');

        $r = $this->call('ajax_lp', $this->form());
        $this->assertTrue($r->ok);
        $this->assertSame(self::LP, $r->data['lpId']);
        $this->assertSame(1, $this->sfCalls('/donations/lowprofile'));
    }

    public function testOneLowProfileIdGivesOnePledge(): void
    {
        $first = $this->call('ajax_submit', $this->form(['lp_id' => self::LP]));
        $this->assertTrue($first->ok);
        $again = $this->call('ajax_submit', $this->form(['lp_id' => self::LP]));
        $this->assertTrue($again->ok, 'a retry gets the same success');
        $this->assertSame($first->data['message'], $again->data['message']);
        $this->assertSame(1, $this->sfCalls('/donations/pledge'), 'Salesforce called once');
        $this->assertSame([], $GLOBALS['orgdon_test_options'], 'lock released');
    }

    public function testConcurrentSubmitWaitsInsteadOfCallingSalesforce(): void
    {
        add_option('orgdon_lock_' . md5(strtolower(self::LP)), time());
        $r = $this->call('ajax_submit', $this->form(['lp_id' => self::LP]));
        $this->assertFalse($r->ok);
        $this->assertSame(409, $r->status);
        $this->assertTrue($r->data['pending']);
        $this->assertSame(0, $this->sfCalls('/donations/pledge'));
    }

    public function testStaleLockIsTakenOver(): void
    {
        add_option('orgdon_lock_' . md5(strtolower(self::LP)), time() - 3600);
        $this->assertTrue($this->call('ajax_submit', $this->form(['lp_id' => self::LP]))->ok);
    }

    public function testAlreadyUsedInSalesforceIsAnsweredAsDone(): void
    {
        $GLOBALS['orgdon_test_http_reply'] = fn($u, $a) => ['code' => 400, 'body' => json_encode(['error' => 'LP_ALREADY_USED'])];
        $r = $this->call('ajax_submit', $this->form(['lp_id' => self::LP]));
        $this->assertTrue($r->data['done']);
        $this->assertTrue($this->call('ajax_submit', $this->form(['lp_id' => self::LP]))->ok, 'remembered as done');
    }

    public function testValidationErrorsAndPageLoadsAreNotRateCounted(): void
    {
        for ($i = 0; $i < 20; $i++) {
            $r = $this->call('ajax_submit', $this->form(['shacharit_amount' => '0', 'lp_id' => self::LP]));
            $this->assertSame(422, $r->status, "attempt $i is a validation error, not a rate-limit block");
        }
        $this->assertTrue(Org_Rate_Limiter::allowed('submit', Org_Form::submit_max()));
        // real submissions (each with its own card session) are counted
        for ($i = 0; $i < Org_Form::submit_max(); $i++) {
            $this->assertTrue($this->call('ajax_submit', $this->form(['lp_id' => sprintf('0f3c2b1a-1111-2222-3333-%012d', $i)]))->ok);
        }
        $blocked = $this->call('ajax_submit', $this->form(['lp_id' => '0f3c2b1a-1111-2222-3333-999999999999']));
        $this->assertSame(429, $blocked->status);
    }

    /** The JSON sent to Salesforce /donations/pledge for each frequency. */
    public function testPledgePayloadPerFrequency(): void
    {
        $sent = [];
        $GLOBALS['orgdon_test_http_reply'] = function ($url, $args) use (&$sent) {
            $sent[] = json_decode($args['body'], true);
            return ['code' => 200, 'body' => json_encode(['pledgeId' => '006x', 'status' => 'Pending_Verification'])];
        };
        $cases = [
            ['TwiceDaily', ['shacharit_amount' => '3', 'mincha_amount' => '5'], 3, 5],
            ['TwiceDaily', ['shacharit_amount' => '4', 'mincha_amount' => '', 'same_amount' => '1'], 4, 4],
            ['OnceDaily',  ['shacharit_amount' => '2', 'mincha_amount' => '9'], 2, null],
            ['MinchaOnly', ['shacharit_amount' => '', 'mincha_amount' => '6.5'], null, 6.5],
        ];
        foreach ($cases as $i => [$freq, $amounts, $sh, $mi]) {
            $lp = sprintf('0f3c2b1a-1111-2222-3333-%012d', 100 + $i);
            $this->assertTrue($this->call('ajax_submit', array_merge($this->form(['frequency' => $freq, 'lp_id' => $lp]), $amounts))->ok, $freq);
            $p = $sent[$i];
            $this->assertSame($freq, $p['frequency']);
            $this->assertEquals($sh, $p['shacharitAmount'], "$freq shacharit");
            $this->assertEquals($mi, $p['minchaAmount'], "$freq mincha");
            $this->assertArrayHasKey('shacharitAmount', $p, 'null is sent, not omitted');
            $this->assertArrayHasKey('minchaAmount', $p);
            $this->assertArrayNotHasKey('amount', $p);
            $this->assertSame($lp, $p['lowProfileId']);
            $this->assertSame('203.0.113.9', $p['clientIp']);
        }
    }

    public function testSalesforceValidationFieldsReachTheAmountInputs(): void
    {
        $GLOBALS['orgdon_test_http_reply'] = fn($u, $a) => ['code' => 400, 'body' => json_encode(['error' => 'VALIDATION', 'fields' => ['minchaAmount']])];
        $r = $this->call('ajax_submit', $this->form(['frequency' => 'MinchaOnly', 'mincha_amount' => '3', 'lp_id' => self::LP]));
        $this->assertSame(422, $r->status);
        $this->assertSame(['mincha_amount'], array_keys($r->data['fields']));
    }

    public function testDefaultsWhenConstantsAreMissing(): void
    {
        $this->assertSame(600, Org_Form::window());
        $this->assertSame(5, Org_Form::submit_max());
        $this->assertSame(10, Org_Form::lp_max());
    }

    /** D39: the Diners box sends the card session and the pledge to the second Cardcom terminal; without it, the main one. */
    public function testDinersBoxChoosesTheSecondTerminal(): void
    {
        if (!defined('ORG_DONATION_DINERS')) define('ORG_DONATION_DINERS', true);
        $sent = [];
        $reply = $GLOBALS['orgdon_test_http_reply'];
        $GLOBALS['orgdon_test_http_reply'] = function ($url, $args) use (&$sent, $reply) {
            $sent[] = [parse_url($url, PHP_URL_PATH), json_decode($args['body'], true)];
            return $reply($url, $args);
        };
        $this->assertTrue($this->call('ajax_lp', $this->form(['diners' => '1']))->ok);
        $this->assertTrue($this->call('ajax_lp', $this->form())->ok);
        $this->assertTrue($this->call('ajax_submit', $this->form(['diners' => '1', 'lp_id' => self::LP]))->ok);
        $this->assertSame('/services/apexrest/donations/lowprofile', $sent[0][0]);
        $this->assertSame('Secondary', $sent[0][1]['terminal']);
        $this->assertSame('Primary', $sent[1][1]['terminal']);
        $this->assertSame('/services/apexrest/donations/pledge', $sent[2][0]);
        $this->assertSame('Secondary', $sent[2][1]['terminal']);
    }

    /** The validated ID number from the form goes to /donations/lowprofile as taxId; none → null (Cardcom shows its ID field). */
    public function testCardSessionCarriesTheFormIdNumber(): void
    {
        $sent = [];
        $reply = $GLOBALS['orgdon_test_http_reply'];
        $GLOBALS['orgdon_test_http_reply'] = function ($url, $args) use (&$sent, $reply) {
            $sent[] = json_decode($args['body'], true);
            return $reply($url, $args);
        };
        $this->assertTrue($this->call('ajax_lp', $this->form(['tax_id' => '18']))->ok);
        $this->assertSame('000000018', $sent[0]['taxId'], 'validated and left-padded before it is sent');
        $this->assertSame('ישראל ישראלי', $sent[0]['cardOwnerName'], 'N121: the card owner name comes from the form');
        $this->assertTrue($this->call('ajax_lp', $this->form(['tax_id' => '']))->ok);
        $this->assertArrayHasKey('taxId', $sent[1]);
        $this->assertNull($sent[1]['taxId'], 'no ID: nothing to pre-fill');
        $bad = $this->call('ajax_lp', $this->form(['tax_id' => '123456789']));
        $this->assertSame(422, $bad->status, 'an invalid ID never reaches Salesforce');
        $this->assertArrayHasKey('tax_id', $bad->data['fields']);
        $this->assertCount(2, $sent);
    }

    /** N132: the card page charges one regular charge: Shacharit's amount, or Mincha's for "רק מנחה". */
    public function testCardSessionCarriesTheFirstChargeAmount(): void
    {
        $sent = [];
        $reply = $GLOBALS['orgdon_test_http_reply'];
        $GLOBALS['orgdon_test_http_reply'] = function ($url, $args) use (&$sent, $reply) {
            $sent[] = json_decode($args['body'], true);
            return $reply($url, $args);
        };
        $this->assertTrue($this->call('ajax_lp', $this->form(['shacharit_amount' => '3.50']))->ok);
        $this->assertEquals(3.5, $sent[0]['chargeAmount']);
        $this->assertTrue($this->call('ajax_lp', $this->form(['frequency' => 'TwiceDaily', 'shacharit_amount' => '5', 'mincha_amount' => '2']))->ok);
        $this->assertEquals(5, $sent[1]['chargeAmount'], 'both prayers: the Shacharit amount');
        $this->assertTrue($this->call('ajax_lp', $this->form(['frequency' => 'MinchaOnly', 'shacharit_amount' => '', 'mincha_amount' => '4']))->ok);
        $this->assertEquals(4, $sent[2]['chargeAmount'], 'Mincha only: the Mincha amount');
    }

    /** N132: the form asks for the result of the first charge; each Salesforce answer becomes a status and the message to show. */
    public function testChargeStatusMessages(): void
    {
        $answers = [
            [200, ['status' => 'Success', 'amount' => 3.5], 'Success', 'החיוב הראשון בסך 3.50 ₪ עבר בהצלחה. תודה! הוראת התרומה נקלטה.'],
            [200, ['status' => 'Failed'], 'Failed', 'החיוב לא עבר בהצלחה. ניתן לנסות שוב עם אותו כרטיס או עם כרטיס אחר.'],
            [200, ['status' => 'Pending'], 'Pending', Org_Form::MSG_CHARGE_PENDING],
            [200, ['status' => 'NotCharged'], 'NotCharged', Org_Form::MSG_THANKS],
            [500, ['error' => 'INTERNAL'], 'Pending', Org_Form::MSG_CHARGE_PENDING],
        ];
        foreach ($answers as [$code, $body, $status, $message]) {
            $sent = [];
            $GLOBALS['orgdon_test_http_reply'] = function ($url, $args) use (&$sent, $code, $body) {
                $sent[] = [parse_url($url, PHP_URL_PATH), json_decode($args['body'], true)];
                return ['code' => $code, 'body' => json_encode($body)];
            };
            $r = $this->call('ajax_status', ['lp_id' => self::LP]);
            $this->assertTrue($r->ok);
            $this->assertSame($status, $r->data['status']);
            $this->assertSame($message, $r->data['message']);
            $this->assertSame('/services/apexrest/donations/charge-status', $sent[0][0]);
            $this->assertSame(self::LP, $sent[0][1]['lowProfileId']);
        }
        $this->assertSame(400, $this->call('ajax_status', ['lp_id' => 'nope'])->status);
    }

    /** Item 7: the ID sent with each card page is kept per LowProfileId and must match the ID in the submitted form. */
    public function testSubmitWithTheSameIdAsTheCardPageIsAccepted(): void
    {
        $this->autoSeedLp = false;
        $this->assertTrue($this->call('ajax_lp', $this->form(['tax_id' => '123456782']))->ok);
        $this->assertSame('123456782', get_transient(Org_Form::lp_tax_key(self::LP)));
        $this->assertTrue($this->call('ajax_submit', $this->form(['tax_id' => '123456782', 'lp_id' => self::LP]))->ok);
        $this->assertSame(1, $this->sfCalls('/donations/pledge'));
    }

    public function testSubmitWithoutIdAfterACardPageWithoutIdIsAccepted(): void
    {
        $this->autoSeedLp = false;
        $this->assertTrue($this->call('ajax_lp', $this->form(['tax_id' => '']))->ok);
        $this->assertSame('', get_transient(Org_Form::lp_tax_key(self::LP)));
        $this->assertTrue($this->call('ajax_submit', $this->form(['tax_id' => '', 'lp_id' => self::LP]))->ok);
    }

    public function testSubmitWithAnotherIdAsksToConfirmTheCardAgain(): void
    {
        $this->autoSeedLp = false;
        $this->assertTrue($this->call('ajax_lp', $this->form(['tax_id' => '123456782']))->ok);
        foreach ([['tax_id' => '18'], ['tax_id' => '']] as $over) {
            $r = $this->call('ajax_submit', $this->form($over + ['lp_id' => self::LP]));
            $this->assertFalse($r->ok);
            $this->assertSame('נא לאשר שוב את פרטי הכרטיס', $r->data['message']);
            $this->assertTrue($r->data['renewCard'], 'the form opens a new card page');
        }
        $this->assertSame(0, $this->sfCalls('/donations/pledge'), 'Salesforce never called');
        $this->assertTrue(Org_Rate_Limiter::allowed('submit', 1), 'not rate-counted');
        $this->assertSame([], $GLOBALS['orgdon_test_options'], 'lock released');
    }

    public function testSubmitForACardPageUnknownHereAsksToConfirmTheCardAgain(): void
    {
        $this->autoSeedLp = false;
        $r = $this->call('ajax_submit', $this->form(['lp_id' => self::LP]));
        $this->assertTrue($r->data['renewCard']);
        $this->assertSame(0, $this->sfCalls('/donations/pledge'));
    }

    /** Without ORG_DONATION_TERMS_URL the "תנאי ההוראה" link goes to the site's /terms/ page. */
    public function testTermsUrlDefaultsToTheTermsPage(): void
    {
        if (defined('ORG_DONATION_TERMS_URL')) $this->markTestSkipped('ORG_DONATION_TERMS_URL is defined in this run');
        $this->assertSame('https://www.example.org.il/terms/', Org_Form::terms_url());
    }
}
