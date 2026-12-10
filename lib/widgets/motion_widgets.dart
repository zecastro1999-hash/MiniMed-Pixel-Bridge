import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../theme/app_theme.dart';

/// Smooth staggered entrance animation backed by compositor transitions
/// (`FadeTransition` + `SlideTransition` + gentle `ScaleTransition`) for 120 Hz fluidity.
class AnimatedSectionEntrance extends StatefulWidget {
  final Widget child;
  final int delayMs;
  final Duration duration;
  final double slideOffsetY;

  const AnimatedSectionEntrance({
    super.key,
    required this.child,
    this.delayMs = 0,
    this.duration = const Duration(milliseconds: 420),
    this.slideOffsetY = 0.04,
  });

  @override
  State<AnimatedSectionEntrance> createState() =>
      _AnimatedSectionEntranceState();
}

class _AnimatedSectionEntranceState extends State<AnimatedSectionEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _opacity;
  late final Animation<Offset> _slide;
  late final Animation<double> _scale;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.duration);
    final curved = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutQuart,
    );
    _opacity = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(
        parent: _controller,
        curve: const Interval(0.0, 0.72, curve: Curves.easeOut),
      ),
    );
    _slide = Tween<Offset>(
      begin: Offset(0, widget.slideOffsetY),
      end: Offset.zero,
    ).animate(curved);
    _scale = Tween<double>(begin: 0.968, end: 1.0).animate(curved);

    if (widget.delayMs <= 0) {
      _controller.forward();
    } else {
      Future<void>.delayed(Duration(milliseconds: widget.delayMs), () {
        if (mounted) _controller.forward();
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _opacity,
      child: SlideTransition(
        position: _slide,
        child: ScaleTransition(
          scale: _scale,
          child: widget.child,
        ),
      ),
    );
  }
}

/// Smoothly interpolates numeric glucose/percentage values with `tabularFigures`
/// so updating counters never cause horizontal layout jitter.
class AnimatedMetricNumber extends StatelessWidget {
  final double? value;
  final int decimals;
  final String placeholder;
  final String suffix;
  final String prefix;
  final TextStyle style;
  final Duration duration;

  const AnimatedMetricNumber({
    super.key,
    required this.value,
    this.decimals = 0,
    this.placeholder = '--',
    this.suffix = '',
    this.prefix = '',
    required this.style,
    this.duration = const Duration(milliseconds: 520),
  });

  String _format(double v) {
    final text = decimals == 0
        ? v.round().toString()
        : v.toStringAsFixed(decimals).replaceAll('.', ',');
    return '$prefix$text$suffix';
  }

  @override
  Widget build(BuildContext context) {
    final effectiveStyle = style.copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    if (value == null) {
      return AnimatedSwitcher(
        duration: const Duration(milliseconds: 260),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        child: Text(
          '$placeholder$suffix',
          key: ValueKey<String>('empty_$placeholder$suffix'),
          style: effectiveStyle,
        ),
      );
    }

    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: value!),
      duration: duration,
      curve: Curves.easeOutQuart,
      builder: (context, animatedValue, _) {
        return Text(
          _format(animatedValue),
          style: effectiveStyle,
        );
      },
    );
  }
}

/// Elevated rounded surface with subtle hairline Material 3 border, optional
/// ambient glow shadow, and responsive spring press feedback.
class TactileCard extends StatefulWidget {
  final Widget child;
  final Color? color;
  final Color? borderColor;
  final Color? glowColor;
  final double borderRadius;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  const TactileCard({
    super.key,
    required this.child,
    this.color,
    this.borderColor,
    this.glowColor,
    this.borderRadius = 26,
    this.padding = const EdgeInsets.all(20),
    this.onTap,
  });

  @override
  State<TactileCard> createState() => _TactileCardState();
}

