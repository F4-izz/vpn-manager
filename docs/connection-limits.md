# Batas koneksi per akun Xray

## Tujuan

Menyediakan batas koneksi WebSocket aktif yang dapat diatur secara terpisah untuk setiap akun VMess, VLESS, dan Trojan. Nilai satu akun tidak boleh memengaruhi akun lain.

## Rancangan

Alur trafik:

```text
Client
  | HTTPS / WebSocket :443
  v
Caddy (TLS termination, route berdasarkan token path)
  | HTTP / WebSocket ke listener lokal khusus akun
  v
HAProxy (mode TCP, maxconn per listener)
  | TCP stream
  v
Xray inbound khusus akun (loopback)
```

Pemisahan listener per akun dipilih agar batas HAProxy diterapkan pada koneksi TCP yang bertahan selama sesi WebSocket, bukan hanya menghitung permintaan HTTP biasa.

Setiap akun Xray akan memiliki:
- token jalur WebSocket acak yang tidak mengandung username atau credential;
- inbound Xray sendiri pada port loopback yang dialokasikan oleh pengelola akun;
- listener HAProxy TCP lokal khusus akun, dengan server Xray dan `maxconn` sesuai batas akun;
- route Caddy yang hanya meneruskan token path akun tersebut ke listener HAProxy;
- nilai `connection_limit` berupa bilangan bulat positif di database akun.

Caddy menangani TLS dan WebSocket upgrade. HAProxy pada listener akun bekerja dalam `mode tcp`, meneruskan stream tanpa mengubah HTTP/WebSocket. `server maxconn` membatasi koneksi simultan ke inbound Xray akun itu. Koneksi tambahan dapat menunggu dalam antrean; `timeout queue` menentukan batas tunggu, setelah itu koneksi gagal. Ini bukan jumlah perangkat fisik: satu perangkat dapat membuka beberapa koneksi.

## Pengelolaan

- Batas ditentukan ketika akun dibuat dan dapat diubah kemudian melalui menu administrator.
- Mengubah batas satu akun hanya membangun ulang konfigurasi terkait; tidak mengubah batas akun lain.
- Penghapusan akun harus menghapus route Caddy, listener/backend HAProxy, dan inbound Xray terkait.
- Perubahan konfigurasi harus divalidasi dengan `xray run -test`, `haproxy -c`, dan `caddy validate` sebelum layanan dimuat ulang.
- Gunakan file konfigurasi sementara dengan permission ketat. Pasang konfigurasi baru secara atomik setelah validasi; simpan salinan konfigurasi lama untuk rollback.
- Kredensial dan token jalur tidak boleh dicatat ke log atau dimasukkan ke repository.
- Alokasi port harus memeriksa konflik dan dibatasi pada loopback; jangan membuka listener HAProxy atau inbound Xray ke jaringan publik.

## Migrasi dan kompatibilitas

Akun yang sudah ada pada konfigurasi inbound bersama memerlukan migrasi terencana: cocokkan credential dengan record database, alokasikan token, port listener HAProxy, dan port inbound Xray, lalu buat konfigurasi khusus akun. Jangan menghapus inbound lama sebelum konfigurasi baru lolos validasi dan layanan berjalan.

Tautan konfigurasi pelanggan akan berubah karena jalur WebSocket menjadi unik per akun. Link lama tidak boleh dianggap tetap berfungsi setelah migrasi. Migrasi harus menyediakan backup dan rollback.

## Batasan dan pengujian wajib

- Ini membatasi koneksi TCP WebSocket aktif per akun pada proxy, bukan jumlah perangkat fisik atau jumlah sesi login unik.
- Koneksi tambahan dapat menunggu dalam antrean hingga timeout; perilaku klien terhadap kegagalan koneksi perlu diuji.
- Reload HAProxy, Caddy, dan Xray serta dampaknya terhadap sesi aktif harus diuji.
- Batas sesi SSH adalah fitur terpisah dan tidak tercakup dalam rancangan ini.
- Uji integrasi harus membuktikan bahwa N koneksi WebSocket akun A berhasil, koneksi N+1 akun A tertahan/gagal sesuai kebijakan, sementara akun B tetap dapat terhubung sesuai batasnya.
- Uji juga koneksi putus, reconnect, perubahan limit ketika ada sesi aktif, restart layanan, expiry, delete, backup/restore, dan migrasi akun lama.
- Fitur belum boleh diiklankan atau digunakan untuk pelanggan sebelum seluruh pengujian di atas berhasil pada VPS staging.

## Status

Implementasi awal tersedia pada branch pengembangan. Pemeriksaan sintaks Bash, uji renderer offline, validasi backup, dan pemeriksaan bootstrap pada GitHub Actions telah lulus untuk commit terbaru. Pengujian integrasi runtime pada VPS Debian 12 staging belum dilakukan. Fitur belum siap produksi.
