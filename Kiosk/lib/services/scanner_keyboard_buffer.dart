class ScannerKeyboardBuffer {
  ScannerKeyboardBuffer({this.minLength = 4});

  final int minLength;
  final StringBuffer _buffer = StringBuffer();

  String? pushCharacter(String? character) {
    if (!_isVisibleCharacter(character)) return null;
    _buffer.write(character);
    return null;
  }

  String? commit() {
    final value = _buffer.toString().trim();
    _buffer.clear();
    if (value.length < minLength) return null;
    return value;
  }

  void clear() {
    _buffer.clear();
  }

  bool _isVisibleCharacter(String? character) {
    if (character == null || character.isEmpty) return false;
    if (character == '\n' || character == '\r' || character == '\t') return false;
    for (final rune in character.runes) {
      if (rune < 32 || rune == 127) return false;
    }
    return true;
  }
}
