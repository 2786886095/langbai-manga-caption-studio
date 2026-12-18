import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'models.dart';

abstract final class AppColors {
  static const ink = Color(0xff1d1b1c);
  static const pink = Color(0xffe94d72);
  static const pinkPressed = Color(0xffca385c);
  static const blush = Color(0xfffff0f3);
  static const paper = Color(0xfffbf8f6);
  static const panel = Color(0xfffffdfc);
  static const canvas = Color(0xffeee9e6);
  static const line = Color(0xffd8d0cd);
  static const muted = Color(0xff615957);
  static const success = Color(0xff2f9d68);
  static const warning = Color(0xffd24868);
}

/// Bundled `NotoSansSC-Variable.ttf` declares `OS/2 usWeightClass = 100` and
/// default `wght = 100` (Thin). Without explicit OpenType `wght` variations,
/// Skia/CanvasKit renders normal UI text as Thin (100) and applies synthetic
/// fake-bold to w600–w900 weights. Mapping requested weights directly to the
/// `wght` axis while keeping `fontWeight: FontWeight.w400` yields crisp,
/// balanced native strokes across every UI control.
/// Quantize requested UI weights onto just 3 native OpenType `wght` stops
/// (`480`, `600`, `660`) while keeping `fontWeight: FontWeight.w400`.
/// This keeps crisp visual hierarchy AND prevents 17MB `NotoSansSC-Variable.ttf`
/// from instantiating 13+ separate Skia/FreeType variable-font typefaces that
/// thrash CanvasKit's WebGL glyph atlas.
double appFontAxisWeight(FontWeight weight) => switch (weight) {
      FontWeight.w100 || FontWeight.w200 || FontWeight.w300 || FontWeight.w400 => 480,
      FontWeight.w500 || FontWeight.w600 => 600,
      FontWeight.w700 || FontWeight.w800 || FontWeight.w900 => 660,
      _ => 480,
    };

TextStyle? normalizeAppFontStyle(TextStyle? style) {
  if (style == null || style.fontVariations != null) return style;
  final family = style.fontFamily;
  if (family != null && family != 'Noto Sans SC') return style;
  final weight = style.fontWeight;
  if (weight == null) return style;
  return style.copyWith(
    fontWeight: FontWeight.w400,
    fontVariations: <FontVariation>[
      FontVariation('wght', appFontAxisWeight(weight)),
    ],
  );
}

TextStyle _uiStyle({
  double? fontSize,
  double? height,
  Color? color,
  double wght = 480,
}) =>
    TextStyle(
      fontSize: fontSize,
      height: height,
      color: color,
      fontWeight: FontWeight.w400,
      fontVariations: <FontVariation>[FontVariation('wght', wght)],
    );

class SmoothCollapse extends StatefulWidget {
  const SmoothCollapse({
    super.key,
    required this.expanded,
    this.child,
    this.childBuilder,
    this.duration = const Duration(milliseconds: 280),
    this.reverseDuration = const Duration(milliseconds: 220),
    this.curve = Curves.easeOutCubic,
    this.reverseCurve = Curves.easeInOutCubic,
  }) : assert(child != null || childBuilder != null);

  final bool expanded;
  final Widget? child;
  final WidgetBuilder? childBuilder;
  final Duration duration;
  final Duration reverseDuration;
  final Curve curve;
  final Curve reverseCurve;

  @override
  State<SmoothCollapse> createState() => _SmoothCollapseState();
}

class _SmoothCollapseState extends State<SmoothCollapse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
    reverseDuration: widget.reverseDuration,
    animationBehavior: AnimationBehavior.preserve,
    value: widget.expanded ? 1.0 : 0.0,
  );
  late final CurvedAnimation _sizeAnimation = CurvedAnimation(
    parent: _controller,
    curve: widget.curve,
    reverseCurve: widget.reverseCurve,
  );
  late final Animation<Offset> _slideAnimation = Tween<Offset>(
    begin: const Offset(0, -0.045),
    end: Offset.zero,
  ).animate(_sizeAnimation);

  @override
  void initState() {
    super.initState();
    _controller.addStatusListener(_handleStatus);
  }

  void _handleStatus(AnimationStatus status) {
    if ((status == AnimationStatus.dismissed ||
            status == AnimationStatus.completed) &&
        mounted) {
      setState(() {});
    }
  }

  @override
  void didUpdateWidget(covariant SmoothCollapse oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.expanded != oldWidget.expanded) {
      if (widget.expanded) {
        _controller.forward();
      } else {
        _controller.reverse();
      }
    }
  }

  @override
  void dispose() {
    _controller.removeStatusListener(_handleStatus);
    _sizeAnimation.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.expanded && _controller.isDismissed) {
      return const SizedBox.shrink();
    }
    final content = widget.childBuilder != null
        ? widget.childBuilder!(context)
        : widget.child!;
    if (widget.expanded && _controller.isCompleted) {
      return content;
    }
    return ClipRect(
      child: SizeTransition(
        sizeFactor: _sizeAnimation,
        alignment: Alignment.topCenter,
        child: SlideTransition(
          position: _slideAnimation,
          child: RepaintBoundary(child: content),
        ),
      ),
    );
  }
}

