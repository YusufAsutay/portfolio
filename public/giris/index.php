<?php
/**
 * =====================================================================
 * yusufasty.com.tr — Yönetim girişi
 * Ders ödevi: kaba kuvvet (brute force) saldırısını fail2ban ile engelleme
 * =====================================================================
 *
 * Nasıl çalışır?
 *   1) Ziyaretçi kullanıcı adı ve şifre girer.
 *   2) Bilgiler yanlışsa bu sayfa /var/log/yusufasty/giris.log dosyasına,
 *      denemeyi yapanın IP adresini içeren bir satır yazar:
 *        2026-12-03 10:15:22 GIRIS_BASARISIZ ip=203.0.113.7 sebep=sifre kullanici="admin"
 *   3) fail2ban bu dosyayı izler. 10 dakika içinde aynı IP'den 5 satır görürse
 *      o IP'yi güvenlik duvarında 1 saat engeller (80/443 portları).
 *
 * Kullanıcı adı ve şifrenin özeti (hash) bu dosyada ya da GitHub'da DEĞİL,
 * sunucuda /etc/yusufasty/giris.php dosyasında durur. O dosyayı
 * sunucu/giris-kurulum.sh oluşturur.
 */

declare(strict_types=1);

const AYAR_DOSYASI = '/etc/yusufasty/giris.php';
const LOG_DOSYASI = '/var/log/yusufasty/giris.log';
const DENEME_SINIRI = 5; // yalnızca ekrandaki bilgi metni için; asıl sınır fail2ban kuralında

// ---------------------------------------------------------------------
// Yardımcılar
// ---------------------------------------------------------------------

/** HTML'e yazılacak metni zararsız hâle getirir (XSS'e karşı). */
function e(string $metin): string
{
    return htmlspecialchars($metin, ENT_QUOTES | ENT_SUBSTITUTE, 'UTF-8');
}

/**
 * Giriş denemesini log dosyasına bir satır olarak yazar.
 * Biçim sabittir; fail2ban filtresi (sunucu/fail2ban/filter.d/yusufasty-giris.conf) bu biçimi okur.
 */
function log_yaz(string $olay, string $sebep, string $kullanici): void
{
    $ip = $_SERVER['REMOTE_ADDR'] ?? '-';

    // Kullanıcı adını temizle: harf, rakam ve . _ @ - dışındaki her şey "_" olur, en fazla 40 karakter.
    // Böylece saldırgan yeni satıra geçip sahte bir "ip=..." satırı yazamaz (log enjeksiyonu).
    $temiz = substr((string) preg_replace('/[^A-Za-z0-9._@-]/', '_', $kullanici), 0, 40);

    $satir = sprintf(
        "%s %s ip=%s sebep=%s kullanici=\"%s\"\n",
        gmdate('Y-m-d H:i:s'), // UTC saat; fail2ban kuralında da logtimezone = UTC
        $olay,
        $ip,
        $sebep,
        $temiz
    );

    if (@file_put_contents(LOG_DOSYASI, $satir, FILE_APPEND | LOCK_EX) === false) {
        error_log('yusufasty giris: log dosyasina yazilamadi: ' . LOG_DOSYASI);
    }
}

/** Log dosyasındaki son başarısız denemeleri, en yenisi başta olacak şekilde döndürür. */
function son_basarisizlar(int $adet): array
{
    if (!is_readable(LOG_DOSYASI)) {
        return [];
    }

    $satirlar = file(LOG_DOSYASI, FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES) ?: [];
    $sonuc = [];

    foreach (array_reverse($satirlar) as $satir) {
        if (preg_match('/^(\S+ \S+) GIRIS_BASARISIZ ip=(\S+) sebep=(\S+) kullanici="([^"]*)"$/', $satir, $m)) {
            $sonuc[] = ['zaman' => $m[1], 'ip' => $m[2], 'sebep' => $m[3], 'kullanici' => $m[4]];
            if (count($sonuc) >= $adet) {
                break;
            }
        }
    }

    return $sonuc;
}

// ---------------------------------------------------------------------
// Oturum (session) ve güvenlik başlıkları
// ---------------------------------------------------------------------
session_name('ya_oturum');
session_set_cookie_params([
    'lifetime' => 0,         // tarayıcı kapanınca oturum biter
    'path' => '/giris/',
    'secure' => true,        // çerez yalnızca HTTPS üzerinden gider
    'httponly' => true,      // JavaScript çereze erişemez
    'samesite' => 'Strict',  // başka sitelerden gelen isteklerle gönderilmez
]);
session_start();

