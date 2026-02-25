import 'package:flutter_test/flutter_test.dart';
import 'package:kiosk/services/scanner_keyboard_buffer.dart';

void main() {
  group('ScannerKeyboardBuffer', () {
    test('commits on enter and trims whitespace', () {
      final buffer = ScannerKeyboardBuffer(minLength: 4);

      expect(buffer.pushCharacter(' '), isNull);
      expect(buffer.pushCharacter('1'), isNull);
      expect(buffer.pushCharacter('2'), isNull);
      expect(buffer.pushCharacter('3'), isNull);
      expect(buffer.pushCharacter('4'), isNull);
      expect(buffer.commit(), '1234');
    });

    test('ignores non-printable chars and rejects short barcode', () {
      final buffer = ScannerKeyboardBuffer(minLength: 4);

      expect(buffer.pushCharacter('\n'), isNull);
      expect(buffer.pushCharacter('A'), isNull);
      expect(buffer.pushCharacter('1'), isNull);
      expect(buffer.pushCharacter('2'), isNull);
      expect(buffer.commit(), isNull);
    });

    test('supports alphanumeric payload', () {
      final buffer = ScannerKeyboardBuffer(minLength: 4);

      for (final ch in 'AB12-XYZ'.split('')) {
        buffer.pushCharacter(ch);
      }

      expect(buffer.commit(), 'AB12-XYZ');
    });
  });
}
