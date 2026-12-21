import 'package:flutter/services.dart';
import 'package:kiosk/l10n/app_localizations.dart';
import 'package:kiosk/theme/kiosk_theme.dart';
import 'package:kiosk/widgets/kiosk_widgets.dart';
import 'package:material_ui/material_ui.dart';

class PinInputDialog extends StatefulWidget {
  final String? expectedPin;
  final String? title;
  final String? subtitle;

  const PinInputDialog({
    super.key,
    this.expectedPin,
    this.title,
    this.subtitle,
  });

  @override
  State<PinInputDialog> createState() => _PinInputDialogState();
}

class _PinInputDialogState extends State<PinInputDialog> {
  static const int _maxPinLength = 6;

  final FocusNode _keyboardFocusNode = FocusNode();
  String _input = '';
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _keyboardFocusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _keyboardFocusNode.dispose();
    super.dispose();
  }

  void _onKeyTap(String key) {
    if (_input.length >= _maxPinLength) return;
    setState(() {
      _errorMessage = null;
      _input += key;
    });
  }

  void _onBackspace() {
    if (_input.isNotEmpty) {
      setState(() {
        _errorMessage = null;
        _input = _input.substring(0, _input.length - 1);
      });
    }
  }

  void _onClear() {
    setState(() {
      _errorMessage = null;
      _input = '';
    });
  }

  void _onConfirm() {
    if (_input.isEmpty) return;
    if (widget.expectedPin != null) {
      if (_input == widget.expectedPin) {
        Navigator.pop(context, true);
      } else {
        final l10n = AppLocalizations.of(context)!;
        setState(() {
          _input = '';
          _errorMessage = l10n.invalidPin;
        });
      }
    } else {
      Navigator.pop(context, _input);
    }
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
      _onConfirm();
      return;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      Navigator.pop(context, widget.expectedPin != null ? false : null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final k = KioskColors.of(context);
    final screen = MediaQuery.sizeOf(context);
    final isWide = screen.width >= 680 && screen.height >= 360;

    return KeyboardListener(
      focusNode: _keyboardFocusNode,
      onKeyEvent: _handleHardwareKey,
      child: Dialog(
        insetPadding: const EdgeInsets.all(16),
        backgroundColor: k.bg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(KioskTheme.rLg),
          side: BorderSide(color: k.ruleHard, width: 2),
        ),
        clipBehavior: Clip.antiAlias,
        child: isWide
            ? SizedBox(
                width: (screen.width - 32).clamp(320.0, 690.0),
                height: (screen.height - 32).clamp(320.0, 386.0),
                child: Row(
                  children: [
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: _buildInfoPane(k, l10n),
                      ),
                    ),
                    Container(
                      width: 310,
                      decoration: BoxDecoration(
                        color: k.panel,
                        border: Border(left: BorderSide(color: k.ruleHard)),
                      ),
                      padding: const EdgeInsets.all(16),
                      child: _buildKeypad(k, l10n),
                    ),
                  ],
                ),
              )
            : ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: 420,
                  maxHeight: screen.height - 32,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildInfoPane(k, l10n, compact: true),
                      const SizedBox(height: 14),
                      SizedBox(
                        height: 240,
                        child: _buildKeypad(k, l10n),
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  Widget _buildInfoPane(
    KioskColors k,
    AppLocalizations l10n, {
    bool compact = false,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisAlignment:
          compact ? MainAxisAlignment.start : MainAxisAlignment.spaceBetween,
      children: [
        Row(
          children: [
            const KioskBrandLogo(size: 34),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.title ?? l10n.adminConfirm,
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: k.ink,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    widget.subtitle ?? l10n.enterPin,
                    style: TextStyle(fontSize: 12, color: k.ink2),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ),
        if (compact) const SizedBox(height: 16),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                for (var i = 0; i < _maxPinLength; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 120),
                      height: 46,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: k.panel,
                        borderRadius: BorderRadius.circular(KioskTheme.rMd),
                        border: Border.all(
                          color: _errorMessage != null
                              ? k.err
                              : i == _input.length
                                  ? k.brand
                                  : k.lineStrong,
                          width: i == _input.length ? 2 : 1,
                        ),
                      ),
                      child: i < _input.length
                          ? Container(
                              width: 10,
                              height: 10,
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
            const SizedBox(height: 8),
            SizedBox(
              height: 20,
              child: _errorMessage != null
                  ? Text(
                      _errorMessage!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: k.err,
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          ],
        ),
        if (compact) const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: KioskHardwareButton(
                onTap: () => Navigator.pop(
                  context,
                  widget.expectedPin != null ? false : null,
                ),
                height: 46,
                invertOnPress: true,
                child: Center(
                  child: Text(
                    l10n.cancel,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: k.ink,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: KioskBrandCta(
                onTap: _input.isEmpty ? null : _onConfirm,
                height: 46,
                borderRadius: KioskTheme.rMd,
                child: Center(
                  child: Text(
                    l10n.confirm,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
            ),
          ],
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
                  if (i > 0) const SizedBox(width: 6),
                  Expanded(
                    child: KioskHardwareButton(
                      onTap: () => _onKeyTap(row[i]),
                      invertOnPress: true,
                      child: Center(
                        child: Text(
                          row[i],
                          style: KioskTheme.mono(
                            fontSize: 22,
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
          const SizedBox(height: 6),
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
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: k.ink2,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: KioskHardwareButton(
                  onTap: () => _onKeyTap('0'),
                  invertOnPress: true,
                  child: Center(
                    child: Text(
                      '0',
                      style: KioskTheme.mono(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                        color: k.ink,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: KioskHardwareButton(
                  onTap: _onBackspace,
                  backgroundColor: k.subtle,
                  invertOnPress: true,
                  child: Center(
                    child: Icon(
                      Icons.backspace_outlined,
                      size: 20,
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
