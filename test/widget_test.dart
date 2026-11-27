import 'package:flutter_test/flutter_test.dart';
import 'package:http_manager/main.dart';

void main() {
  testWidgets('HTTP Manager home page renders', (WidgetTester tester) async {
    await tester.pumpWidget(const HttpManagerApp());
    await tester.pump();

    expect(find.text('HTTP Manager'), findsOneWidget);
    expect(find.byTooltip('Scan Wi-Fi for http_server'), findsOneWidget);
  });
}
