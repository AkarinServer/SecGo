# Changelog

## [1.2.0+9] - 2026-12-21

### Changed & Fixed
- Migrated product sync to field-level timestamps (`meta_updated_at` / `stock_updated_at`) to avoid price vs. stock overwrite conflicts.
- Migrated `orders_cache` to composite primary key `(kiosk_key, id)` for multi-terminal accuracy.
- Fixed kiosk re-pairing `id = NULL` update failure and bound QR/backup flows explicitly to target terminals.
- Hardened CSV import/export validation, quick price/stock edit checks, HTTP timeouts, and diagnostic notification masking.

## [0.1.0] - 2026-01-18

### Added
- Initial project structure.
