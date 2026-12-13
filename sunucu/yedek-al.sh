#!/usr/bin/env bash
# =====================================================================
# Günlük şifreli yedek: topla → şifrele → Google Drive'a yükle
#
# Her sabah 05:00'te root'un crontab'ı çalıştırır:
#   0 5 * * * /usr/local/sbin/yedek-al.sh >> /var/log/yedek.log 2>&1
#
# Elle çalıştırmak için (Termius'ta):
#   sudo yedek-al.sh            → tam yedek: şifreler ve Drive'a yükler
#   sudo yedek-al.sh --yerel    → yalnızca sunucuda şifreli yedek oluşturur
#
# Ne yapar?
#   1) MySQL'de sana ait veritabanı varsa geçici bir .sql dosyasına döker (iş bitince silinir)
#   2) Siteyi, sunucu ayarlarını ve .sql dosyalarını tek arşivde toplayıp şifreler
#      (arşivin şifresiz hâli diske hiç yazılmaz: tar'ın çıktısı doğrudan gpg'ye akar)
#   3) Şifreli dosyayı parolayla açıp okuyarak sağlam olduğunu doğrular
#   4) Yalnızca şifreli dosyayı Google Drive'a yükler ve iki kopyayı karşılaştırır
#   5) Eski yedekleri siler (sunucuda 7, Drive'da 30 günden eskiler)
#
# Kurulum: sunucu/yedek-kurulum.sh     Yedeği açmak: README → "Günlük yedek"
# =====================================================================

# Bir komut hata verirse, tanımsız değişken kullanılırsa ya da bir boru hattının (|)
# herhangi bir parçası çökerse betik hemen durur; bozuk bir yedek asla yüklenmez
set -euo pipefail

# Betiğin oluşturduğu dosyaları yalnızca root okuyabilsin
umask 077

# cron, Termius'taki oturumdan farklı ve çok yalın bir ortamda çalışır;
# programların yerini ve root'un ev klasörünü bu yüzden burada açıkça yazıyoruz
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export HOME=/root
export LC_ALL=C.UTF-8

# ----- Ayarlar -------------------------------------------------------
KAYNAKLAR=(var/www etc)          # yedeklenecek klasörler (kökten itibaren, başında / olmadan)
YEREL=/var/backups/yusufasty     # şifreli yedeklerin sunucudaki yeri
DRIVE=gdrive:sunucu-yedek        # rclone bağlantısının adı : Drive'daki klasör
PAROLA=/root/.yedek-parola       # şifreleme parolası (yedeğin içine girmez)
DESEN='yedek-*.tar.gz.gpg'       # yalnızca bu ada uyan dosyalar yüklenir ve silinir
YEREL_GUN=7                      # sunucuda kaç gün saklansın
DRIVE_GUN=30                     # Drive'da kaç gün saklansın
# ---------------------------------------------------------------------

# Her satırın başına tarih-saat yazar; crontab bu satırları log dosyasına ekler
yaz()  { printf '%s  %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
hata() { yaz "✗ $*"; exit 1; }

MOD="${1:-tam}"
case "$MOD" in
  tam | --yerel) ;;
  *) hata "Bilinmeyen seçenek: $MOD   (kullanım: sudo yedek-al.sh [--yerel])" ;;
esac

[ "$(id -u)" -eq 0 ] || hata "Bu betik sudo ile çalıştırılmalı: sudo yedek-al.sh"
[ -s "$PAROLA" ]     || hata "Parola dosyası yok: $PAROLA   (önce sunucu/yedek-kurulum.sh çalıştırılmalı)"

# Geçici klasör: betik nasıl biterse bitsin (başarı ya da hata) sonunda silinir.
# Hata olduysa log dosyasında göze çarpan bir satır bırakır.
GECICI="$(mktemp -d)"
bitis() {
  local kod=$?
  rm -rf "$GECICI"
  [ "$kod" -eq 0 ] || yaz "✗ YEDEK TAMAMLANAMADI (hata kodu: $kod)"
}
trap bitis EXIT

