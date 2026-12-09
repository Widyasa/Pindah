# Pindah

Pindah menambahkan **⌘X** dan **⌘V** untuk memindahkan file dan folder di Finder. App berjalan di menu bar macOS. File baru berpindah saat kamu menekan **⌘V** di folder tujuan.

## Pasang

1. Unduh DMG dari [GitHub Releases](https://github.com/Widyasa/Pindah/releases/latest).
2. Buka DMG, seret **Pindah.app** ke **Applications**, lalu jalankan.
3. Izinkan akses pintasan di pengaturan privasi macOS.
4. Untuk menjalankan app setiap kali login, klik ikon gunting di menu bar dan pilih **Buka saat login**.

Pindah mendukung macOS 13 ke atas pada Apple Silicon dan Intel. Build rilis ditandatangani secara ad hoc, sehingga macOS mungkin meminta persetujuan untuk membukanya pertama kali.

## Pakai

Pilih file di Finder dan tekan **⌘X**. Ikon atau nama item di jendela Finder meredup selama cut aktif. Buka folder tujuan dan tekan **⌘V** sekali. Untuk membatalkan dan menghapus tanda abu-abu sebelum memindahkan file, tekan **Esc** di Finder. **⌘C** tetap bisa digunakan untuk menyalin file dan menempelkannya berulang kali.

Finder menjalankan pemindahan lewat perintah bawaan **Move Item Here**, termasuk saat perlu menanyakan apa yang harus dilakukan jika nama file bentrok.

## Build

Jalankan `./build.sh --dmg` dari macOS dengan Xcode Command Line Tools. Script membangun app universal, menjalankan tes internal, lalu menyimpan app dan DMG di folder `build/`.