header('X-Frame-Options: DENY');
header('X-Content-Type-Options: nosniff');
header('Referrer-Policy: same-origin');
header("Content-Security-Policy: default-src 'none'; style-src 'unsafe-inline'; img-src 'self'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'");
header('Cache-Control: no-store');

// ---------------------------------------------------------------------
// İsteği işle
// ---------------------------------------------------------------------
$ayar = is_readable(AYAR_DOSYASI) ? require AYAR_DOSYASI : null;
$hata = null;

// Çıkış
if (($_GET['islem'] ?? '') === 'cikis') {
    $_SESSION = [];
    session_destroy();
    header('Location: /giris/', true, 303);
    exit;
}

// Form jetonu (CSRF koruması): her oturuma rastgele bir değer. Form bu değeri gizli alanda geri gönderir.
if (!isset($_SESSION['jeton'])) {
    $_SESSION['jeton'] = bin2hex(random_bytes(32));
}

if ($_SERVER['REQUEST_METHOD'] === 'POST' && !isset($_SESSION['kullanici'])) {
    $kullanici = (string) ($_POST['kullanici'] ?? '');
    $sifre = (string) ($_POST['sifre'] ?? '');
    $jeton = (string) ($_POST['jeton'] ?? '');

    if (!is_array($ayar)) {
        $hata = 'Giriş şu anda kullanılamıyor.';
        error_log('yusufasty giris: ayar dosyasi okunamadi: ' . AYAR_DOSYASI);
    } elseif (!hash_equals($_SESSION['jeton'], $jeton)) {
        // Formu açmadan doğrudan istek gönderen botlar da başarısız deneme sayılır
        log_yaz('GIRIS_BASARISIZ', 'jeton', $kullanici);
        $hata = 'Oturum süresi doldu; lütfen tekrar deneyin.';
    } else {
        // İki kontrol de her seferinde yapılır: cevabın süresinden kullanıcı adının
        // doğru olup olmadığı anlaşılamasın (zamanlama saldırısına karşı)
        $kullaniciDogru = hash_equals((string) $ayar['kullanici'], $kullanici);
        $sifreDogru = password_verify($sifre, (string) $ayar['sifre_hash']);

        if ($kullaniciDogru && $sifreDogru) {
            session_regenerate_id(true); // oturum sabitleme saldırısına karşı yeni oturum kimliği
            $_SESSION['kullanici'] = $kullanici;
            $_SESSION['giris_zamani'] = time();
            log_yaz('GIRIS_BASARILI', 'tamam', $kullanici);
            header('Location: /giris/', true, 303); // sayfa yenilenince form tekrar gönderilmesin
            exit;
        }

        log_yaz('GIRIS_BASARISIZ', 'sifre', $kullanici);
        $hata = 'Kullanıcı adı veya şifre hatalı.';
    }
}

