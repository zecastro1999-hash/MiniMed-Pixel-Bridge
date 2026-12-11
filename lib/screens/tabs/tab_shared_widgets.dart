import 'package:flutter/material.dart';
import '../../theme/app_theme.dart';

String formatPtNumber(double value, int decimals) {
  return value.toStringAsFixed(decimals).replaceAll('.', ',');
}

class MetricTileData {
  final String label;
  final String value;
  final String? subtitle;
  final bool highlight;

  const MetricTileData({
    required this.label,
    required this.value,
    this.subtitle,
    this.highlight = false,
  });
}

class MetricGrid extends StatelessWidget {
  final List<MetricTileData> items;

  const MetricGrid({super.key, required this.items});

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;

    return LayoutBuilder(
      builder: (context, constraints) {
        final double tileWidth = ((constraints.maxWidth - 10) / 2).clamp(
          110.0,
          double.infinity,
        );
        return Wrap(
          spacing: 10,
          runSpacing: 10,
          children: items.map((item) {
            return SizedBox(
              width: tileWidth,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 13,
                ),
                decoration: BoxDecoration(
                  color: item.highlight ? p.cardHero : p.cardSubtle,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: item.highlight
                        ? p.accent.withValues(alpha: 0.35)
                        : p.borderSubtle,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.label,
                      style: tt.bodySmall,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      item.value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: tt.titleMedium!.copyWith(
                        fontSize: 17,
                        color: item.highlight ? p.accent : p.textPrimary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    if (item.subtitle != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        item.subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: tt.labelSmall!.copyWith(
                          fontSize: 10.5,
                          color: p.textMuted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          }).toList(),
        );
      },
    );
  }
}

class InfoLine extends StatelessWidget {
  final String label;
  final String value;
  final bool highlight;

  const InfoLine({
    super.key,
    required this.label,
    required this.value,
    this.highlight = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = AppPalette.of(context);
    final tt = Theme.of(context).textTheme;

    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: tt.bodyMedium,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          value,
          style: tt.labelLarge!.copyWith(
            color: highlight ? p.accent : p.textPrimary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}
