# agy-go

Client Android standalone untuk **Antigravity CLI (`agy`)** tanpa perlu Termux, terinspirasi dari `dsh-go`.

## Cara Build APK
Push repo ini ke GitHub, lalu jalankan **Actions → Build APK** dan download artifact `agy-go-debug-apk`.

## Cara Pakai di HP (Zero Termux)
1. Install APK `agy-go`.
2. Siapkan binary `agy` (bisa copy dari Termux `/data/data/com.termux/files/usr/bin/agy.va39` ke `/sdcard/Download/agy` sekali saja, lalu import di halaman Setup).
3. Opsional: import `antigravity-oauth-token` dari `~/.gemini/antigravity-cli/antigravity-oauth-token` kalau sudah login Google AI Pro, atau login langsung lewat tombol Auth di app.
4. Pilih folder workspace di storage HP dan mulai chat!