# gpg'nin her iki yönde de (şifreleme, açma) kullanacağı ortak seçenekler:
# soru sorma (--batch), parolayı pencereden değil dosyadan al (--pinentry-mode, --passphrase-file)
GPG=(gpg --batch --quiet --pinentry-mode loopback --passphrase-file "$PAROLA")

AD="yedek-$(date '+%Y-%m-%d_%H-%M').tar.gz.gpg"
PARCALAR=(-C / "${KAYNAKLAR[@]}")
yaz "▶ Yedek başladı: $AD"

# 1) Veritabanları -----------------------------------------------------
# Çalışan bir veritabanının dosyaları doğrudan kopyalanamaz (yarım kalmış yazma olabilir);
# mysqldump tutarlı bir anlık görüntüsünü SQL komutları olarak yazar.
if command -v mysqldump > /dev/null; then
  TUMU="$(mysql --batch --skip-column-names -e 'SHOW DATABASES')"
  # MySQL'in kendi iç veritabanlarını ele. (grep hiç satır bulamazsa bu bir hata değildir: || true)
  KENDI="$(grep -vxE 'information_schema|performance_schema|mysql|sys' <<< "$TUMU" || true)"
  if [ -n "$KENDI" ]; then
    mkdir "$GECICI/veritabani"
    while IFS= read -r DB; do
      mysqldump --single-transaction --routines --events --databases "$DB" > "$GECICI/veritabani/$DB.sql"
      yaz "  ✓ Veritabanı eklendi: $DB"
    done <<< "$KENDI"
    PARCALAR+=(-C "$GECICI" veritabani)
  else
    yaz "  – Yedeklenecek veritabanı yok"
  fi
fi

# 2) Arşivle ve şifrele ------------------------------------------------
# tar 1 döndürürse "okurken bir dosya değişti" demektir ve arşiv geçerlidir; 2 gerçek hatadır.
{ tar -czf - "${PARCALAR[@]}" || [ $? -eq 1 ]; } |
  "${GPG[@]}" --symmetric --cipher-algo AES256 --output "$GECICI/$AD"

# 3) Doğrula: dosyayı parolayla aç, arşivi baştan sona oku, içindekileri say
SAYI="$("${GPG[@]}" --decrypt "$GECICI/$AD" | tar -tzf - | wc -l)"
install -d -m 700 "$YEREL"
mv "$GECICI/$AD" "$YEREL/$AD"
yaz "  ✓ Şifrelendi ve açılarak doğrulandı: $SAYI dosya/klasör, $(du -h "$YEREL/$AD" | cut -f1)"

# 4) Drive'a yükle -----------------------------------------------------
if [ "$MOD" = "--yerel" ]; then
  yaz "  – Drive'a yüklenmedi (--yerel)"
else
  # Drive'da eksik olan yedekleri yükler (hazır olanları atlar). Böylece Drive'a
  # ulaşılamayan bir günün yedeği ertesi sabah kendiliğinden tamamlanır.
  rclone copy "$YEREL" "$DRIVE" --include "$DESEN"
  # Sunucudaki ve Drive'daki kopyaların boyutunu ve özetini (MD5) karşılaştır
  rclone check "$YEREL" "$DRIVE" --one-way --include "$DESEN"
  yaz "  ✓ Drive'a yüklendi ve karşılaştırıldı: $DRIVE/$AD"
  # Buraya yalnızca yükleme başarılıysa gelinir; yedek alınamayan günlerde eskiler silinmez
  rclone delete "$DRIVE" --min-age "${DRIVE_GUN}d" --include "$DESEN"
fi

# 5) Sunucudaki eski yedekleri sil -------------------------------------
find "$YEREL" -maxdepth 1 -type f -name "$DESEN" -mmin "+$((YEREL_GUN * 24 * 60))" -delete

yaz "✓ YEDEK TAMAMLANDI"
