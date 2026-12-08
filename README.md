# agy-go

Client Android **standalone** untuk [Antigravity CLI (`agy`)](https://antigravity.google) — jalanin agent coding langsung di HP, **tanpa Termux**, pakai akun Google AI Pro.

> Terinspirasi dari `dsh-go`. Diuji di Android arm64 (minSdk 26).

---

## Download APK

Ambil APK terbaru di **[Releases → Latest](https://github.com/Rizkygamers/agy-go/releases/latest)** (`agy-go-vX.Y.Z.apk`).

- Install seperti biasa (aktifkan "Install unknown apps" kalau diminta).
- **Pertama kali pindah dari APK lama/debug:** uninstall dulu app lama, karena tanda tangannya beda. Setelah terpasang versi release, update berikutnya bisa langsung timpa tanpa uninstall.

---

## Setup Pertama (3 langkah)

Buka app → halaman **Setup** otomatis muncul kalau binary agy belum ada.

### 1. Binary agy

Pilih salah satu:

**A. Cara termudah — tombol Download (recommended)**
1. Di kartu **"1. Binary agy"**, tap **Download**.
2. URL sudah otomatis terisi (`agy.gz` versi terbaru yang sudah di-host app ini).
3. Tunggu progress selesai → kartu berubah ✓.

**B. Import file manual**
1. Download file binary `agy.gz` dari: **https://github.com/Rizkygamers/agy-go/releases/download/agy-binary/agy.gz**
2. Simpan ke folder **Download** HP.
3. Di app, tap **Import** → pilih file `agy.gz` itu.
   *(Bisa juga file binary mentah `agy`/`agy.va39` — `.gz` otomatis di-extract, gak perlu unzip manual.)*

**C. Kalau kamu punya Termux dan agy sudah terpasang**
```bash
cp /data/data/com.termux/files/usr/bin/agy.va39 /sdcard/Download/agy
```
Lalu di app: **Import** → pilih file `agy` tadi.

> ⚠️ Binary harus build **aarch64 / glibc** (file `agy.va39` atau `agy.gz` dari release di atas). Jangan pakai binary Bionic bawaan updater resmi — app ini menjalankannya lewat loader glibc bawaan.

### 2. Login Google AI Pro

**A. Login langsung (recommended)**
1. Tap **Login Google**.
2. Browser terbuka → login dengan akun Google AI Pro.
3. Setelah selesai, halaman callback menampilkan **authorization code**.
4. Salin code itu, tempel di kolom di app, lalu **Kirim**.

**B. Import token (kalau sudah punya file token)**
- Kalau pernah login di Termux, filenya ada di:
  `~/.gemini/antigravity-cli/antigravity-oauth-token`
- Copy ke `/sdcard/Download/`, lalu di app tap **Import** pada kartu **"2. Login Google AI Pro"**.

### 3. Izin Storage HP
Tap **Izinkan** → beri izin **"All files access"** (biar agent bisa baca/tulis folder project di `/sdcard`).

### (Opsional) 4. Tools — Node.js & Python 3
Tap **Install Node.js / Python 3** kalau perlu menjalankan skrip atau plugin agy. Bisa di-skip, install nanti kapan saja.

Setelah binary ada, tap **"Mulai Pakai agy-go"**.

---

## Cara Pakai

- **Pilih workspace**: di layar chat, tap nama folder di header (atau drawer → **Workspace**) → pilih folder project. Pilih dari daftar **recent projects** atau folder lain.
- **Kirim task**: ketik prompt di bawah, tap tombol **↑** (biru). Selama agent jalan, tombol berubah **stop (merah)** untuk membatalkan.
- **Lampiran**: tombol **+** untuk attach file.
- **Slash command**: ketik `/` untuk menu cepat.
- **Drawer** (ikon ☰) berisi: riwayat chat, Workspace, **Akun Google** (email/status token/logout), **Usage / Kuota** (bar sisa kuota per grup model), **MCP Servers** (kelola koneksi MCP), export chat, dan Setup.
- **Share ke agy-go**: dari app lain, pilih **Share → agy-go**, atau select text lalu **agy-go** di menu proses-text — teksnya langsung masuk ke kotak prompt.
- **Notifikasi**: saat agent selesai, muncul notifikasi (meski app di background). Izinkan notifikasi saat pertama diminta.

---

## Fitur

- Streaming jawaban live + tool log yang bisa di-expand.
- **Ringkasan token** per jawaban (masuk / keluar / total / durasi).
- **Pilih model & effort** (`/model` atau pill model di header).
- **Mode**: `auto`, `accept-edits`, `plan`.
- **Usage / kuota** dengan progress bar berwarna.
- **MCP server manager** (add / remove / enable / disable).
- **Multi-bahasa kode** via markdown render.
- OAuth Google in-app (PKCE), token disimpan lokal.

---

## Troubleshooting

| Masalah | Solusi |
|---|---|
| "App not installed" saat update | Tanda tangan beda (APK debug vs release). Uninstall versi lama dulu, lalu install yang baru. |
| Login berhasil tapi usage error | Token kedaluwarsa / akun tanpa akses AI Pro. Logout di **Akun Google** lalu login ulang. |
| Agent gak bisa akses folder | Beri izin **All files access** (Setup langkah 3). |
| Tombol Download gagal | Cek koneksi, atau pakai **Import** manual dari file `agy.gz`. |
| Binary tidak bisa jalan | Pastikan binary build **aarch64 glibc** (`agy.va39`), bukan binary Bionic. |

---

## Untuk Developer

- Flutter 3.24.x + AGP 8.6, JDK 17.
- Build & rilis otomatis via GitHub Actions:
  - Push ke `main` → build **debug** APK (artifact).
  - Push tag `vX.Y.Z` → build **release** APK (signed) + auto-publish ke **GitHub Release**.

### Rilis versi baru
1. Naikkan versi di `pubspec.yaml` **dan** `android/app/build.gradle` (`versionName`/`versionCode`).
2. Commit & push ke `main`.
3. Buat tag & push:
   ```bash
   git tag -a v0.2.1 -m "agy-go v0.2.1"
   git push origin v0.2.1
   ```
4. CI otomatis build APK release dan membuat GitHub Release.

Signing release pakai keystore dari GitHub Secrets (`KEYSTORE_BASE64`, `KEYSTORE_PASSWORD`, `KEY_ALIAS`, `KEY_PASSWORD`). **Jangan** commit keystore.

> Catatan: `targetSdk` sengaja `28` agar app bisa `execve` binary di `filesDir` tanpa root. Itu sebabnya app ini didistribusikan lewat GitHub (bukan Google Play).