import 'package:flutter/services.dart';
import 'package:kiosk/l10n/app_localizations.dart';
import 'package:kiosk/screens/main_screen.dart';
import 'package:kiosk/services/server/kiosk_server.dart';
import 'package:kiosk/services/settings_service.dart';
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
    if (char != null && char.length == 1 && char.codeUnitAt(0) >= 48 && char.codeUnitAt(0) <= 57) {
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
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return KeyboardListener(
      focusNode: _keyboardFocusNode,
      onKeyEvent: _handleHardwareKey,
      child: Scaffold(
        body: Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: isDark
                  ? [const Color(0xFF0F172A), const Color(0xFF111827)]
                  : [const Color(0xFFF0F5FF), const Color(0xFFF8FAFC)],
            ),
          ),
          child: SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final isLandscapeWide =
                    constraints.maxWidth >= 700 && constraints.maxHeight >= 380;

                if (isLandscapeWide) {
                  final cardWidth = constraints.maxWidth.clamp(0.0, 920.0) - 48;
                  final cardHeight = (constraints.maxHeight - 40).clamp(360.0, 520.0);
                  return Center(
                    child: Container(
                      width: cardWidth,
                      height: cardHeight,
                      decoration: BoxDecoration(
                        color: colors.surface,
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(
                          color: colors.outlineVariant.withValues(alpha: 0.6),
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.08),
                            blurRadius: 28,
                            offset: const Offset(0, 12),
                          ),
                        ],
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            flex: 11,
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(32, 24, 24, 24),
                              child: _buildLeftInfoPane(context, l10n),
                            ),
                          ),
                          VerticalDivider(
                            width: 1,
                            color: colors.outlineVariant.withValues(alpha: 0.6),
                          ),
                          Expanded(
                            flex: 10,
                            child: Container(
                              decoration: BoxDecoration(
                                color: colors.surfaceContainerLow,
                                borderRadius: const BorderRadius.horizontal(
                                  right: Radius.circular(24),
                                ),
                              ),
                              padding: const EdgeInsets.all(24),
                              child: _buildKeypad(context, l10n),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }

                // Portrait / compact fallback with smooth scrolling (zero overflow)
                return Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 460),
                      child: Container(
                        padding: const EdgeInsets.all(24),
                        decoration: BoxDecoration(
                          color: colors.surface,
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(
                            color: colors.outlineVariant.withValues(alpha: 0.6),
                          ),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildLeftInfoPane(context, l10n, compact: true),
                            const SizedBox(height: 16),
                            SizedBox(
                              height: 260,
                              child: _buildKeypad(context, l10n),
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
      ),
    );
  }

  Widget _buildLeftInfoPane(
    BuildContext context,
    AppLocalizations l10n, {
    bool compact = false,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final canFinish = _pin.length >= _minPinLength && _confirmPin.length >= _minPinLength;
    final nextButtonLabel = (!_editingConfirm && _confirmPin.isEmpty)
        ? '下一步：${l10n.confirmPin}'
        : l10n.saveAndContinue;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisAlignment: compact ? MainAxisAlignment.start : MainAxisAlignment.spaceBetween,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: colors.primaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(
                    Icons.admin_panel_settings_rounded,
                    color: colors.onPrimaryContainer,
                    size: 26,
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.setAdminPin,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '4–6 位数字 · 首次使用初始化',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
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
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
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
              stepNumber: '1',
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
            const SizedBox(height: 12),
            _PinSlotCard(
              stepNumber: '2',
              label: l10n.confirmPin,
              length: _confirmPin.length,
              maxLength: _maxPinLength,
              selected: _editingConfirm,
              completed: _confirmPin.length >= _minPinLength && _confirmPin == _pin,
              onTap: () => setState(() {
                _editingConfirm = true;
                _errorMessage = null;
              }),
            ),
            const SizedBox(height: 10),
            SizedBox(
              height: 26,
              child: _errorMessage != null
                  ? Row(
                      children: [
                        Icon(Icons.error_outline, size: 18, color: colors.error),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            _errorMessage!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.error,
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    )
                  : Row(
                      children: [
                        Icon(
                          Icons.info_outline,
                          size: 16,
                          color: colors.onSurfaceVariant,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            !_editingConfirm
                                ? '使用右侧数字键盘输入 4–6 位 PIN 码'
                                : '请再次输入相同的 PIN 码以确认',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
            ),
          ],
        ),
        if (compact) const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _isSaving ? null : _onPrimaryAction,
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(54),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
          icon: _isSaving
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                )
              : Icon(canFinish ? Icons.check_circle_outline : Icons.arrow_forward_rounded),
          label: Text(
            nextButtonLabel,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          ),
        ),
      ],
    );
  }

  Widget _buildKeypad(BuildContext context, AppLocalizations l10n) {
    final colors = Theme.of(context).colorScheme;
    final rows = [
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
                  if (i > 0) const SizedBox(width: 10),
                  Expanded(
                    child: _KeypadButton(
                      label: row[i],
                      onTap: () => _onKeyTap(row[i]),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 10),
        ],
        Expanded(
          child: Row(
            children: [
              Expanded(
                child: _KeypadButton(
                  label: l10n.clear,
                  backgroundColor: colors.secondaryContainer,
                  foregroundColor: colors.onSecondaryContainer,
                  fontSize: 18,
                  onTap: _onClear,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _KeypadButton(
                  label: '0',
                  onTap: () => _onKeyTap('0'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _KeypadButton(
                  backgroundColor: colors.surfaceContainerHighest,
                  foregroundColor: colors.onSurface,
                  onTap: _onBackspace,
                  child: Icon(Icons.backspace_outlined, size: 26, color: colors.onSurface),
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
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final borderColor = selected
        ? colors.primary
        : completed
            ? Colors.green.shade600
            : colors.outlineVariant;

    return Material(
      color: selected
          ? colors.primaryContainer.withValues(alpha: 0.25)
          : colors.surfaceContainerLow,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: borderColor,
              width: selected ? 2 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Container(
                    width: 20,
                    height: 20,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: selected
                          ? colors.primary
                          : completed
                              ? Colors.green.shade600
                              : colors.surfaceContainerHighest,
                      shape: BoxShape.circle,
                    ),
                    child: completed && !selected
                        ? const Icon(Icons.check, size: 13, color: Colors.white)
                        : Text(
                            stepNumber,
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              color: selected
                                  ? colors.onPrimary
                                  : colors.onSurfaceVariant,
                            ),
                          ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      label,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: selected ? colors.primary : colors.onSurfaceVariant,
                        fontWeight: selected ? FontWeight.bold : FontWeight.w500,
                      ),
                    ),
                  ),
                  Text(
                    '$length/$maxLength',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  for (var i = 0; i < maxLength; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    Expanded(
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 140),
                        height: 36,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: colors.surface,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: i < length
                                ? colors.primary
                                : (selected && i == length)
                                    ? colors.primary.withValues(alpha: 0.7)
                                    : colors.outlineVariant,
                            width: (selected && i == length) ? 1.8 : 1,
                          ),
                        ),
                        child: i < length
                            ? Container(
                                width: 12,
                                height: 12,
                                decoration: BoxDecoration(
                                  color: colors.primary,
                                  shape: BoxShape.circle,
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
      ),
    );
  }
}

class _KeypadButton extends StatelessWidget {
  final String? label;
  final Widget? child;
  final VoidCallback onTap;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final double fontSize;

  const _KeypadButton({
    this.label,
    this.child,
    required this.onTap,
    this.backgroundColor,
    this.foregroundColor,
    this.fontSize = 26,
  }) : assert(label != null || child != null);

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final bg = backgroundColor ?? colors.surface;
    final fg = foregroundColor ?? colors.onSurface;

    return Material(
      color: bg,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.7)),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Center(
          child: child ??
              Text(
                label!,
                style: TextStyle(
                  fontSize: fontSize,
                  fontWeight: FontWeight.bold,
                  color: fg,
                ),
              ),
        ),
      ),
    );
  }
}
