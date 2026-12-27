import 'package:manager/theme/manager_theme.dart';
import 'package:material_ui/material_ui.dart';

/// Shared pure-Dart UI component primitives used across BOTH Manager Web Console
/// (Flutter Web WASM) and Manager Native App (Android / iOS / macOS / Windows / Linux).

/// Unified 3-Block Modular SecGo Brand Mark (matches Kiosk, Web Favicon & GitHub Logos).
class SecGoLogoMark extends StatelessWidget {
  final double size;
  final bool? forceDark;

  const SecGoLogoMark({
    super.key,
    this.size = 24,
    this.forceDark,
  });

  @override
  Widget build(BuildContext context) {
    final dark = forceDark ?? ManagerPalette.of(context).isDark;
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _SecGoLogoPainter(dark: dark)),
    );
  }
}

class _SecGoLogoPainter extends CustomPainter {
  final bool dark;

  const _SecGoLogoPainter({required this.dark});

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 100.0;
    final r = Radius.circular(8.0 * s);

    final c1 = dark ? const Color(0xFFFAFAFA) : const Color(0xFF161618);
    final c2 = dark ? const Color(0xFFD4D4D8) : const Color(0xFF2A2B30);

    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(6 * s, 6 * s, 40 * s, 88 * s), r),
      Paint()..color = c1,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(54 * s, 6 * s, 40 * s, 40 * s), r),
      Paint()..color = c2,
    );
    final orangeRect = Rect.fromLTWH(54 * s, 54 * s, 40 * s, 40 * s);
    final orangePaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFFFF822E), Color(0xFFE5580C)],
      ).createShader(orangeRect);
    canvas.drawRRect(RRect.fromRectAndRadius(orangeRect, r), orangePaint);
  }

  @override
  bool shouldRepaint(covariant _SecGoLogoPainter oldDelegate) =>
      oldDelegate.dark != dark;
}

class ManagerBrandMark extends StatelessWidget {
  final String title;
  final String? badge;
  final double iconSize;

  const ManagerBrandMark({
    super.key,
    this.title = 'SecGo',
    this.badge,
    this.iconSize = 24,
  });

  @override
  Widget build(BuildContext context) {
    final p = ManagerPalette.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SecGoLogoMark(size: iconSize),
        const SizedBox(width: 9),
        Text(
          title,
          style: TextStyle(
            color: p.ink,
            fontSize: 16,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.3,
          ),
        ),
        if (badge != null && badge!.isNotEmpty) ...[
          const SizedBox(width: 7),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: p.brandTint,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: p.brandBorder),
            ),
            child: Text(
              badge!,
              style: TextStyle(
                color: p.brand,
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class ManagerStatusPill extends StatelessWidget {
  final String label;
  final Color color;
  final Color? backgroundColor;
  final IconData? icon;
  final bool showDot;
  final VoidCallback? onTap;

  const ManagerStatusPill({
    super.key,
    required this.label,
    required this.color,
    this.backgroundColor,
    this.icon,
    this.showDot = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final bg = backgroundColor ?? color.withValues(alpha: 0.12);
    final child = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showDot) ...[
            Container(
              width: 6.5,
              height: 6.5,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
          ] else if (icon != null) ...[
            Icon(icon, size: 12, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              height: 1.1,
            ),
          ),
        ],
      ),
    );

    if (onTap == null) return child;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: child,
    );
  }
}

class ManagerKpiTile extends StatelessWidget {
  final String label;
  final String value;
  final Color accent;
  final IconData? icon;
  final bool accentValue;

  const ManagerKpiTile({
    super.key,
    required this.label,
    required this.value,
    required this.accent,
    this.icon,
    this.accentValue = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = ManagerPalette.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
      decoration: BoxDecoration(
        color: p.card,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: p.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.ink3,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: accent,
                  shape: BoxShape.circle,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              style: TextStyle(
                color: accentValue ? accent : p.ink,
                fontSize: 22,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.5,
                height: 1.1,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class ManagerSurfaceCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? borderColor;
  final double borderWidth;
  final VoidCallback? onTap;

  const ManagerSurfaceCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(15),
    this.borderColor,
    this.borderWidth = 1,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = ManagerPalette.of(context);
    final radius = BorderRadius.circular(8);
    final inner = Padding(padding: padding, child: child);
    return Material(
      color: p.card,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: BorderSide(color: borderColor ?? p.line, width: borderWidth),
      ),
      clipBehavior: Clip.antiAlias,
      child: onTap != null ? InkWell(onTap: onTap, child: inner) : inner,
    );
  }
}

class ManagerSectionHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final String? countLabel;
  final List<Widget> actions;

  const ManagerSectionHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.countLabel,
    this.actions = const [],
  });

  @override
  Widget build(BuildContext context) {
    final p = ManagerPalette.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      title,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: p.ink,
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                      ),
                    ),
                  ),
                  if (countLabel != null && countLabel!.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                      decoration: BoxDecoration(
                        color: p.subtle,
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        countLabel!,
                        style: TextStyle(
                          color: p.ink2,
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              if (subtitle != null && subtitle!.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  subtitle!,
                  style: TextStyle(color: p.ink3, fontSize: 12),
                ),
              ],
            ],
          ),
        ),
        if (actions.isNotEmpty)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: actions,
          ),
      ],
    );
  }
}

class ManagerEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;

  const ManagerEmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final p = ManagerPalette.of(context);
    return ManagerSurfaceCard(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 34),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 30, color: p.ink3),
            const SizedBox(height: 10),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: p.ink2,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (subtitle != null && subtitle!.isNotEmpty) ...[
              const SizedBox(height: 5),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 380),
                child: Text(
                  subtitle!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: p.ink3, fontSize: 12, height: 1.45),
                ),
              ),
            ],
            if (action != null) ...[
              const SizedBox(height: 14),
              action!,
            ],
          ],
        ),
      ),
    );
  }
}

class ManagerThemeToggleButton extends StatelessWidget {
  const ManagerThemeToggleButton({super.key});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: ManagerThemeController.instance,
      builder: (context, _) {
        final mode = ManagerThemeController.instance.themeMode;
        final (icon, tooltip) = switch (mode) {
          ThemeMode.light => (Icons.light_mode_outlined, '浅色'),
          ThemeMode.dark => (Icons.dark_mode_outlined, '深色'),
          ThemeMode.system => (Icons.brightness_auto_outlined, '自动'),
        };
        return IconButton(
          tooltip: tooltip,
          icon: Icon(icon, size: 20),
          onPressed: () => ManagerThemeController.instance.cycleMode(),
        );
      },
    );
  }
}

/// Minimalist architectural action tile: icon + concise title only (no redundant subtitles).
class ManagerActionTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final String? subtitle;
  final Color? accent;
  final String? badge;
  final VoidCallback? onTap;

  const ManagerActionTile({
    super.key,
    required this.icon,
    required this.label,
    this.subtitle,
    this.accent,
    this.badge,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = ManagerPalette.of(context);
    final enabled = onTap != null;
    final tint = accent ?? p.brand;
    return ManagerSurfaceCard(
      padding: const EdgeInsets.all(14),
      onTap: onTap,
      child: Opacity(
        opacity: enabled ? 1.0 : 0.42,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              children: [
                Icon(icon, size: 21, color: tint),
                const Spacer(),
                if (badge != null && badge!.isNotEmpty)
                  ManagerStatusPill(label: badge!, color: tint),
              ],
            ),
            const SizedBox(height: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.ink,
                    fontWeight: FontWeight.w700,
                    fontSize: 14.5,
                  ),
                ),
                if (subtitle != null && subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.ink3, fontSize: 11.5),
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
