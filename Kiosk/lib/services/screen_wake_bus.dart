import 'package:flutter/foundation.dart';

class ScreenWakeBus extends ChangeNotifier {
  ScreenWakeBus();

  static final ScreenWakeBus instance = ScreenWakeBus();

  int _sequence = 0;
  int get sequence => _sequence;

  void requestWake() {
    _sequence++;
    notifyListeners();
  }
}
