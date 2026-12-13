# yusufasty.com.tr

Gömülü sistemler ve yazılım geliştirme odaklı kişisel portfolyo sitesi.
[Astro](https://astro.build) ile geliştirilmiş, tamamen statik bir site: derleme çıktısı
(`dist/`) saf HTML, CSS ve az miktarda JavaScript'ten oluşur; sitenin çalışması için
sunucuda Node.js gerekmez (yalnızca derleme sırasında kullanılır).

## Komutlar

Hepsi proje klasöründe (`C:\dev\portfolio`) çalıştırılır:

| Komut             | Ne yapar                                                  |
| :---------------- | :-------------------------------------------------------- |
| `npm install`     | Bağımlılıkları kurar (`node_modules/`)                    |
| `npm run dev`     | Geliştirme sunucusunu başlatır → http://localhost:4321    |
| `npm run build`   | Yayına hazır siteyi `dist/` klasörüne üretir              |
| `npm run preview` | `dist/` çıktısını yerelde, yayındaki haliyle önizler      |

## Klasör yapısı

```text
src/
├── data/                → sitedeki bütün içerik (metinler buradan değişir)
│   ├── profile.ts       → kişisel bilgiler, bağlantılar, Hakkımda metni, menü
│   ├── skills.ts        → yetenekler (çipin bacakları)
│   ├── projects.ts      → proje kartları
│   ├── experience.ts    → deneyim zaman çizelgesi
│   └── can.ts           → hero'daki CAN-Bus monitörünün sinyalleri
├── styles/
│   ├── tokens.css       → iki tema (Bakır & Grafit / Datasheet), font ve boşluk değişkenleri
│   └── global.css       → sıfırlama, temel tipografi, butonlar, animasyonlar
├── layouts/
│   └── BaseLayout.astro → <head>, meta etiketleri, menü ve footer iskeleti
├── components/          → sayfa bölümleri (Hero, About, Skills, Projects, Experience, Contact …)
├── utils/text.ts        → küçük metin yardımcıları
└── pages/index.astro    → ana sayfa: bölümleri sırayla dizer
public/                  → olduğu gibi kopyalanan dosyalar (favicon, robots.txt, sitemap.xml)
scripts/deploy.sh        → sunucuda güncelleme betiği
```

## Giriş sayfası ve fail2ban (ders ödevi)

`/giris/` adresinde PHP ile yazılmış bir yönetim girişi var ([public/giris/index.php](public/giris/index.php)).
Her hatalı deneme, IP adresiyle birlikte `/var/log/yusufasty/giris.log` dosyasına yazılır.
fail2ban bu dosyayı izler: **10 dakika içinde 5 hatalı deneme** yapan IP, **1 saat** boyunca
80/443 portlarından engellenir; tekrar edenlerin süresi katlanarak artar (en fazla 1 hafta).

| Dosya | Görevi |
| :---- | :----- |
| `sunucu/fail2ban/filter.d/yusufasty-giris.conf` | Log satırından IP'yi yakalayan filtre |
| `sunucu/fail2ban/jail.d/yusufasty-giris.local` | Kural: deneme sınırı, süre, engellenecek portlar |
| `sunucu/logrotate/yusufasty` | Log dosyasının haftalık döndürülmesi |
| `sunucu/giris-kurulum.sh` | Sunucuda hepsini kuran betik (bir kez) |

Kurulum (sunucuda): `sudo bash ~/portfolio/sunucu/giris-kurulum.sh`.
Yönetici şifresinin özeti GitHub'da değil, sunucuda `/etc/yusufasty/giris.php` dosyasında tutulur.

Faydalı komutlar:

```bash
sudo fail2ban-client status yusufasty-giris              # engellenen IP'ler
sudo fail2ban-client set yusufasty-giris unbanip 1.2.3.4  # engeli kaldır
sudo tail -f /var/log/yusufasty/giris.log                 # denemeleri canlı izle
```

## Günlük yedek (ders ödevi)

Sunucu her sabah **05:00**'te kendi yedeğini alır, şifreler ve yalnızca şifreli dosyayı
Google Drive'a yükler. Akış: `crontab` (zamanla) → `tar` (topla) → `gpg` (AES-256 ile şifrele)
→ `rclone` (Drive'a yükle).

- **Yedeklenenler:** `/var/www` (site), `/etc` (sunucu ayarları) ve varsa MySQL veritabanları
- **Saklama süresi:** sunucuda 7 gün (`/var/backups/yusufasty`), Drive'da 30 gün (`sunucu-yedek`)
- **Parola:** sunucuda yalnızca root'un okuyabildiği `/root/.yedek-parola` dosyasındadır; GitHub'da
  ve yedeğin içinde yoktur. Kaybolursa yedekler açılamaz, bu yüzden sunucunun dışında da saklanır.

| Dosya | Görevi |
| :---- | :----- |
| `sunucu/yedek-kurulum.sh` | gpg ve rclone'u kurar, parolayı sorar, betiği yerine kopyalar (bir kez) |
| `sunucu/yedek-al.sh` | Yedeği alır, şifreler, doğrular, yükler ve eskileri siler (her gün) |

Kurulum (sunucuda):

1. `sudo bash ~/portfolio/sunucu/yedek-kurulum.sh`
2. `sudo rclone config` ile `gdrive` adında bir Google Drive bağlantısı
3. `sudo crontab -e` ile şu satır (sunucunun saat dilimi `Europe/Istanbul` olmalı):

```text
0 5 * * * /usr/local/sbin/yedek-al.sh >> /var/log/yedek.log 2>&1
```

Faydalı komutlar:

```bash
sudo yedek-al.sh                      # şimdi yedek al
sudo tail -n 20 /var/log/yedek.log    # son yedeklerin sonucu
sudo rclone lsl gdrive:sunucu-yedek   # Drive'daki yedekler
```

Geri yükleme (`YEDEK` yerine dosyanın adı yazılır, parola sorulur):

```bash
sudo rclone copy gdrive:sunucu-yedek/YEDEK /root/geri
sudo sh -c 'cd /root/geri && gpg --pinentry-mode loopback --decrypt YEDEK | tar -xzf -'
```

Dosyalar önce `/root/geri` klasörüne açılır, gerekenler oradan yerine kopyalanır. Sunucu tamamen
kaybolursa yedek Drive'ın web sayfasından indirilir ve gpg kurulu herhangi bir bilgisayarda açılır.

## Yayına alma

Akış: **bilgisayar → GitHub (derleme) → sunucu**.

1. Bilgisayarda değişikliği GitHub'a gönder:
   `git add -A` → `git commit -m "açıklama"` → `git push`
2. GitHub Actions ([yayin.yml](.github/workflows/yayin.yml)) siteyi derler ve hazır
   dosyaları `yayin` dalına koyar (1–2 dakika; deponun **Actions** sekmesinden izlenir).
3. Sunucuda (Termius) tek komut:
   `bash ~/portfolio/scripts/deploy.sh`

Betik `yayin` dalındaki hazır siteyi indirir ve Apache'nin yayın klasörüne
(`/var/www/yusufasty.com.tr/html`) kopyalar. Site sunucuda derlenmez: sunucunun sanal
işlemcisi, derleme araçlarının kullandığı bazı işlemci komutlarını desteklemiyor
("Illegal instruction" hatası). Bu yüzden sunucuda Node.js'e gerek yoktur.
