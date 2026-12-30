# Komunitas Zilt

Komunitas Zilt sepenuhnya berada di **GitHub**: tanpa akun tambahan, tanpa grup obrolan tertutup, dan setiap pertanyaan maupun jawaban yang bermanfaat tetap terbuka serta bisa ditemukan lewat mesin pencari.

👉 **Ruang komunitas**: [github.com/WindChenhy/zilt/discussions](https://github.com/WindChenhy/zilt/discussions)

Anda dapat menulis dalam **bahasa Indonesia** atau **bahasa Inggris**.

## 1. Tempat Berkirim Pesan

| Kategori | Tautan | Isi yang cocok |
|---|---|---|
| 📣 Announcements | [Pengumuman](https://github.com/WindChenhy/zilt/discussions/categories/announcements) | Catatan rilis, perubahan peta jalan, aturan komunitas (mulai dari [utas sambutan](https://github.com/WindChenhy/zilt/discussions/1)) |
| 🙋 Q&A | [Tanya Jawab](https://github.com/WindChenhy/zilt/discussions/categories/q-a) | Pemasangan lingkungan, penggunaan API, galat. Klik **Mark as answer** setelah terjawab |
| 💡 Ideas | [Ide](https://github.com/WindChenhy/zilt/discussions/categories/ideas) | Gagasan fitur, diskusi desain API, dan RFC terbuka |
| 🎨 Show and tell | [Pamerkan karya](https://github.com/WindChenhy/zilt/discussions/categories/show-and-tell) | Tunjukkan aplikasi buatan Anda dengan Zilt (tangkapan layar dan tautan sangat diterima) |
| 🗳️ Polls | [Jajak pendapat](https://github.com/WindChenhy/zilt/discussions/categories/polls) | Voting prioritas komunitas |
| 💬 General | [Umum](https://github.com/WindChenhy/zilt/discussions/categories/general) | Perkenalan dan obrolan santai |

## 2. Cara Mendapatkan Jawaban Cepat

Saat ini Zilt dirawat oleh satu orang (solo, di waktu luang). Semakin lengkap informasinya, semakin cepat terselesaikan. Mohon sertakan:

1. **Versi Zig** (`zig version`, saat ini `0.17.1`) dan **versi / commit Zilt**.
2. **Sistem operasi host** dan **platform target**.
3. **Keluaran lengkap `zilt doctor`** (atau `zig build doctor` di dalam repositori).
4. **Reproduksi minimal** (paling baik berupa tautan repositori GitHub kecil).
5. **Perilaku yang diharapkan vs kenyataan**, dengan pesan galat utuh tanpa terpotong.

## 3. Issues, Keamanan, dan Kontribusi

- **Bug yang terkonfirmasi**: [Issue baru](https://github.com/WindChenhy/zilt/issues/new/choose) → formulir Bug (label `bug` otomatis).
- **Permintaan fitur**: formulir Feature untuk kebutuhan yang sudah jelas; gagasan yang masih abstrak diskusikan dulu di Ideas.
- **Kerentanan keamanan**: **dilarang dipublikasikan secara terbuka.** Laporkan melalui [Security Advisory privat](https://github.com/WindChenhy/zilt/security/advisories/new).
- **Tugas pemula**: [label `good first issue`](https://github.com/WindChenhy/zilt/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22).
- **Panduan kontribusi**: [CONTRIBUTING.md](https://github.com/WindChenhy/zilt/blob/main/CONTRIBUTING.md) · [ROADMAP.md](https://github.com/WindChenhy/zilt/blob/main/docs/ROADMAP.md).

## 4. Membantu Terjemahan

Situs ini dibangun dengan VitePress dan sumbernya ada di folder `website/`. Klik **Edit this page on GitHub** di bagian bawah halaman untuk memperbaiki terjemahan. Untuk menambah halaman lanjutan yang diterjemahkan, buat file `website/id/guide/<slug>.md`, lalu ganti entri sidebar bertanda `(English)` yang sesuai di `website/.vitepress/config.mts` dengan tautan lokal. Setelah digabung ke `main`, situs otomatis tayang dalam sekitar 30 detik.
