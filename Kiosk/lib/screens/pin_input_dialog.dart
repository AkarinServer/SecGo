import 'package:flutter/services.dart';
import 'package:kiosk/l10n/app_localizations.dart';
import 'package:material_ui/material_ui.dart';

class PinInputDialog extends StatefulWidget {
  final String? expectedPin;

  const PinInputDialog({
    super.key,
    this.expectedPin,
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
      _onConfirm();
      return;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      Navigator.pop(context, false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final colors = Theme.of(context).colorScheme;
    final screen = MediaQuery.sizeOf(context);
    final isWide = screen.width >= 680 && screen.height >= 360;

    return KeyboardListener(
      focusNode: _keyboardFocusNode,
      onKeyEvent: _handleHardwareKey,
      child: Dialog(
        insetPadding: const EdgeInsets.all(16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        clipBehavior: Clip.antiAlias,
        child: isWide
            ? SizedBox(
                width: (screen.width - 32).clamp(320.0, 720.0),
                height: (screen.height - 32).clamp(320.0, 420.0),
                child: Row(
                  children: [
                    Expanded(
                      flex: 10,
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: _buildInfoPane(context, l10n),
                      ),
                    ),
                    VerticalDivider(
                      width: 1,
                      color: colors.outlineVariant.withValues(alpha: 0.6),
                    ),
                    Expanded(
                      flex: 10,
                      child: Container(
                        color: colors.surfaceContainerLow,
                        padding: const EdgeInsets.all(20),
                        child: _buildKeypad(context, l10n),
                      ),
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
                      _buildInfoPane(context, l10n, compact: true),
                      const SizedBox(height: 14),
                      SizedBox(
                        height: 240,
                        child: _buildKeypad(context, l10n),
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }

  Widget _buildInfoPane(
    BuildContext context,
    AppLocalizations l10n, {
    bool compact = false,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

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
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: colors.primaryContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    Icons.lock_outline_rounded,
                    color: colors.onPrimaryContainer,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.adminConfirm,
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        l10n.enterPin,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
        if (compact) const SizedBox(height: 14),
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
                      duration: const Duration(milliseconds: 140),
                      height: 48,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: _errorMessage != null
                              ? colors.error
                              : i < _input.length
                                  ? colors.primary
                                  : colors.outlineVariant,
                          width: i == _input.length ? 2 : 1,
                        ),
                      ),
                      child: i < _input.length
                          ? Container(
                              width: 14,
                              height: 14,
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
            const SizedBox(height: 10),
            SizedBox(
              height: 22,
              child: _errorMessage != null
                  ? Row(
                      children: [
                        Icon(Icons.error_outline, size: 16, color: colors.error),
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
                  : const SizedBox.shrink(),
            ),
          ],
        ),
        if (compact) const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: () => Navigator.pop(context, false),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(50),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: Text(
                  l10n.cancel,
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                onPressed: _input.isEmpty ? null : _onConfirm,
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(50),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: Text(
                  l10n.confirm,
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
              ),
            ),
          ],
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
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(
                    child: _buildKey(context, row[i]),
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
                child: _buildKey(
                  context,
                  l10n.clear,
                  backgroundColor: colors.secondaryContainer,
                  foregroundColor: colors.onSecondaryContainer,
                  fontSize: 16,
                  onTap: _onClear,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(child: _buildKey(context, '0')),
              const SizedBox(width: 8),
              Expanded(
                child: _buildKey(
                  context,
                  null,
                  backgroundColor: colors.surfaceContainerHighest,
                  onTap: _onBackspace,
                  child: Icon(Icons.backspace_outlined, size: 24, color: colors.onSurface),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildKey(
    BuildContext context,
    String? label, {
    Widget? child,
    VoidCallback? onTap,
    Color? backgroundColor,
    Color? foregroundColor,
    double fontSize = 24,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: backgroundColor ?? colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.7)),
      ),
      child: InkWell(
        onTap: onTap ?? () => _onKeyTap(label!),
        borderRadius: BorderRadius.circular(12),
        child: Center(
          child: child ??
              Text(
                label!,
                style: TextStyle(
                  fontSize: fontSize,
                  fontWeight: FontWeight.bold,
                  color: foregroundColor ?? colors.onSurface,
                ),
              ),
        ),
      ),
    );
  }
}