class _TactileCardState extends State<TactileCard> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final bgColor = widget.color ?? p.cardPrimary;
    final stroke = widget.borderColor ?? p.borderSubtle;
    final radius = BorderRadius.circular(widget.borderRadius);

    final content = AnimatedContainer(
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: radius,
        border: Border.all(color: stroke, width: 1),
        boxShadow: widget.glowColor != null
            ? [
                BoxShadow(
                  color: widget.glowColor!.withValues(alpha: 0.16),
                  blurRadius: 24,
                  spreadRadius: -6,
                  offset: const Offset(0, 8),
                ),
              ]
            : null,
      ),
      child: widget.onTap == null
          ? Padding(padding: widget.padding, child: widget.child)
          : Material(
              type: MaterialType.transparency,
              borderRadius: radius,
              child: InkWell(
                borderRadius: radius,
                onTap: () {
                  HapticFeedback.lightImpact();
                  widget.onTap?.call();
                },
                onHighlightChanged: (active) {
                  if (_pressed != active) {
                    setState(() => _pressed = active);
                  }
                },
                child: Padding(padding: widget.padding, child: widget.child),
              ),
            ),
    );

    if (widget.onTap == null) return content;

    return AnimatedScale(
      scale: _pressed ? 0.978 : 1.0,
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOutCubic,
      child: content,
    );
  }
}

/// Smooth animated segmented pill selector (e.g. `3h | 6h | 12h | 24h`, `24h | 7d | 14d`)
/// with tactile haptic selection and fluid color/scale transitions.
class AnimatedPillSelector<T> extends StatelessWidget {
  final List<T> options;
  final T selected;
  final String Function(T option) labelBuilder;
  final ValueChanged<T> onSelected;
  final bool expandEqually;

  const AnimatedPillSelector({
    super.key,
    required this.options,
    required this.selected,
    required this.labelBuilder,
    required this.onSelected,
    this.expandEqually = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: p.cardSubtle,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: p.borderSubtle),
      ),
      child: Row(
        mainAxisSize: expandEqually ? MainAxisSize.max : MainAxisSize.min,
        children: options.map((opt) {
          final isSelected = opt == selected;
          final pill = GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (!isSelected) {
                HapticFeedback.selectionClick();
                onSelected(opt);
              }
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 34, minWidth: 38),
              child: AnimatedScale(
                scale: isSelected ? 1.0 : 0.96,
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutBack,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 240),
                  curve: Curves.easeOutCubic,
                  padding: EdgeInsets.symmetric(
                    horizontal: expandEqually ? 8 : 10,
                    vertical: 7,
                  ),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: isSelected ? p.accent : Colors.transparent,
                    borderRadius: BorderRadius.circular(14),
                    boxShadow: isSelected
                        ? [
                            BoxShadow(
                              color: p.accent.withValues(alpha: 0.28),
                              blurRadius: 10,
                              offset: const Offset(0, 2),
                            ),
                          ]
                        : null,
                  ),
                  child: AnimatedDefaultTextStyle(
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeOutCubic,
                    style: tt.labelMedium!.copyWith(
                      fontSize: 12,
                      fontWeight:
                          isSelected ? FontWeight.w600 : FontWeight.w500,
                      color: isSelected ? p.onAccent : p.textSecondary,
                    ),
                    child: Text(labelBuilder(opt)),
                  ),
                ),
              ),
            ),
          );
          return expandEqually ? Expanded(child: pill) : pill;
        }).toList(),
      ),
    );
  }
}

/// Live pulsing beacon dot with expanding radial halo for fresh telemetry.
class LivePulseIndicator extends StatefulWidget {
  final Color color;
  final bool pulse;
  final double size;

  const LivePulseIndicator({
    super.key,
    required this.color,
    this.pulse = true,
    this.size = 8,
  });

  @override
  State<LivePulseIndicator> createState() => _LivePulseIndicatorState();
}

