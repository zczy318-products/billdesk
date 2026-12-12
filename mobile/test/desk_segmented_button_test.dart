import 'package:billdesk_mobile/desk_style.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('selected segment uses light text on the dark fill', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: deskTheme(),
        home: Scaffold(
          body: SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'a', label: Text('first')),
              ButtonSegment(value: 'b', label: Text('second')),
            ],
            selected: const {'b'},
            onSelectionChanged: (_) {},
          ),
        ),
      ),
    );
    Color textColor(String label) => tester
        .widget<RichText>(
          find
              .descendant(of: find.text(label), matching: find.byType(RichText))
              .first,
        )
        .text
        .style!
        .color!;
    expect(textColor('second'), onActionInk);
    expect(textColor('first'), ink);
  });
}
