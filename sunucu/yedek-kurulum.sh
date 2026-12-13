#!/usr/bin/env bash
# =====================================================================
# Günlük şifreli yedek kurulumu (sunucuda bir kez çalıştırılır)
#
# Kullanım (Termius'ta):
#   sudo bash ~/portfolio/sunucu/yedek-kurulum.sh
#
# Yedek parolasını sonradan değiştirmek için:
#   sudo bash ~/portfolio/sunucu/yedek-kurulum.sh --parola
#   (Önceki yedekler eski parolayla açılır; eski parolayı da sakla.)
#
# Ne yapar?
#   1) gpg (şifreleme) ve rclone (Drive'a yükleme) programlarını kurar
#   2) Yedek parolasını sorar, yalnızca root'un okuyabildiği /root/.yedek-parola dosyasına yazar
#   3) yedek-al.sh betiğini /usr/local/sbin klasörüne kopyalar
#
# Google Drive bağlantısı (rclone config) ve crontab satırı elle yapılır.
# yedek-al.sh değişirse: git pull → bu betiği yeniden çalıştır (parola korunur).
# =====================================================================

# Bir komut hata verirse ya da tanımsız değişken kullanılırsa betik hemen durur
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "✗ Bu betik sudo ile çalıştırılmalı:  sudo bash $0" >&2
  exit 1
fi

DEPO="$(cd "$(dirname "$0")/.." && pwd)"
DOSYA=/root/.yedek-parola

echo "▶ 1/3  Paketler kuruluyor (gpg, rclone)…"
apt-get update -q
DEBIAN_FRONTEND=noninteractive apt-get install -y -q gnupg rclone

echo "▶ 2/3  Yedek parolası…"
if [ -s "$DOSYA" ] && [ "${1:-}" != "--parola" ]; then
  echo "       Mevcut parola korunuyor (değiştirmek için --parola ile çalıştır)."
else
  echo "       Önce parolanı sunucunun DIŞINDA güvenli bir yere kaydet (ör. şifre yöneticisi)."
  echo "       Kaybolursa yedekleri kimse açamaz."
  IFS= read -rsp "       Parola (ekranda görünmez, en az 16 karakter): " PAROLA; echo
  IFS= read -rsp "       Parola (tekrar): " PAROLA2; echo
  if [ "$PAROLA" != "$PAROLA2" ]; then
    echo "✗ Parolalar aynı değil." >&2
    exit 1
  fi
  if [ "${#PAROLA}" -lt 16 ]; then
    echo "✗ Parola en az 16 karakter olmalı." >&2
    exit 1
  fi
  # ç, ğ, ı gibi harfler her programda aynı baytlarla kaydedilmez; yedeği başka bir
  # bilgisayarda açarken "parola yanlış" hatası almamak için yalnızca ASCII kabul ediyoruz
  if LC_ALL=C grep -q '[^ -~]' <<< "$PAROLA"; then
    echo "✗ Parolada Türkçe harf (ç ğ ı ö ş ü) kullanma; harf, rakam, boşluk ve işaretler serbest." >&2
    exit 1
  fi
  # umask 077: dosya daha oluştuğu anda yalnızca root'a açık olur (600)
  ( umask 077; printf '%s\n' "$PAROLA" > "$DOSYA" )
  chmod 600 "$DOSYA"
  unset PAROLA PAROLA2
  echo "       ✓ Kaydedildi: $DOSYA (yalnızca root okuyabilir)"
fi

echo "▶ 3/3  Yedekleme betiği kopyalanıyor…"
# root'un her gece çalıştıracağı dosya, ubuntu kullanıcısının değiştirebildiği ~/portfolio
# klasöründen değil, yalnızca root'un yazabildiği bir yerden çalışmalı
install -o root -g root -m 750 "$DEPO/sunucu/yedek-al.sh" /usr/local/sbin/yedek-al.sh
echo "       ✓ /usr/local/sbin/yedek-al.sh"

echo
echo "✓ Kurulum tamamlandı."
echo "  Sıradaki adım, Drive'a yüklemeden bir deneme yedeği almak:  sudo yedek-al.sh --yerel"
