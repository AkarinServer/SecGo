import 'package:flutter/services.dart';
import 'package:kiosk/l10n/app_localizations.dart';
import 'package:kiosk/screens/main_screen.dart';
import 'package:kiosk/services/server/kiosk_server.dart';
import 'package:kiosk/services/settings_service.dart';
import 'package:kiosk/theme/kiosk_theme.dart';
import 'package:kiosk/widgets/kiosk_widgets.dart';
import 'package:kiosk/widgets/screen_saver.dart';
import 'package:material_ui/material_ui.dart';

class PinSetupScreen extends StatefulWidget {
  const PinSetupScreen({super.key});

  @override
  State<PinSetupScreen> createState() => _PinSetupScreenState();
}

class _PinSetupScreenState extends State<PinSetupScreen> {
  static const int _minPinLength = 4;
  static const int _maxPinLength = 6;

  final SettingsService _settingsService = SettingsService();
  final FocusNode _keyboardFocusNode = FocusNode();

  String _pin = '';
  String _confirmPin = '';
  bool _editingConfirm = false;
  String? _errorMessage;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    ScreenSaverController.pause();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _keyboardFocusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    ScreenSaverController.resume();
    _keyboardFocusNode.dispose();
    super.dispose();
  }

  void _onKeyTap(String key) {
    if (_isSaving) return;
    final value = _editingConfirm ? _confirmPin : _pin;
    if (value.length >= _maxPinLength) return;
    setState(() {
      _errorMessage = null;
      if (_editingConfirm) {
        _confirmPin += key;
      } else {
        _pin += key;
      }
    });
  }

  void _onBackspace() {
    if (_isSaving) return;
    setState(() {
      _errorMessage = null;
      if (_editingConfirm) {
        if (_confirmPin.isNotEmpty) {
          _confirmPin = _confirmPin.substring(0, _confirmPin.length - 1);
        } else {
          _editingConfirm = false;
        }
      } else if (_pin.isNotEmpty) {
        _pin = _pin.substring(0, _pin.length - 1);
      }
    });
  }

  void _onClear() {
    if (_isSaving) return;
    setState(() {
      _errorMessage = null;
      if (_editingConfirm) {
        _confirmPin = '';
      } else {
        _pin = '';
      }
    });
  }

  void _handleHardwareKey(KeyEvent event) {
    if (event is! KeyDownEvent) return;
    final char = event.character;
    if (char != null &&
        char.length == 1 &&
        char.codeUnitAt(0) >= 48 &&
        char.codeUnitAt(0) <= 57) {
      _onKeyTap(char);
      return;
    }
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      _onBackspace();
      return;
    }
    if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      _onPrimaryAction();
    }
  }

  Future<void> _onPrimaryAction() async {
    final l10n = AppLocalizations.of(context)!;
    if (!_editingConfirm) {
      if (_pin.isEmpty) {
        setState(() => _errorMessage = l10n.pinRequired);
        return;
      }
      if (_pin.length < _minPinLength) {
        setState(() => _errorMessage = l10n.pinLength);
        return;
      }
      if (_confirmPin.isEmpty) {
        setState(() {
          _errorMessage = null;
          _editingConfirm = true;
        });
        return;
      }
    }
    await _savePin();
  }

  Future<void> _savePin() async {
    if (_isSaving) return;
    final l10n = AppLocalizations.of(context)!;
    if (_pin.isEmpty) {
      setState(() {
        _editingConfirm = false;
        _errorMessage = l10n.pinRequired;
      });
      return;
    }
    if (_pin.length < _minPinLength) {
      setState(() {
        _editingConfirm = false;
        _errorMessage = l10n.pinLength;
      });
      return;
    }
    if (_confirmPin != _pin) {
      setState(() {
        _editingConfirm = true;
        _confirmPin = '';
        _errorMessage = l10n.pinMismatch;
      });
      return;
    }

    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    await _settingsService.setPin(_pin);
    await KioskServerService.instance.ensureStartedFromSettings();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const MainScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final k = KioskColors.of(context);

    return KeyboardListener(
      focusNode: _keyboardFocusNode,
      onKeyEvent: _handleHardwareKey,
      child: Scaffold(
        backgroundColor: k.panel,
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final isLandscapeWide =
                  constraints.maxWidth >= 700 && constraints.maxHeight >= 380;

              if (isLandscapeWide) {
                final cardWidth =
                    (constraints.maxWidth - 48).clamp(320.0, 900.0);
                final cardHeight =
                    (constraints.maxHeight - 40).clamp(360.0, 510.0);

                return Center(
                  child: Container(
                    width: cardWidth,
                    height: cardHeight,
                    decoration: BoxDecoration(
                      color: k.bg,
                      borderRadius: BorderRadius.circular(KioskTheme.rLg),
                      border: Border.all(color: k.ruleHard, width: 2),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Row(
                      children: [
                        Expanded(
                          flex: 11,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(30, 24, 24, 24),
                            child: _buildLeftInfoPane(k, l10n),
                          ),
                        ),
                        Expanded(
                          flex: 10,
                          child: Container(
                            decoration: BoxDecoration(
                              color: k.panel,
                              border: Border(
                                left: BorderSide(color: k.ruleHard),
                              ),
                            ),
                            padding: const EdgeInsets.all(22),
                            child: _buildKeypad(k, l10n),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }

              // Portrait / compact fallback
              return Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 460),
                    child: Container(
                      padding: const EdgeInsets.all(22),
                      decoration: BoxDecoration(
                        color: k.bg,
                        borderRadius: BorderRadius.circular(KioskTheme.rLg),
                        border: Border.all(color: k.ruleHard, width: 2),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildLeftInfoPane(k, l10n, compact: true),
                          const SizedBox(height: 16),
                          SizedBox(
                            height: 260,
                            child: _buildKeypad(k, l10n),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildLeftInfoPane(
    KioskColors k,
    AppLocalizations l10n, {
    bool compact = false,
  }) {
    final canFinish =
        _pin.length >= _minPinLength && _confirmPin.length >= _minPinLength;
    final nextButtonLabel = (!_editingConfirm && _confirmPin.isEmpty)
        ? '下一步：${l10n.confirmPin}'
        : l10n.saveAndContinue;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisAlignment:
          compact ? MainAxisAlignment.start : MainAxisAlignment.spaceBetween,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const KioskBrandLogo(size: 40),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.setAdminPin,
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: k.ink,
                          height: 1.1,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'INITIAL SETUP · 4–6 位数字',
                        style: KioskTheme.mono(
                          fontSize: 11,
                          color: k.ink3,
                          letterSpacing: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              l10n.pinDescription,
              style: TextStyle(fontSize: 13.5, color: k.ink2),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
        if (compact) const SizedBox(height: 16),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            _PinSlotCard(
              stepNumber: '01',
              label: l10n.enterPin,
              length: _pin.length,
              maxLength: _maxPinLength,
              selected: !_editingConfirm,
              completed: _pin.length >= _minPinLength,
              onTap: () => setState(() {
                _editingConfirm = false;
                _errorMessage = null;
              }),
            ),
            const SizedBox(height: 10),
            _PinSlotCard(
              stepNumber: '02',
              label: l10n.confirmPin,
              length: _confirmPin.length,
              maxLength: _maxPinLength,
              selected: _editingConfirm,
              completed:
                  _confirmPin.length >= _minPinLength && _confirmPin == _pin,
              onTap: () => setState(() {
                _editingConfirm = true;
                _errorMessage = null;
              }),
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 22,
              child: _errorMessage != null
                  ? Text(
                      _errorMessage!,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: k.err,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    )
                  : Text(
                      !_editingConfirm
                          ? '使用右侧数字键盘输入 4–6 位 PIN 码'
                          : '请再次输入相同的 PIN 码以确认',
                      style: TextStyle(fontSize: 12.5, color: k.ink3),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
            ),
          ],
        ),
        if (compact) const SizedBox(height: 12),
        KioskBrandCta(
          onTap: _isSaving ? null : _onPrimaryAction,
          height: 54,
          borderRadius: KioskTheme.rMd,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (_isSaving)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              else
                Icon(
                  canFinish
                      ? Icons.check_rounded
                      : Icons.arrow_forward_rounded,
                  size: 20,
                ),
              const SizedBox(width: 8),
              Text(
                nextButtonLabel,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildKeypad(KioskColors k, AppLocalizations l10n) {
    const rows = [
      ['1', '2', '3'],
      ['4', '5', '6'],
      ['7', '8', '9'],
    ];

    return Column(
      children: [
        for (final row in rows) ...[
          Expanded(
            child: Row(
              children: [
                for (var i = 0; i < row.length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(
                    child: KioskHardwareButton(
                      onTap: () => _onKeyTap(row[i]),
                      invertOnPress: true,
                      child: Center(
                        child: Text(
                          row[i],
                          style: KioskTheme.mono(
                            fontSize: 25,
                            fontWeight: FontWeight.w700,
                            color: k.ink,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 8),
        ],
        Expanded(
          child: Row(
            children: [
              Expanded(
                child: KioskHardwareButton(
                  onTap: _onClear,
                  backgroundColor: k.subtle,
                  invertOnPress: true,
                  child: Center(
                    child: Text(
                      l10n.clear,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: k.ink2,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: KioskHardwareButton(
                  onTap: () => _onKeyTap('0'),
                  invertOnPress: true,
                  child: Center(
                    child: Text(
                      '0',
                      style: KioskTheme.mono(
                        fontSize: 25,
                        fontWeight: FontWeight.w700,
                        color: k.ink,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: KioskHardwareButton(
                  onTap: _onBackspace,
                  backgroundColor: k.subtle,
                  invertOnPress: true,
                  child: Center(
                    child: Icon(
                      Icons.backspace_outlined,
                      size: 24,
                      color: k.ink,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _PinSlotCard extends StatelessWidget {
  final String stepNumber;
  final String label;
  final int length;
  final int maxLength;
  final bool selected;
  final bool completed;
  final VoidCallback onTap;

  const _PinSlotCard({
    required this.stepNumber,
    required this.label,
    required this.length,
    required this.maxLength,
    required this.selected,
    required this.completed,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final k = KioskColors.of(context);
    final borderColor = selected
        ? k.brand
        : completed
            ? k.ok
            : k.lineStrong;

    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        decoration: BoxDecoration(
          color: selected ? k.brandTint : k.panel,
          borderRadius: BorderRadius.circular(KioskTheme.rMd),
          border: Border.all(
            color: borderColor,
            width: selected ? 1.8 : 1.0,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Text(
                  stepNumber,
                  style: KioskTheme.mono(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: selected
                        ? k.brand
                        : completed
                            ? k.ok
                            : k.ink3,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                      color: selected ? k.brand : k.ink2,
                    ),
                  ),
                ),
                Text(
                  '$length/$maxLength',
                  style: KioskTheme.mono(fontSize: 11, color: k.ink3),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                for (var i = 0; i < maxLength; i++) ...[
                  if (i > 0) const SizedBox(width: 6),
                  Expanded(
                    child: Container(
                      height: 36,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: k.card,
                        borderRadius: BorderRadius.circular(KioskTheme.rSm),
                        border: Border.all(
                          color: i < length
                              ? k.brand
                              : (selected && i == length)
                                  ? k.brand
                                  : k.lineStrong,
                          width: (selected && i == length) ? 1.8 : 1,
                        ),
                      ),
                      child: i < length
                          ? Container(
                              width: 9,
                              height: 9,
                              decoration: BoxDecoration(
                                color: k.brand,
                                borderRadius: BorderRadius.circular(1.5),
                              ),
                            )
                          : null,
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