class _LivePulseIndicatorState extends State<LivePulseIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    );
    if (widget.pulse) _ctrl.repeat();
  }

  @override
  void didUpdateWidget(covariant LivePulseIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.pulse && !_ctrl.isAnimating) {
      _ctrl.repeat();
    } else if (!widget.pulse && _ctrl.isAnimating) {
      _ctrl.stop();
      _ctrl.value = 0;
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final outerSize = widget.size * 2.2;
    return SizedBox(
      width: outerSize,
      height: outerSize,
      child: Center(
        child: Stack(
          alignment: Alignment.center,
          children: [
            if (widget.pulse)
              AnimatedBuilder(
                animation: _ctrl,
                builder: (context, _) {
                  final t = Curves.easeOutCubic.transform(_ctrl.value);
                  return Transform.scale(
                    scale: 0.75 + t * 1.45,
                    child: Container(
                      width: widget.size,
                      height: widget.size,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: widget.color.withValues(alpha: (1.0 - t) * 0.48),
                      ),
                    ),
                  );
                },
              ),
            Container(
              width: widget.size,
              height: widget.size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: widget.color,
                boxShadow: widget.pulse
                    ? [
                        BoxShadow(
                          color: widget.color.withValues(alpha: 0.45),
                          blurRadius: 6,
                        ),
                      ]
                    : null,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Gently animated trend arrow badge that subtly floats along the glucose trend direction.
class AnimatedTrendBadge extends StatefulWidget {
  final String arrow;
  final String trendCode;
  final Color? tintColor;

  const AnimatedTrendBadge({
    super.key,
    required this.arrow,
    required this.trendCode,
    this.tintColor,
  });

  @override
  State<AnimatedTrendBadge> createState() => _AnimatedTrendBadgeState();
}

class _AnimatedTrendBadgeState extends State<AnimatedTrendBadge>
    with SingleTickerProviderStateMixin {
  late final AnimationController _floatCtrl;

  @override
  void initState() {
    super.initState();
    _floatCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1700),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _floatCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final color = widget.tintColor ?? p.accent;
    final upper = widget.trendCode.toUpperCase();
    final double dy = upper.contains('UP')
        ? -2.8
        : (upper.contains('DOWN') ? 2.8 : 0.0);
    final double dx = dy == 0.0 ? 1.8 : 0.0;

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 300),
      switchInCurve: Curves.easeOutBack,
      transitionBuilder: (child, anim) {
        return FadeTransition(
          opacity: anim,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.84, end: 1.0).animate(anim),
            child: child,
          ),
        );
      },
      child: Container(
        key: ValueKey('${widget.arrow}_${widget.trendCode}'),
        padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
        decoration: BoxDecoration(
          color: p.cardSubtle.withValues(alpha: 0.78),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withValues(alpha: 0.32)),
          boxShadow: [
            BoxShadow(
              color: color.withValues(alpha: 0.14),
              blurRadius: 14,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: AnimatedBuilder(
          animation: _floatCtrl,
          builder: (context, child) {
            final wave = Curves.easeInOutSine.transform(_floatCtrl.value);
            final factor = (wave - 0.5) * 2.0;
            return Transform.translate(
              offset: Offset(dx * factor, dy * factor),
              child: child,
            );
          },
          child: Text(
            widget.arrow,
            style: TextStyle(
              fontSize: 26,
              height: 1.0,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ),
      ),
    );
  }
}

/// Continuously rotating icon wrapper for active sync feedback.
class SpinningSyncIcon extends StatefulWidget {
  final bool spinning;
  final Color color;

  const SpinningSyncIcon({
    super.key,
    required this.spinning,
    required this.color,
  });

  @override
  State<SpinningSyncIcon> createState() => _SpinningSyncIconState();
}

class _SpinningSyncIconState extends State<SpinningSyncIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 950),
    );
    if (widget.spinning) _ctrl.repeat();
  }

  @override
  void didUpdateWidget(covariant SpinningSyncIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.spinning && !_ctrl.isAnimating) {
      _ctrl.repeat();
    } else if (!widget.spinning && _ctrl.isAnimating) {
      _ctrl.animateTo(1.0, duration: const Duration(milliseconds: 280)).then((_) {
        if (mounted && !widget.spinning) _ctrl.reset();
      });
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RotationTransition(
      turns: Tween<double>(begin: 0.0, end: -1.0).animate(_ctrl),
      child: Icon(Icons.sync_rounded, color: widget.color),
    );
  }
}

