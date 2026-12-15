import 'package:flutter/material.dart';
import '../services/theme_color_service.dart';

class NeumorphicBox extends StatelessWidget {
  final Widget? child;
  final double? width;
  final double? height;
  final double borderRadius;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final bool isCircle;
  final bool hasGlow;
  final Color? glowColor;
  final Color? overrideColor;
  final VoidCallback? onTap;

  const NeumorphicBox({
    super.key,
    this.child,
    this.width,
    this.height,
    this.borderRadius = 20,
    this.padding,
    this.margin,
    this.isCircle = false,
    this.hasGlow = false,
    this.glowColor,
    this.overrideColor,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: ThemeColorService(),
      builder: (context, _) {
        final p = ThemeColorService().palette;
        final baseColor = overrideColor ?? p.surface;

        final decoration = BoxDecoration(
          color: baseColor,
          shape: isCircle ? BoxShape.circle : BoxShape.rectangle,
          borderRadius: isCircle ? null : BorderRadius.circular(borderRadius),
          boxShadow: [
            BoxShadow(
              color: p.isDark ? Colors.black.withOpacity(0.32) : p.shadowDark.withOpacity(0.35),
              offset: const Offset(0, 6),
              blurRadius: 16,
              spreadRadius: -4,
            ),
            if (hasGlow)
              BoxShadow(
                color: (glowColor ?? p.glow).withOpacity(0.28),
                offset: const Offset(0, 4),
                blurRadius: 16,
                spreadRadius: 0,
              ),
          ],
          border: Border.all(
            color: hasGlow
                ? p.primary.withOpacity(0.45)
                : (p.isDark
                    ? Colors.white.withOpacity(0.09)
                    : Colors.black.withOpacity(0.08)),
            width: 1.0,
          ),
        );

        Widget box = Container(
          width: width,
          height: height,
          padding: padding,
          margin: margin,
          decoration: decoration,
          child: child,
        );

        if (onTap != null) {
          return GestureDetector(
            onTap: onTap,
            behavior: HitTestBehavior.opaque,
            child: box,
          );
        }

        return box;
      },
    );
  }
}
