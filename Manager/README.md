# SecGo Manager

<img alt="SecGo Manager Icon" src="assets/branding/secgo-manager-icon.png" width="200" />

A Flutter application for store owners to manage SecGo Kiosk terminals over LAN (inventory, pricing, payment QRs, backups, orders, and OTA).

## Features
*   **Scan & Add Products:** Scan a product barcode to add or update it locally and sync directly to paired Kiosk terminals. Unknown barcodes can optionally be queried via configured external barcode API (e.g., AliCloud).
*   **Edit Prices & Stock:** Quick-edit prices/stock, import/export CSV, and bidirectional field-level sync with Kiosks.
*   **Upload Payment QR:** Manage per-provider payment QR codes (WeChat Pay, Alipay, custom) bound to the target Kiosk.
*   **Backup, Restore & OTA:** Download/restore SQLite backups and manage Kiosk/Supervisor/System OTA updates.

## Tech Stack
*   **Framework:** Flutter
*   **Scanning:** `mobile_scanner`
*   **Networking:** `http` (LAN direct connection to Kiosk embedded HTTP server)
*   **Local Storage:** `sqflite` + `shared_preferences`
*   **Image Picking:** `image_picker` / `file_selector`

## Setup & Run
1.  Copy `.env_template` to `.env` (optional `ALI_CLOUD_APP_CODE` for external barcode lookup).
2.  Navigate to the `Manager` directory:
    ```bash
    cd Manager
    ```
3.  Install dependencies:
    ```bash
    flutter pub get
    ```
4.  Run the app and pair with your Kiosk terminal over LAN:
    ```bash
    flutter run
    ```

## Permissions
*   **Camera:** Required for scanning product barcodes and Kiosk pairing QR codes.
*   **Photo Library:** Required for uploading payment QR code images.