/// Sleek animated shimmer ribbon displayed while background sync refreshes live data
/// after instant cache boot.
class AnimatedSyncShimmerBar extends StatefulWidget {
  final bool active;

  const AnimatedSyncShimmerBar({super.key, required this.active});

  @override
  State<AnimatedSyncShimmerBar> createState() => _AnimatedSyncShimmerBarState();
}

class _AnimatedSyncShimmerBarState extends State<AnimatedSyncShimmerBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
    if (widget.active) _ctrl.repeat();
  }

  @override
  void didUpdateWidget(covariant AnimatedSyncShimmerBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !_ctrl.isAnimating) {
      _ctrl.repeat();
    } else if (!widget.active && _ctrl.isAnimating) {
      _ctrl.stop();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      height: widget.active ? 3.5 : 0,
      width: double.infinity,
      clipBehavior: Clip.hardEdge,
      decoration: const BoxDecoration(),
      child: widget.active
          ? AnimatedBuilder(
              animation: _ctrl,
              builder: (context, _) {
                final x = _ctrl.value * 2.4 - 0.7;
                return Container(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment(x - 0.55, 0),
                      end: Alignment(x + 0.55, 0),
                      colors: [
                        p.accent.withValues(alpha: 0.06),
                        p.accent.withValues(alpha: 0.92),
                        p.chartLine.withValues(alpha: 0.95),
                        p.accent.withValues(alpha: 0.06),
                      ],
                    ),
                  ),
                );
              },
            )
          : const SizedBox.shrink(),
    );
  }
}

/// Smoothly interpolates TBR/TIR/TAR horizontal bar segments whenever switching windows.
class AnimatedTirRangeBar extends StatefulWidget {
  final double? tbr;
  final double? tir;
  final double? tar;

  const AnimatedTirRangeBar({
    super.key,
    required this.tbr,
    required this.tir,
    required this.tar,
  });

  @override
  State<AnimatedTirRangeBar> createState() => _AnimatedTirRangeBarState();
}

