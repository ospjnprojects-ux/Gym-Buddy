import 'package:flutter/material.dart';

/// Gym Buddy purple-to-blue brand (ADDENDUM H). Stops are deep enough that
/// white text on any part of the gradient keeps >= 4.5:1 contrast.
const brandPurple = Color(0xFF5B4BFF);
const brandViolet = Color(0xFF6D55F5);
const brandBlue = Color(0xFF2F6FE8);
const brandDeep = Color(0xFF3A2FC0); // text on white (buttons on the gradient)

const brandGradient = LinearGradient(
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
  colors: [brandPurple, brandViolet, brandBlue],
);

ThemeData appTheme(Brightness b) => ThemeData(
  colorScheme: ColorScheme.fromSeed(seedColor: brandPurple, brightness: b),
  // Haptics policy (ADDENDUM N): a long-press tooltip must not vibrate.
  tooltipTheme: const TooltipThemeData(enableFeedback: false),
  // Chip rows (0.8.0): the filled colour shows the choice; a checkmark would
  // cover the chip's own icon.
  chipTheme: const ChipThemeData(showCheckmark: false),
);

/// Rounded card filled with the brand gradient; content should be white.
class GradientCard extends StatelessWidget {
  const GradientCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.margin = EdgeInsets.zero,
    this.onTap,
  });
  final Widget child;
  final EdgeInsets padding, margin;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: margin,
    child: Material(
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: Ink(
        decoration: const BoxDecoration(gradient: brandGradient),
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: padding,
            child: DefaultTextStyle.merge(
              style: const TextStyle(color: Colors.white),
              child: IconTheme.merge(
                data: const IconThemeData(color: Colors.white),
                child: child,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