$girisYapti = isset($_SESSION['kullanici']);
?>
<!doctype html>
<html lang="tr">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="robots" content="noindex, nofollow">
  <title><?= $girisYapti ? 'Yönetim paneli' : 'Yönetim girişi' ?> · yusufasty.com.tr</title>
  <link rel="icon" href="/favicon.svg" type="image/svg+xml">
  <style>
    :root {
      color-scheme: dark;
      --bg: #12110f;
      --kart: #1a1815;
      --cizgi: #3f3831;
      --yazi: #ede7df;
      --soluk: #a79f94;
      --vurgu: #e38b4f;
      --vurgu-yazi: #1a0f07;
      --hata: #ef7a6e;
    }
    * { box-sizing: border-box; margin: 0; }
    body {
      min-height: 100svh;
      display: grid;
      place-items: center;
      padding: 24px 16px;
      background: radial-gradient(50rem 30rem at 80% -10%, rgb(227 139 79 / 0.1), transparent 60%), var(--bg);
      color: var(--yazi);
      font: 16px/1.6 system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif;
    }
    .kart {
      width: min(100%, 420px);
      padding: 32px;
      border: 1px solid var(--cizgi);
      border-radius: 14px;
      background: var(--kart);
      box-shadow: 0 30px 60px -30px rgb(0 0 0 / 0.6);
    }
    .kart.genis { width: min(100%, 760px); }
    .ust {
      display: flex;
      align-items: center;
      gap: 10px;
      color: var(--soluk);
      font: 12px/1 ui-monospace, Consolas, monospace;
      letter-spacing: 0.14em;
      text-transform: uppercase;
    }
    .etiket { padding: 3px 6px; border: 1px solid var(--cizgi); border-radius: 4px; color: var(--vurgu); font-weight: 600; }
    h1 { margin-top: 16px; font-size: 1.6rem; line-height: 1.2; }
    h2 { margin-top: 28px; color: var(--soluk); font-size: 1rem; font-weight: 600; }
    form { display: grid; gap: 8px; margin-top: 20px; }
    label { margin-top: 8px; font-size: 0.9rem; font-weight: 600; }
    input {
      width: 100%;
      padding: 0.75rem 0.9rem;
      border: 1px solid var(--cizgi);
      border-radius: 8px;
      background: var(--bg);
      color: var(--yazi);
      font: inherit;
    }
    input:focus-visible { border-color: var(--vurgu); outline: none; box-shadow: 0 0 0 3px rgb(227 139 79 / 0.25); }
    .dugme {
      display: inline-block;
      margin-top: 16px;
      padding: 0.8rem 1.2rem;
      border: 0;
      border-radius: 8px;
      background: var(--vurgu);
      color: var(--vurgu-yazi);
      font: inherit;
      font-weight: 700;
      text-decoration: none;
      cursor: pointer;
    }
    .dugme:hover { background: #f2a46e; }
    .dugme.ikincil { border: 1px solid var(--cizgi); background: transparent; color: var(--yazi); }
    .hata { margin-top: 16px; padding: 0.7rem 0.9rem; border-left: 3px solid var(--hata); border-radius: 4px; background: rgb(239 122 110 / 0.1); }
    .not, .aciklama { margin-top: 16px; color: var(--soluk); font-size: 0.88rem; }
    .geri { margin-top: 24px; font-size: 0.9rem; }
    .geri a { color: var(--soluk); }
    .geri a:hover { color: var(--vurgu); }
    table { width: 100%; margin-top: 10px; border-collapse: collapse; font: 13px/1.4 ui-monospace, Consolas, monospace; }
    th, td { padding: 0.5rem 0.4rem; border-bottom: 1px solid var(--cizgi); text-align: left; word-break: break-all; }
    th { color: var(--soluk); font-weight: 500; }
  </style>
</head>
<body>
<?php if ($girisYapti): ?>
  <main class="kart genis">
    <p class="ust"><span class="etiket">J2</span>Yönetim paneli</p>
    <h1>Hoş geldin, <?= e((string) $_SESSION['kullanici']) ?></h1>
    <p class="aciklama">Giriş zamanı: <?= e(gmdate('Y-m-d H:i:s', (int) $_SESSION['giris_zamani'])) ?> (UTC)</p>

    <h2>Son başarısız giriş denemeleri</h2>
    <?php $liste = son_basarisizlar(10); ?>
    <?php if ($liste === []): ?>
      <p class="aciklama">Henüz kayıt yok.</p>
    <?php else: ?>
      <table>
        <thead><tr><th>Zaman (UTC)</th><th>IP adresi</th><th>Sebep</th><th>Kullanıcı adı</th></tr></thead>
        <tbody>
        <?php foreach ($liste as $k): ?>
          <tr><td><?= e($k['zaman']) ?></td><td><?= e($k['ip']) ?></td><td><?= e($k['sebep']) ?></td><td><?= e($k['kullanici']) ?></td></tr>
        <?php endforeach; ?>
        </tbody>
      </table>
    <?php endif; ?>

    <a class="dugme ikincil" href="/giris/?islem=cikis">Çıkış yap</a>
    <p class="geri"><a href="/">← Siteye dön</a></p>
  </main>
<?php else: ?>
  <main class="kart">
    <p class="ust"><span class="etiket">J2</span>yusufasty.com.tr</p>
    <h1>Yönetim girişi</h1>

    <?php if ($hata !== null): ?>
      <p class="hata" role="alert"><?= e($hata) ?></p>
    <?php endif; ?>

    <form method="post" action="/giris/">
      <input type="hidden" name="jeton" value="<?= e((string) $_SESSION['jeton']) ?>">

      <label for="kullanici">Kullanıcı adı</label>
      <input id="kullanici" name="kullanici" type="text" autocomplete="username" required maxlength="40" autofocus>

      <label for="sifre">Şifre</label>
      <input id="sifre" name="sifre" type="password" autocomplete="current-password" required maxlength="200">

      <button class="dugme" type="submit">Giriş yap</button>
    </form>

    <p class="not">Güvenlik: 10 dakika içinde <?= DENEME_SINIRI ?> hatalı denemede IP adresin 1 saat engellenir.</p>
    <p class="geri"><a href="/">← Siteye dön</a></p>
  </main>
<?php endif; ?>
</body>
</html>