class _AnimatedTirRangeBarState extends State<AnimatedTirRangeBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  double _fromTbr = 0;
  double _fromTir = 0;
  double _fromTar = 0;
  double _toTbr = 0;
  double _toTir = 0;
  double _toTar = 0;

  @override
  void initState() {
    super.initState();
    _toTbr = widget.tbr ?? 0;
    _toTir = widget.tir ?? 0;
    _toTar = widget.tar ?? 0;
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 620),
    )..forward();
  }

  @override
  void didUpdateWidget(covariant AnimatedTirRangeBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextTbr = widget.tbr ?? 0;
    final nextTir = widget.tir ?? 0;
    final nextTar = widget.tar ?? 0;
    if ((nextTbr - _toTbr).abs() > 0.05 ||
        (nextTir - _toTir).abs() > 0.05 ||
        (nextTar - _toTar).abs() > 0.05) {
      final t = Curves.easeOutCubic.transform(_ctrl.value);
      _fromTbr = _fromTbr + (_toTbr - _fromTbr) * t;
      _fromTir = _fromTir + (_toTir - _fromTir) * t;
      _fromTar = _fromTar + (_toTar - _fromTar) * t;
      _toTbr = nextTbr;
      _toTir = nextTir;
      _toTar = nextTar;
      _ctrl
        ..reset()
        ..forward();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    if (widget.tbr == null || widget.tir == null || widget.tar == null) {
      return Container(
        height: 14,
        decoration: BoxDecoration(
          color: p.inRangeTrack,
          borderRadius: BorderRadius.circular(10),
        ),
      );
    }

    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        final t = Curves.easeOutQuart.transform(_ctrl.value);
        final curTbr = _fromTbr + (_toTbr - _fromTbr) * t;
        final curTir = _fromTir + (_toTir - _fromTir) * t;
        final curTar = _fromTar + (_toTar - _fromTar) * t;

        final tbrFlex = (curTbr * 10).round().clamp(0, 1000);
        final tirFlex = (curTir * 10).round().clamp(0, 1000);
        final tarFlex = (curTar * 10).round().clamp(0, 1000);
        final remainder = (1000 - (tbrFlex + tirFlex + tarFlex)).clamp(0, 1000);

        return ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: Container(
            height: 14,
            color: p.inRangeTrack,
            child: Row(
              children: [
                if (tbrFlex > 0)
                  Expanded(
                    flex: tbrFlex,
                    child: Container(color: p.hypoAlert),
                  ),
                if (tirFlex > 0)
                  Expanded(
                    flex: tirFlex,
                    child: Container(color: p.inRangeColor),
                  ),
                if (tarFlex > 0)
                  Expanded(
                    flex: tarFlex,
                    child: Container(color: p.hyperAlert),
                  ),
                if (remainder > 0)
                  Expanded(
                    flex: remainder,
                    child: const SizedBox.shrink(),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Collapsible section with smooth height & chevron rotation animation.
class ExpandableSectionCard extends StatelessWidget {
  final String title;
  final String? subtitle;
  final bool expanded;
  final ValueChanged<bool> onChanged;
  final Widget child;

  const ExpandableSectionCard({
    super.key,
    required this.title,
    this.subtitle,
    required this.expanded,
    required this.onChanged,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;

    return TactileCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(26),
            onTap: () {
              HapticFeedback.selectionClick();
              onChanged(!expanded);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: tt.titleMedium),
                        if (subtitle != null) ...[
                          const SizedBox(height: 2),
                          Text(subtitle!, style: tt.bodySmall),
                        ],
                      ],
                    ),
                  ),
                  AnimatedRotation(
                    turns: expanded ? 0.5 : 0.0,
                    duration: const Duration(milliseconds: 260),
                    curve: Curves.easeOutBack,
                    child: Icon(
                      Icons.keyboard_arrow_down_rounded,
                      color: expanded ? p.accent : p.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
          AnimatedCrossFade(
            firstChild: const SizedBox(width: double.infinity, height: 0),
            secondChild: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: child,
            ),
            crossFadeState: expanded
                ? CrossFadeState.showSecond
                : CrossFadeState.showFirst,
            duration: const Duration(milliseconds: 280),
            sizeCurve: Curves.easeOutQuart,
            firstCurve: Curves.easeOut,
            secondCurve: Curves.easeOutQuart,
          ),
        ],
      ),
    );
  }
}

/// Lush animated loading screen with diagonal shimmer sweep, pulsing MiniMed
/// emblem ripples, and animated waveform curve while booting.
class DashboardSkeletonView extends StatefulWidget {
  const DashboardSkeletonView({super.key});

  @override
  State<DashboardSkeletonView> createState() => _DashboardSkeletonViewState();
}

class _DashboardSkeletonViewState extends State<DashboardSkeletonView>
    with TickerProviderStateMixin {
  late final AnimationController _shimmerCtrl;
  late final AnimationController _rippleCtrl;

  @override
  void initState() {
    super.initState();
    _shimmerCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1450),
    )..repeat();
    _rippleCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1900),
    )..repeat();
  }

  @override
  void dispose() {
    _shimmerCtrl.dispose();
    _rippleCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;

    return AnimatedBuilder(
      animation: Listenable.merge([_shimmerCtrl, _rippleCtrl]),
      builder: (context, _) {
        final sweep = _shimmerCtrl.value * 2.6 - 1.3;
        final wavePhase = _rippleCtrl.value * 2 * math.pi;

        return ListView(
          physics: const NeverScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          children: [
            // Animated Loading Hero Header with expanding concentric rings
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
              decoration: BoxDecoration(
                color: p.cardHero,
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: p.accent.withValues(alpha: 0.24)),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 56,
                    height: 56,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        for (int ring = 0; ring < 2; ring++)
                          Builder(
                            builder: (_) {
                              final t = (_rippleCtrl.value + ring * 0.5) % 1.0;
                              final eased = Curves.easeOutCubic.transform(t);
                              return Transform.scale(
                                scale: 0.65 + eased * 0.95,
                                child: Container(
                                  width: 36,
                                  height: 36,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: p.accent.withValues(
                                        alpha: (1.0 - eased) * 0.55,
                                      ),
                                      width: 2,
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        Transform.scale(
                          scale: 0.96 + 0.06 * math.sin(wavePhase),
                          child: Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: p.cardSubtle,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: p.accent.withValues(alpha: 0.4),
                              ),
                            ),
                            child: Icon(
                              Icons.water_drop_rounded,
                              color: p.accent,
                              size: 20,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'A sincronizar MiniMed 780G',
                          style: tt.titleMedium!.copyWith(color: p.textPrimary),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'A preparar glicemia, curva e métricas...',
                          style: tt.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            _ShimmerSkeletonCard(
              height: 152,
              sweep: sweep,
              delayOffset: 0.0,
              showWave: false,
              wavePhase: wavePhase,
            ),
            const SizedBox(height: 14),
            _ShimmerSkeletonCard(
              height: 224,
              sweep: sweep,
              delayOffset: 0.22,
              showWave: true,
              wavePhase: wavePhase,
            ),
            const SizedBox(height: 14),
            _ShimmerSkeletonCard(
              height: 118,
              sweep: sweep,
              delayOffset: 0.44,
              showWave: false,
              wavePhase: wavePhase,
            ),
          ],
        );
      },
    );
  }
}

class _ShimmerSkeletonCard extends StatelessWidget {
  final double height;
  final double sweep;
  final double delayOffset;
  final bool showWave;
  final double wavePhase;

  const _ShimmerSkeletonCard({
    required this.height,
    required this.sweep,
    required this.delayOffset,
    required this.showWave,
    required this.wavePhase,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final shifted = sweep - delayOffset;

    return Container(
      height: height,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: p.borderSubtle),
        gradient: LinearGradient(
          begin: Alignment(shifted - 0.8, -0.4),
          end: Alignment(shifted + 0.8, 0.4),
          colors: [
            p.cardPrimary,
            Color.alphaBlend(p.accent.withValues(alpha: 0.09), p.cardPrimary),
            p.cardPrimary,
          ],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 116,
            height: 12,
            decoration: BoxDecoration(
              color: p.cardSubtle,
              borderRadius: BorderRadius.circular(8),
            ),
          ),
          const SizedBox(height: 14),
          if (showWave)
            Expanded(
              child: CustomPaint(
                size: Size.infinite,
                painter: _LoadingWavePainter(
                  phase: wavePhase,
                  lineColor: p.chartLine.withValues(alpha: 0.55),
                  fillColor: p.chartFillTop.withValues(alpha: 0.3),
                ),
              ),
            )
          else ...[
            Container(
              width: 168,
              height: 30,
              decoration: BoxDecoration(
                color: p.cardSubtle,
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            const Spacer(),
            Container(
              width: 220,
              height: 10,
              decoration: BoxDecoration(
                color: p.cardSubtle,
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _LoadingWavePainter extends CustomPainter {
  final double phase;
  final Color lineColor;
  final Color fillColor;

  const _LoadingWavePainter({
    required this.phase,
    required this.lineColor,
    required this.fillColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    final path = Path();
    final midY = size.height * 0.52;
    final amp = size.height * 0.18;
    const steps = 40;
    for (int i = 0; i <= steps; i++) {
      final frac = i / steps;
      final x = frac * size.width;
      final y = midY +
          math.sin(frac * math.pi * 2.5 - phase) * amp +
          math.cos(frac * math.pi * 1.4 + phase * 0.6) * (amp * 0.35);
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }

    final fillPath = Path.from(path)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height)
      ..close();

    final fillPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [fillColor, fillColor.withValues(alpha: 0.0)],
      ).createShader(Rect.fromLTWH(0, 0, size.width, size.height));
    canvas.drawPath(fillPath, fillPaint);

    final strokePaint = Paint()
      ..color = lineColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(path, strokePaint);
  }

  @override
  bool shouldRepaint(covariant _LoadingWavePainter oldDelegate) {
    return phase != oldDelegate.phase || lineColor != oldDelegate.lineColor;
  }
}
