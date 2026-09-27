import 'package:flutter/material.dart';

class ScaleOnPress extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final double scaleTo;
  final Duration duration;

  const ScaleOnPress({
    super.key,
    required this.child,
    this.onTap,
    this.scaleTo = 0.97,
    this.duration = const Duration(milliseconds: 150),
  });

  @override
  State<ScaleOnPress> createState() => _ScaleOnPressState();
}

class _ScaleOnPressState extends State<ScaleOnPress> {
  bool _isPressed = false;

  void _handleTapDown(TapDownDetails details) {
    if (widget.onTap != null) {
      setState(() => _isPressed = true);
    }
  }

  void _handleTapUp(TapUpDetails details) {
    if (widget.onTap != null) {
      setState(() => _isPressed = false);
      // Give a tiny delay so the user sees the scale down before action triggers
      Future.delayed(const Duration(milliseconds: 50), () {
        if (mounted) widget.onTap!();
      });
    }
  }

  void _handleTapCancel() {
    if (widget.onTap != null && mounted) {
      setState(() => _isPressed = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTapDown: _handleTapDown,
      onTapUp: _handleTapUp,
      onTapCancel: _handleTapCancel,
      behavior: HitTestBehavior.opaque,
      child: AnimatedScale(
        scale: _isPressed ? widget.scaleTo : 1.0,
        // easeOutQuart gives a strong, snappy entry that slows down naturally
        curve: Curves.easeOutQuart,
        duration: widget.duration,
        child: widget.child,
      ),
    );
  }
}
