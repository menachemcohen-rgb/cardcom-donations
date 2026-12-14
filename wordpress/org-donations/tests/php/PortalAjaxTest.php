<?php
use PHPUnit\Framework\TestCase;

/** Donor page: Shacharit/Mincha amounts, card replacement (card only), no stop endpoint. */
final class PortalAjaxTest extends TestCase
{
    private const TOKEN = 'eyJwIjoiMDA2eCIsImEiOiJjYXJkIiwidiI6MX0.signature_abcdefghij';

    protected function setUp(): void
    {
        $GLOBALS['orgdon_test_transients'] = ['orgdon_sf_token' => 'tok', 'orgdon_sf_instance' => 'https://org.my.salesforce.com'];
        $GLOBALS['orgdon_test_http'] = [];
        $GLOBALS['orgdon_test_sent'] = [];
        $GLOBALS['orgdon_test_http_reply'] = function ($url, $args) {
            $GLOBALS['orgdon_test_sent'][] = json_decode($args['body'], true);
            if (str_ends_with($url, '/donor/card'))
                return ['code' => 200, 'body' => json_encode(['lowProfileId' => 'lp-card-0000000009', 'url' => 'https://secure.cardcom.solutions/EA/x', 'expiresAt' => 'x'])];
            if (str_ends_with($url, '/donor/card/status'))
                return ['code' => 200, 'body' => json_encode(['status' => 'Completed', 'last4' => '1234', 'amount' => 7, 'shacharitAmount' => 7, 'minchaAmount' => 5])];
            return ['code' => 404, 'body' => '{}'];
        };
        $_SERVER['REMOTE_ADDR'] = '203.0.113.' . random_int(1, 250);
    }

    private function call(string $method, array $post): OrgdonTestJson
    {
        $_POST = $post + ['token' => self::TOKEN, 'nonce' => 'n'];
        try { Org_Portal::$method(); } catch (OrgdonTestJson $j) { return $j; }
        $this->fail('no JSON response');
    }

    public function testCardSendsNoAmount(): void
    {
        $r = $this->call('ajax_card', ['amount' => '7', 'shacharitAmount' => '7']);
        $this->assertTrue($r->ok);
        $this->assertSame(['token', 'returnUrlBase', 'clientIp'], array_keys($GLOBALS['orgdon_test_sent'][0]), 'card change = card only');
    }

    public function testCardStatusReturnsTheAmounts(): void
    {
        $r = $this->call('ajax_card_status', ['lpId' => 'lp-card-0000000009']);
        $this->assertSame('Completed', $r->data['status']);
        $this->assertSame('1234', $r->data['last4']);
        $this->assertSame(7.0, $r->data['shacharitAmount']);
        $this->assertSame(5.0, $r->data['minchaAmount']);
    }

    public function testAmountChangeIsGone(): void
    {
        // N130: the amount is changed only through the office
        $this->assertFalse(method_exists(Org_Portal::class, 'ajax_amount'));
        $src = file_get_contents(dirname(__DIR__, 2) . '/includes/class-org-portal.php')
             . file_get_contents(dirname(__DIR__, 2) . '/templates/portal.php')
             . file_get_contents(dirname(__DIR__, 2) . '/assets/donor-portal.js');
        $this->assertStringNotContainsString('/donor/amount', $src);
        $this->assertStringNotContainsString('data-tab="amount"', $src);
        $this->assertStringNotContainsString('עדכון סכום', $src);
        $this->assertStringNotContainsString('orgdon-amount-form', $src);
        $this->assertStringNotContainsString("post('amount'", $src);
        $this->assertStringContainsString('לשינוי סכום התרומה', Org_Portal::portal_contact_line());
    }

    public function testContextMapsFrequencyAndAmounts(): void
    {
        foreach ([
            ['TwiceDaily', 3, 5, 'שחרית ומנחה', 3.0, 5.0],
            ['OnceDaily', 3, null, 'רק שחרית', 3.0, null],
            ['MinchaOnly', null, 4, 'רק מנחה', null, 4.0],
        ] as [$code, $sh, $mi, $he, $esh, $emi]) {
            $GLOBALS['orgdon_test_http_reply'] = fn($u, $a) => ['code' => 200, 'body' => json_encode([
                'action' => 'amount', 'firstName' => 'דנה', 'amount' => $sh ?? $mi, 'frequency' => $code,
                'shacharitAmount' => $sh, 'minchaAmount' => $mi, 'last4' => '1234', 'expMMYY' => '0930',
                'minAmount' => 1, 'maxAmount' => 50, 'presets' => [1, 3, 5]])];
            $d = $this->call('ajax_context', [])->data;
            $this->assertSame($he, $d['frequency']);
            $this->assertSame($code, $d['frequencyCode']);
            $this->assertSame($esh, $d['shacharitAmount'], $code);
            $this->assertSame($emi, $d['minchaAmount'], $code);
        }
    }

    public function testStopEndpointIsGone(): void
    {
        $this->assertFalse(method_exists(Org_Portal::class, 'ajax_stop'));
        $src = file_get_contents(dirname(__DIR__, 2) . '/includes/class-org-portal.php')
             . file_get_contents(dirname(__DIR__, 2) . '/templates/portal.php')
             . file_get_contents(dirname(__DIR__, 2) . '/assets/donor-portal.js');
        $this->assertStringNotContainsString('/donor/stop', $src);
        $this->assertStringNotContainsString('הפסקת חיובים', $src);   // the footer says to call the office to stop
        $this->assertStringNotContainsString("'stop'", $src);
    }
}
