import 'package:flutter/material.dart';

void showAppSnackBar(
  BuildContext context,
  String message, {
  SnackBarAction? action,
  Duration? duration,
}) {
  final effectiveDuration =
      duration ?? Duration(seconds: action != null ? 3 : 2);
  ScaffoldMessenger.of(context)
    ..clearSnackBars()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        action: action,
        duration: effectiveDuration,
        // Flutter defaults persist to (action != null), which keeps Undo bars open forever.
        persist: false,
      ),
    );
}
