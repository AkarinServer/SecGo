import 'package:manager/theme/manager_theme.dart';
import 'package:material_ui/material_ui.dart';

/// Shared pure-Dart UI component primitives used across BOTH Manager Web Console
/// (Flutter Web WASM) and Manager Native App (Android / iOS / macOS / Windows / Linux).

class ManagerBrandMark extends StatelessWidget {
  final String title;
  final String? badge;
  final double iconSize;

  const ManagerBrandMark({
    super.key,
    this.title = 'SecGo',
    this.badge,
    this.iconSize = 30,
  });

  @override
  Widget build(BuildContext context) {
    final p = ManagerPalette.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: iconSize,
          height: iconSize,
          decoration: BoxDecoration(
            color: p.brand,
            borderRadius: BorderRadius.circular(8),
          ),
          alignment: Alignment.center,
          child: Icon(
            Icons.storefront_rounded,
            color: Colors.white,
            size: iconSize * 0.6,
          ),
        ),
        const SizedBox(width: 10),
        Text(
          title,
          style: TextStyle(
            color: p.ink,
            fontSize: 16.5,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.3,
          ),
        ),
        if (badge != null && badge!.isNotEmpty) ...[
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: p.brandTint,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: p.brandBorder),
            ),
            child: Text(
              badge!,
              style: TextStyle(
                color: p.brand,
                fontSize: 11,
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
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showDot) ...[
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
          ] else if (icon != null) ...[
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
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
  final IconData icon;
  final String? sublabel;

  const ManagerKpiTile({
    super.key,
    required this.label,
    required this.value,
    required this.accent,
    required this.icon,
    this.sublabel,
  });

  @override
  Widget build(BuildContext context) {
    final p = ManagerPalette.of(context);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: p.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: p.line),
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: p.isDark ? 0.18 : 0.11),
              borderRadius: BorderRadius.circular(10),
            ),
            alignment: Alignment.center,
            child: Icon(icon, size: 20, color: accent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.ink2,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: p.ink,
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.4,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                if (sublabel != null && sublabel!.isNotEmpty) ...[
                  const SizedBox(height: 1),
                  Text(
                    sublabel!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: p.ink3, fontSize: 11),
                  ),
                ],
              ],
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
    this.padding = const EdgeInsets.all(16),
    this.borderColor,
    this.borderWidth = 1,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final p = ManagerPalette.of(context);
    final radius = BorderRadius.circular(12);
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
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                      ),
                    ),
                  ),
                  if (countLabel != null && countLabel!.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: p.subtle,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        countLabel!,
                        style: TextStyle(
                          color: p.ink2,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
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
                  style: TextStyle(color: p.ink2, fontSize: 12),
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
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 36),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: p.subtle,
                borderRadius: BorderRadius.circular(12),
              ),
              alignment: Alignment.center,
              child: Icon(icon, size: 24, color: p.ink2),
            ),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: p.ink,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (subtitle != null && subtitle!.isNotEmpty) ...[
              const SizedBox(height: 6),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Text(
                  subtitle!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: p.ink2, fontSize: 12.5, height: 1.5),
                ),
              ),
            ],
            if (action != null) ...[
              const SizedBox(height: 16),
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
          ThemeMode.light => (Icons.light_mode_outlined, '浅色模式（点击切换深色）'),
          ThemeMode.dark => (Icons.dark_mode_outlined, '深色模式（点击跟随系统）'),
          ThemeMode.system => (Icons.brightness_auto_outlined, '跟随系统（点击切换浅色）'),
        };
        return IconButton(
          tooltip: tooltip,
          icon: Icon(icon),
          onPressed: () => ManagerThemeController.instance.cycleMode(),
        );
      },
    );
  }
}

class ManagerActionTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final String subtitle;
  final Color? accent;
  final String? badge;
  final VoidCallback? onTap;

  const ManagerActionTile({
    super.key,
    required this.icon,
    required this.label,
    required this.subtitle,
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
        opacity: enabled ? 1.0 : 0.45,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: tint.withValues(alpha: p.isDark ? 0.18 : 0.11),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  alignment: Alignment.center,
                  child: Icon(icon, size: 20, color: tint),
                ),
                const Spacer(),
                if (badge != null && badge!.isNotEmpty)
                  ManagerStatusPill(label: badge!, color: tint)
                else if (enabled)
                  Icon(Icons.arrow_forward_ios_rounded, size: 13, color: p.ink3),
              ],
            ),
            const SizedBox(height: 10),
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
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: p.ink2, fontSize: 11.5),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
