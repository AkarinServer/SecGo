# Vending Machine Kiosk

<img alt="SecGo Kiosk Icon" src="assets/branding/secgo-kiosk-icon.png" width="200" />

The customer-facing self-checkout application designed for the HST-D1 all-in-one Android kiosk (RK3399, eDP 1920×1080 LCD).

## Features
*   **Continuous Scanning:** Always-on barcode scanner for rapid item entry.
*   **Shopping Cart:** Real-time list of scanned items and total calculation.
*   **Payment:** Displays the store's payment QR code for the customer to scan with their banking app.
*   **LCD Display & Backlight Optimization:** Daylight-first crisp white theme, LCD-calibrated deep slate dark mode, immersive fullscreen, and automatic LCD backlight dimming on idle standby.
*   **Admin Confirmation:** Hidden feature to reset the transaction.
    *   **Action:** Tap the QR code/image area 5 times.
    *   **PIN:** `1234` (hardcoded for v0.1.0).

## Tech Stack
*   **Framework:** Flutter
*   **Scanning:** `mobile_scanner`
*   **QR Display:** `qr_flutter` (and `Image.memory` for custom QR images)
*   **Networking:** `http`
*   **Local Storage:** `hive`

## Setup & Run
1.  Ensure the **Server** is running at `http://127.0.0.1:8080`.
    *   *Note: Update `baseUrl` in `lib/services/api_service.dart` if running on a real device.*
2.  Navigate to the `Kiosk` directory:
    ```bash
    cd Kiosk
    ```
3.  Install dependencies:
    ```bash
    flutter pub get
    ```
4.  Run the app:
    ```bash
    flutter run
    ```

## Permissions
*   **Camera:** Required for scanning barcodes.
