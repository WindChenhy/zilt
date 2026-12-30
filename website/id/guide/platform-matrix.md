# Matriks Kemampuan Platform dan Batasan yang Diketahui

Zilt memelihara satu sumber kebenaran kemampuan yang dapat dibaca mesin (`src/zilt/platform/interface.zig`) dengan aturan CI ketat: **yang sudah diimplementasikan wajib didaftarkan, dan yang belum diimplementasikan dilarang diklaim.** Angka di bawah ini diperiksa kesesuaiannya dengan kode oleh `zig build check-docs`.

Pada v1.0.1 terdapat **77 kemampuan unik** yang didefinisikan, dengan jumlah yang terimplementasi per platform sebagai berikut:

| Platform | Terimplementasi | Mesin WebView / basis native |
|---|---|---|
| Windows | **63** | WebView2 (binding COM tulisan tangan) + Win32 |
| Linux | **55** | GTK4 (bawaan) / GTK3 legacy + WebKitGTK |
| macOS | **51** | WKWebView + Cocoa / AppKit |
| iOS | **30** | WKWebView + UIKit (termasuk `data_partition` dan `incognito` khas iOS) |
| Android | **28** | Android System WebView + jembatan native |

> Angka yang lebih rendah di ponsel disebabkan ketiadaan konsep desktop seperti baki sistem atau jendela terapung bebas di OS seluler. Tabel lengkap 77 item dapat dilihat di [ZILT.md §2](https://github.com/WindChenhy/zilt/blob/main/docs/ZILT.md).

## Keunggulan Desktop

- **Multi-jendela**: membuat/menutup, jendela induk-anak, tanpa bingkai, selalu di atas, layar penuh, `window mask` (di macOS memakai masker alfa layer dengan area klik persegi panjang) dan penyimpanan posisi jendela.
- **Sub-WebView (`webviews.*`)**: beberapa WebView independen di satu jendela. Di macOS, `tray_attach_window` membuka jendela terlampir saat ikon bilah menu diklik.
- **Baki sistem dan menu**: baki dalam mode menu atau mode attach, menu konteks dinamis.
- **Integrasi sistem**: dialog file/folder, seret dan letakkan, papan klip, tombol pintas global, mulai otomatis, notifikasi, asosiasi file (ketiga OS desktop), dan pemantauan file (`fs_watch`).

## Batasan yang Diketahui (daftar jujur · v1.0.1)

| Butir | Status |
|---|---|
| Proxy per jendela di macOS (`per_window_proxy`) | **Tidak didukung.** `proxyConfigurations` milik WebKit hanya disediakan lewat Swift overlay tanpa kelas Objective-C yang dapat dibuat instance-nya. Terdaftar di `must_not_have`. |
| Isolasi penyimpanan / mode penyamaran per jendela di Android | Tidak disediakan API Android WebView |
| CDP (Chrome DevTools Protocol) | Lengkap hanya di Windows (WebView2). Untuk sub-WebView di macOS/Linux menghasilkan `NotSupported` |
| Input virtual `input.*` | Diimplementasikan di Windows saja |
| IPC biner non-zero-copy | Di macOS/Linux bingkai biner dikirim sebagai potongan teks base64 (bukan zero-copy) |
| Pembaruan delta bundel `.app` | Tanda tangan seluruh bundel mengharuskan staging penuh di macOS (biner tunggal mendukung delta) |
| Pengujian di perangkat fisik seluler | Pemeriksaan kompilasi serta CI simulator/emulator sudah ada, tetapi **verifikasi pada perangkat nyata ditunda** (belum ada perangkat uji) |
| Audit keamanan eksternal dan tanda tangan paket | Audit pihak ketiga independen belum dipesan; file Release resmi tidak ditandatangani sertifikat maupun dinotariskan |

Perbandingan mendalam berbasis sumber dengan Tauri 2 dan Wails 3 tersedia di [COMPARISON_TAURI2_WAILS3.md](https://github.com/WindChenhy/zilt/blob/main/docs/COMPARISON_TAURI2_WAILS3.md).
