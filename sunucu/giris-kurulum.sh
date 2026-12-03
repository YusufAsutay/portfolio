#!/usr/bin/env bash
# =====================================================================
# Giriş sayfası + fail2ban kurulumu (sunucuda bir kez çalıştırılır)
#
# Kullanım (Termius'ta):
#   sudo bash ~/portfolio/sunucu/giris-kurulum.sh
#
# Yönetici şifresini sonradan değiştirmek için:
#   sudo bash ~/portfolio/sunucu/giris-kurulum.sh --sifre
#
# Ne yapar?
#   1) PHP'yi, Apache'nin PHP modülünü ve fail2ban'ı kurar
#   2) Giriş denemelerinin yazılacağı log dosyasını hazırlar
#   3) Yönetici kullanıcı adını ve şifresini sorar; şifrenin kendisini değil,
#      yalnızca özetini (bcrypt hash) /etc/yusufasty/giris.php dosyasına yazar
#   4) fail2ban filtresini ve kuralını yerine kopyalar
#   5) Filtreyi örnek bir log satırıyla test eder
#   6) Apache'yi ve fail2ban'ı yeniden başlatır, kuralın durumunu gösterir
# =====================================================================

# Bir komut hata verirse ya da tanımsız değişken kullanılırsa betik hemen durur
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "✗ Bu betik sudo ile çalıştırılmalı:  sudo bash $0" >&2
  exit 1
fi

DEPO="$(cd "$(dirname "$0")/.." && pwd)"
AYAR=/etc/yusufasty/giris.php
LOG_KLASORU=/var/log/yusufasty
LOG="$LOG_KLASORU/giris.log"
FILTRE=/etc/fail2ban/filter.d/yusufasty-giris.conf

echo "▶ 1/6  Paketler kuruluyor (PHP, Apache PHP modülü, fail2ban)…"
apt-get update -q
DEBIAN_FRONTEND=noninteractive apt-get install -y -q php libapache2-mod-php fail2ban

echo "▶ 2/6  Log dosyası hazırlanıyor: $LOG"
# Klasör ve dosya Apache'nin kullanıcısına (www-data) ait: PHP yazabilsin, başkaları okuyamasın
install -d -o www-data -g adm -m 750 "$LOG_KLASORU"
[ -f "$LOG" ] || install -o www-data -g adm -m 640 /dev/null "$LOG"
install -m 644 "$DEPO/sunucu/logrotate/yusufasty" /etc/logrotate.d/yusufasty

echo "▶ 3/6  Yönetici hesabı…"
if [ -f "$AYAR" ] && [ "${1:-}" != "--sifre" ]; then
  echo "       Mevcut hesap korunuyor (değiştirmek için --sifre ile çalıştır)."
else
  IFS= read -rp "       Kullanıcı adı (harf, rakam, . _ -): " KULLANICI
  if ! [[ "$KULLANICI" =~ ^[A-Za-z0-9._-]{3,40}$ ]]; then
    echo "✗ Kullanıcı adı 3–40 karakter olmalı; yalnızca harf, rakam, nokta, alt çizgi ve tire." >&2
    exit 1
  fi
  IFS= read -rsp "       Şifre (ekranda görünmez, en az 10 karakter): " SIFRE; echo
  IFS= read -rsp "       Şifre (tekrar): " SIFRE2; echo
  if [ "$SIFRE" != "$SIFRE2" ]; then
    echo "✗ Şifreler aynı değil." >&2
    exit 1
  fi
  if [ "${#SIFRE}" -lt 10 ]; then
    echo "✗ Şifre en az 10 karakter olmalı." >&2
    exit 1
  fi

  # Şifrenin kendisi hiçbir yere yazılmaz: PHP'nin password_hash fonksiyonu bcrypt özetini üretir.
  # Şifre komut satırına değil standart girdiye (stdin) verilir; böylece işlem listesinde görünmez.
  HASH="$(printf '%s' "$SIFRE" | php -r 'echo password_hash(stream_get_contents(STDIN), PASSWORD_DEFAULT);')"
  unset SIFRE SIFRE2

  # /etc/yusufasty: root'a ait, yalnızca www-data grubu okuyabilir (web klasörünün DIŞINDA)
  install -d -o root -g www-data -m 750 /etc/yusufasty
  GECICI="$(mktemp)"
  printf "<?php\n// sunucu/giris-kurulum.sh tarafından oluşturuldu. Bu dosyayı GitHub'a koyma!\nreturn [\n    'kullanici' => '%s',\n    'sifre_hash' => '%s',\n];\n" "$KULLANICI" "$HASH" > "$GECICI"
  install -o root -g www-data -m 640 "$GECICI" "$AYAR"
  rm -f "$GECICI"
  echo "       ✓ Hesap kaydedildi: $AYAR"
fi

echo "▶ 4/6  fail2ban filtresi ve kuralı kopyalanıyor…"
install -m 644 "$DEPO/sunucu/fail2ban/filter.d/yusufasty-giris.conf" "$FILTRE"
install -m 644 "$DEPO/sunucu/fail2ban/jail.d/yusufasty-giris.local" /etc/fail2ban/jail.d/yusufasty-giris.local

echo "▶ 5/6  Filtre örnek bir satırla test ediliyor…"
ORNEK="$(mktemp)"
printf '%s GIRIS_BASARISIZ ip=203.0.113.7 sebep=sifre kullanici="deneme"\n' "$(date -u '+%Y-%m-%d %H:%M:%S')" > "$ORNEK"
if fail2ban-regex "$ORNEK" "$FILTRE" | grep -q 'Failregex: 1 total'; then
  echo "       ✓ Örnek satır yakalandı (IP: 203.0.113.7)"
  rm -f "$ORNEK"
else
  echo "✗ Filtre örnek satırı yakalayamadı. Ayrıntı:" >&2
  fail2ban-regex "$ORNEK" "$FILTRE" >&2 || true
  rm -f "$ORNEK"
  exit 1
fi
php -l "$DEPO/public/giris/index.php" > /dev/null && echo "       ✓ giris/index.php sözdizimi doğru"

echo "▶ 6/6  Apache ve fail2ban yeniden başlatılıyor…"
systemctl restart apache2
systemctl enable --now fail2ban
fail2ban-client reload
sleep 2
echo
fail2ban-client status yusufasty-giris
echo
echo "✓ Kurulum tamamlandı."
echo "  Sıradaki adım, giriş sayfasını yayına almak:  bash ~/portfolio/scripts/deploy.sh"
