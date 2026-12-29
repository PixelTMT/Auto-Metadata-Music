import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:musicmeta_app/widgets/app_snack_bar.dart';

Widget _wrapWithApp(void Function(BuildContext context) onTap, {String label = 'Show'}) {
  return MaterialApp(
    theme: ThemeData(
      useMaterial3: true,
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        showCloseIcon: true,
        dismissDirection: DismissDirection.horizontal,
      ),
    ),
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: ElevatedButton(
            onPressed: () => onTap(context),
            child: Text(label),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('plain snackbar shows close icon and auto-dismisses after 2s', (tester) async {
    await tester.pumpWidget(
      _wrapWithApp((ctx) => showAppSnackBar(ctx, 'Saved')),
    );

    await tester.tap(find.text('Show'));
    await tester.pumpAndSettle();

    expect(find.text('Saved'), findsOneWidget);
    expect(find.byIcon(Icons.close), findsOneWidget);

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();

    expect(find.text('Saved'), findsNothing);
  });

  testWidgets('action snackbar auto-dismisses after 3s instead of persisting forever', (tester) async {
    await tester.pumpWidget(
      _wrapWithApp(
        (ctx) => showAppSnackBar(
          ctx,
          'Ignored file',
          action: SnackBarAction(label: 'Undo', onPressed: () {}),
        ),
      ),
    );

    await tester.tap(find.text('Show'));
    await tester.pumpAndSettle();

    expect(find.text('Ignored file'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);
    expect(find.byIcon(Icons.close), findsOneWidget);

    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    expect(find.text('Ignored file'), findsNothing);
  });

  testWidgets('consecutive calls replace current snackbar without queueing', (tester) async {
    var count = 0;
    await tester.pumpWidget(
      _wrapWithApp((ctx) {
        count++;
        showAppSnackBar(ctx, 'Notice $count');
      }),
    );

    await tester.tap(find.text('Show'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Show'));
    await tester.pumpAndSettle();

    expect(find.text('Notice 1'), findsNothing);
    expect(find.text('Notice 2'), findsOneWidget);

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();

    expect(find.text('Notice 2'), findsNothing);
  });
}
