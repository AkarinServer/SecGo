/// Non-web stub: returns false so callers fall back to clipboard / native dialog.
Future<bool> triggerWebCsvDownload(String fileName, String csvContent) async {
  return false;
}
