import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// [rows] above a list that are out of sight until the list is pulled down
/// past its top, like WhatsApp's archived chats. Scrolling on puts them
/// away again.
class PullDownRows extends StatefulWidget {
  final List<Widget> rows;

  /// Nothing else to show: always there.
  final bool always;

  /// The list. It has to take a pull even when it is short
  /// ([AlwaysScrollableScrollPhysics]).
  final Widget child;

  const PullDownRows({
    super.key,
    required this.rows,
    this.always = false,
    required this.child,
  });

  @override
  State<PullDownRows> createState() => _PullDownRowsState();
}

class _PullDownRowsState extends State<PullDownRows> {
  bool _open = false;

  /// How far the finger has pulled past the top since it came down.
  double _pulled = 0;
  static const double _pullToOpen = 36;

  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0 || n.metrics.axis != Axis.vertical) return false;
    var away = false;
    if (n is ScrollStartNotification) {
      _pulled = 0;
    } else if (n is OverscrollNotification && n.dragDetails != null) {
      if (n.overscroll < 0) {
        _pulled -= n.overscroll;
      } else {
        // A list too short to scroll.
        away = n.metrics.maxScrollExtent <= n.metrics.minScrollExtent;
      }
    } else if (n is ScrollUpdateNotification && n.dragDetails != null) {
      final past = n.metrics.minScrollExtent - n.metrics.pixels;
      // iPhones move the list along with the finger.
      if (past > 0) _pulled = past;
      away = past < -24 && (n.scrollDelta ?? 0) > 0;
    }
    if (!_open && _pulled > _pullToOpen && widget.rows.isNotEmpty) {
      HapticFeedback.selectionClick();
      setState(() => _open = true);
    } else if (_open && away) {
      _pulled = 0;
      setState(() => _open = false);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: _open || widget.always ? widget.rows : const [],
          ),
        ),
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: _onScroll,
            child: widget.child,
          ),
        ),
      ],
    );
  }
}
