# Batas koneksi per akun Xray

## Tujuan

Menyediakan batas koneksi WebSocket aktif yang dapat diatur secara terpisah untuk setiap akun VMess, VLESS, dan Trojan. Nilai satu akun tidak boleh memengaruhi akun lain.

## Rancangan

Alur trafik:

```text
Client
  |
  | HTTPS / WebSocket :443
  v
Caddy
  |
  | HTTP / WebSocket localhost
  v
HAProxy
  |
  | backend khusus akun, maxconn = batas akun
  v
Xray inbound khusus akun (loopback)
```

Setiap akun Xray akan memiliki:
- token jalur WebSocket acak yang tidak mengandung username atau credential;
- inbound Xray sendiri pada port loopback yang dialokasikan oleh pengelola akun;
- backend HAProxy sendiri yang meneruskan hanya ke inbound tersebut;
- nilai `connection_limit` berupa bilangan bulat positif di database akun.

HAProxy menggunakan `server maxconn` pada backend khusus akun. Koneksi WebSocket yang sudah di-upgrade harus tetap menempati slot backend selama tunnel masih hidup. Koneksi tambahan akan diantrekan; setelah `timeout queue` habis, HAProxy mengembalikan HTTP 503. Perilaku ini wajib diuji dengan koneksi WebSocket nyata pada versi HAProxy Debian 12 sebelum fitur dinyatakan siap produksi.

## Pengelolaan

- Batas ditentukan ketika akun dibuat dan dapat diubah kemudian melalui menu administrator.
- Mengubah batas satu akun hanya membangun ulang konfigurasi proxy; tidak mengubah batas akun lain.
- Penghapusan akun harus menghapus route HAProxy dan inbound Xray terkait.
- Perubahan konfigurasi harus divalidasi dengan `xray run -test` dan `haproxy -c` sebelum layanan dimuat ulang.
- File konfigurasi sementara dibuat dengan permission ketat, lalu dipasang secara atomik setelah validasi.
- Kredensial dan token jalur tidak boleh dicatat ke log atau dimasukkan ke repository.

## Migrasi dan kompatibilitas

Akun yang sudah ada pada konfigurasi inbound bersama memerlukan migrasi terencana: cocokkan credential dengan record database, alokasikan token dan port internal, lalu buat inbound khusus. Jangan menghapus inbound lama sebelum konfigurasi baru lolos validasi dan layanan berjalan.

Tautan konfigurasi pelanggan akan berubah karena jalur WebSocket menjadi unik per akun. Link lama tidak boleh dianggap tetap berfungsi setelah migrasi.

## Batasan yang diketahui

- Ini membatasi koneksi backend aktif per akun Xray, bukan jumlah perangkat fisik. Satu perangkat dapat membuka lebih dari satu koneksi.
- Koneksi tambahan menunggu dalam antrean hingga timeout lalu menerima 503; bukan selalu ditolak seketika.
- Reload HAProxy dan Xray serta dampaknya terhadap sesi aktif harus diuji.
- Batas sesi SSH adalah fitur terpisah dan tidak tercakup dalam rancangan ini.
- Fitur belum boleh diiklankan atau digunakan untuk pelanggan sebelum uji integrasi WebSocket, uji batas (N dan N+1), uji putus-sambung, dan uji migrasi berhasil.

## Status

Rancangan arsitektur. Implementasi dan pengujian integrasi belum selesai.