class SmoothChevron extends StatefulWidget {
  const SmoothChevron({
    super.key,
    required this.expanded,
    this.size = 18,
    this.color = AppColors.muted,
    this.expandedColor = AppColors.pink,
    this.duration = const Duration(milliseconds: 240),
  });

  final bool expanded;
  final double size;
  final Color color;
  final Color expandedColor;
  final Duration duration;

  @override
  State<SmoothChevron> createState() => _SmoothChevronState();
}

class _SmoothChevronState extends State<SmoothChevron>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
    animationBehavior: AnimationBehavior.preserve,
    value: widget.expanded ? 1.0 : 0.0,
  );
  late final CurvedAnimation _curved = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInOutCubic,
  );

  @override
  void didUpdateWidget(covariant SmoothChevron oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.expanded != oldWidget.expanded) {
      if (widget.expanded) {
        _controller.forward();
      } else {
        _controller.reverse();
      }
    }
  }

  @override
  void dispose() {
    _curved.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: AnimatedBuilder(
          animation: _curved,
          builder: (context, _) => Transform.rotate(
            angle: _curved.value * math.pi,
            child: Icon(
              Icons.keyboard_arrow_down,
              size: widget.size,
              color: Color.lerp(
                widget.color,
                widget.expandedColor,
                _curved.value,
              ),
            ),
          ),
        ),
      );
}

class AnimatedAccordionCard extends StatefulWidget {
  const AnimatedAccordionCard({
    super.key,
    required this.icon,
    this.iconColor = AppColors.pink,
    required this.title,
    this.summary,
    this.summaryTrailing,
    required this.expanded,
    required this.onToggle,
    this.child,
    this.childBuilder,
  }) : assert(child != null || childBuilder != null);

  final IconData icon;
  final Color iconColor;
  final Widget title;
  final String? summary;
  final Widget? summaryTrailing;
  final bool expanded;
  final VoidCallback onToggle;
  final Widget? child;
  final WidgetBuilder? childBuilder;

  @override
  State<AnimatedAccordionCard> createState() => _AnimatedAccordionCardState();
}

class _AnimatedAccordionCardState extends State<AnimatedAccordionCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _expandController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
    reverseDuration: const Duration(milliseconds: 190),
    animationBehavior: AnimationBehavior.preserve,
    value: widget.expanded ? 1.0 : 0.0,
  );
  late final CurvedAnimation _expandCurve = CurvedAnimation(
    parent: _expandController,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInOutCubic,
  );

  @override
  void didUpdateWidget(covariant AnimatedAccordionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.expanded != oldWidget.expanded) {
      if (widget.expanded) {
        _expandController.forward();
      } else {
        _expandController.reverse();
      }
    }
  }

  @override
  void dispose() {
    _expandCurve.dispose();
    _expandController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final collapsibleBody = SmoothCollapse(
      expanded: widget.expanded,
      childBuilder: (context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 9, 10, 10),
            child: widget.childBuilder != null
                ? widget.childBuilder!(context)
                : widget.child!,
          ),
        ],
      ),
    );
    final headerContent = Row(
      children: [
        Icon(widget.icon, size: 15.5, color: widget.iconColor),
        const SizedBox(width: 6),
        widget.title,
        const SizedBox(width: 8),
        if (widget.summary != null && widget.summary!.isNotEmpty)
          Expanded(
            child: Text(
              widget.summary!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
              style: const TextStyle(
                fontSize: 11.5,
                color: AppColors.muted,
                fontWeight: FontWeight.w400,
                fontVariations: [FontVariation('wght', 480)],
              ),
            ),
          )
        else
          const Spacer(),
        if (widget.summaryTrailing != null) ...[
          const SizedBox(width: 5),
          widget.summaryTrailing!,
        ],
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: AnimatedBuilder(
        animation: _expandCurve,
        builder: (context, body) {
          final open = _expandCurve.value;
          final borderColor = Color.lerp(
            AppColors.line,
            AppColors.pink.withValues(alpha: .44),
            open,
          )!;
          final headerBg = Color.lerp(
            Colors.white,
            AppColors.blush.withValues(alpha: .46),
            open,
          )!;
          final headerRadius = open > 0.02
              ? const BorderRadius.vertical(top: Radius.circular(9))
              : BorderRadius.circular(9);
          return DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: borderColor),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: headerBg,
                    borderRadius: headerRadius,
                  ),
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      borderRadius: headerRadius,
                      hoverColor: AppColors.blush.withValues(alpha: .36),
                      highlightColor: AppColors.pink.withValues(alpha: .08),
                      splashColor: AppColors.pink.withValues(alpha: .10),
                      onTap: widget.onToggle,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 9.5,
                        ),
                        child: Row(
                          children: [
                            Expanded(child: headerContent),
                            const SizedBox(width: 4),
                            Transform.rotate(
                              angle: open * math.pi,
                              child: Icon(
                                Icons.keyboard_arrow_down,
                                size: 19,
                                color: Color.lerp(
                                  AppColors.muted,
                                  AppColors.pink,
                                  open,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                body!,
              ],
            ),
          );
        },
        child: collapsibleBody,
      ),
    );
  }
}

