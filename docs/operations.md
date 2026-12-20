# Operasional akun

Jalankan menu dengan:

```bash
sudo vpn-manager
```

Menu menyediakan pembuatan SSH, VMess, VLESS, Trojan, daftar akun, penghapusan, perpanjangan, perubahan batas koneksi Xray, expiry cleanup, backup terenkripsi, dan restore.

## Masa aktif

- Masa aktif dimasukkan dalam hari.
- Waktu expiry disimpan dalam UTC.
- Perpanjangan dihitung dari waktu perpanjangan dilakukan.
- Cron menjalankan expiry cleanup setiap jam.
- Penghapusan akun Xray menghapus credential dari konfigurasi dan me-restart Xray.
- Penghapusan akun SSH menghapus akun Linux terkait.

## Backup dan restore

Backup dibuat di `/opt/vpn-manager/backup/` dan dienkripsi menggunakan passphrase yang dimasukkan interaktif. Salin backup terenkripsi ke penyimpanan aman di luar VPS. Jangan simpan passphrase bersama file backup.

Restore memerlukan path file backup dan passphrase yang benar. Uji restore pada server staging sebelum mengandalkannya untuk pemulihan produksi. Akun Linux SSH tidak otomatis direkonstruksi pada VPS baru dari database karena database tidak menyimpan password akun.
\n## Batas koneksi Xray\n\nSaat membuat akun VMess, VLESS, atau Trojan, masukkan batas koneksi bersamaan (1–4096, mengikuti batas global HAProxy). Pilihan menu 11 mengubah batas akun Xray yang sudah ada. Nilai diterapkan melalui HAProxy TCP backend khusus akun. Koneksi tambahan dapat menunggu di antrean sampai timeout queue 5 detik; uji perilaku aplikasi klien sebelum produksi.\n