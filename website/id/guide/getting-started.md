# Mulai Cepat

Panduan ini membawa Anda membuat dan menjalankan aplikasi Zilt pertama dari kode sumber. Proyek Zilt dibuat dalam **mode mandiri (vendored)**: alat pembuat menyalin kode sumber inti (`src/zilt`, `src/tools`) langsung ke folder proyek baru Anda. Aplikasi Anda pun dapat dibangun secara mandiri tanpa mengunduh kerangka lewat pengelola paket Zig.

## 1. Prasyarat

| Ketergantungan | Versi | Catatan |
|---|---|---|
| Zig | **0.17.1** | Harus sesuai `minimum_zig_version` di `build.zig.zon` (Zig 0.x tidak kompatibel antar versi minor) |
| Windows | Windows 10/11 + WebView2 Runtime | NSIS membutuhkan `makensis` |
| macOS | Xcode Command Line Tools | Menyediakan SDK macOS dan `codesign` (penandatanganan ad-hoc lokal gratis) |
| Linux | Paket pengembangan GTK4 + WebKitGTK 6.0 (bawaan) | Di Ubuntu/Debian: `libgtk-4-dev`, `libwebkitgtk-6.0-dev`, `pkg-config`. GTK3 legacy juga didukung |
| Frontend (opsional) | Node.js 20+ | Template `vanilla` tidak memerlukan build Node |

## 2. Clone dan Periksa Lingkungan

::: warning Status distribusi saat ini (penjelasan jujur)
Paket npm `create-zilt-app` untuk `npm create zilt-app` **belum diterbitkan di npm registry** dan akan gagal dijalankan. Gunakan cara dari kode sumber di bawah ini (CLI biner mandiri dan rilis npm direncanakan berikutnya).
:::

```sh
git clone https://github.com/WindChenhy/zilt.git
cd zilt
zig build            # Membangun kerangka dan CLI zilt ke zig-out/bin/
zig build doctor     # Memeriksa lingkungan Zig, WebView, GTK, dan alat pengemasan
```

## 3. Membuat Proyek Baru

Pembuat proyek membaca `src/` dan `templates/` dari akar repositori `zilt`, jadi **jalankan perintah di dalam direktori hasil clone `zilt`**.

### Opsi A: `zilt new` (semua OS, termasuk macOS — disarankan)

```sh
# macOS / Linux
./zig-out/bin/zilt new ../my-app -t vanilla

# Windows (PowerShell atau CMD)
.\zig-out\bin\zilt.exe new ..\my-app -t vanilla
```

Opsi utama: `-t` (nama template), `-n` (nama proyek), `--list` (daftar semua template).

### Opsi B: `zig build init` (khusus host Windows / Linux)

Di host macOS langkah `zig build init` tidak tersedia; gunakan opsi A.

```sh
ZILT_INIT_TEMPLATE=vanilla ZILT_INIT_NAME=my-app zig build init
```

Tersedia 12 template: `vanilla`, `vue`, `react`, `svelte`, `solid`, `preact`, `htmx`, `angular` beserta varian TypeScript `vue-ts`, `react-ts`, `svelte-ts`, `preact-ts`.

## 4. Menjalankan dan Mengembangkan

```sh
cd ../my-app
zig build dev         # Mode pengembangan (HMR / reverse proxy)
zig build run         # Menjalankan dengan aset tertanam
zig build gen         # Menghasilkan binding TypeScript dan manifes capability
zig build test        # Menjalankan tes
zig build pack        # Mengemas untuk platform saat ini
```

## 5. Langkah Berikutnya

- Panduan lanjutan (saat ini dalam bahasa Inggris): [Perintah dan IPC](/id/guide/commands-ipc) (bahasa Inggris), [Keamanan dan ACL](/id/guide/security-acl) (bahasa Inggris), [Pengemasan dan pembaruan](/id/guide/packaging-updates) (bahasa Inggris).
- Dalam bahasa Indonesia: [Matriks platform](/id/guide/platform-matrix) dan [Komunitas](/id/community/).
- Butuh bantuan? Sertakan keluaran `zilt doctor` di [Discussions Q&A](https://github.com/WindChenhy/zilt/discussions/categories/q-a).