class _InstantPageTransitionsBuilder extends PageTransitionsBuilder {
  const _InstantPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) =>
      child;
}

ThemeData buildAppTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: AppColors.pink,
    brightness: Brightness.light,
    surface: AppColors.panel,
  ).copyWith(
    primary: AppColors.pink,
    onPrimary: Colors.white,
    secondary: AppColors.ink,
    outline: AppColors.line,
  );
  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.light,
    colorScheme: scheme,
    scaffoldBackgroundColor: AppColors.paper,
    fontFamily: defaultBubbleFontFamily,
    fontFamilyFallback: appUiFontFamilyFallback,
    dividerColor: AppColors.line,
    splashFactory: InkRipple.splashFactory,
    splashColor: AppColors.pink.withOpacity(.12),
    highlightColor: AppColors.pink.withOpacity(.07),
    hoverColor: AppColors.pink.withOpacity(.05),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: _InstantPageTransitionsBuilder(),
        TargetPlatform.iOS: _InstantPageTransitionsBuilder(),
        TargetPlatform.macOS: _InstantPageTransitionsBuilder(),
        TargetPlatform.windows: _InstantPageTransitionsBuilder(),
        TargetPlatform.linux: _InstantPageTransitionsBuilder(),
      },
    ),
    textTheme: TextTheme(
      displayLarge: _uiStyle(fontSize: 32, color: AppColors.ink, wght: 660),
      displayMedium: _uiStyle(fontSize: 28, color: AppColors.ink, wght: 660),
      displaySmall: _uiStyle(fontSize: 24, color: AppColors.ink, wght: 660),
      headlineLarge: _uiStyle(fontSize: 24, color: AppColors.ink, wght: 660),
      headlineMedium: _uiStyle(fontSize: 21, color: AppColors.ink, wght: 660),
      headlineSmall: _uiStyle(fontSize: 18, color: AppColors.ink, wght: 660),
      titleLarge: _uiStyle(fontSize: 20, color: AppColors.ink, wght: 660),
      titleMedium: _uiStyle(fontSize: 15, color: AppColors.ink, wght: 660),
      titleSmall: _uiStyle(fontSize: 13.5, color: AppColors.ink, wght: 600),
      bodyLarge: _uiStyle(fontSize: 14.5, height: 1.4, color: AppColors.ink, wght: 480),
      bodyMedium: _uiStyle(fontSize: 14, height: 1.4, color: AppColors.ink, wght: 480),
      bodySmall: _uiStyle(fontSize: 12, height: 1.35, color: AppColors.muted, wght: 480),
      labelLarge: _uiStyle(fontSize: 13.5, wght: 600),
      labelMedium: _uiStyle(fontSize: 12, wght: 600),
      labelSmall: _uiStyle(fontSize: 11, wght: 480),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.disabled)
              ? AppColors.line
              : states.contains(WidgetState.pressed)
                  ? AppColors.pinkPressed
                  : AppColors.pink,
        ),
        foregroundColor: const WidgetStatePropertyAll(Colors.white),
        elevation: const WidgetStatePropertyAll(0),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: ButtonStyle(
        foregroundColor: const WidgetStatePropertyAll(AppColors.ink),
        side: const WidgetStatePropertyAll(BorderSide(color: AppColors.line)),
        elevation: const WidgetStatePropertyAll(0),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white,
      isDense: true,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: AppColors.line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: AppColors.line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: AppColors.pink, width: 1.5),
      ),
    ),
  );
}
