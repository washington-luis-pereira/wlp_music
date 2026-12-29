import 'package:flutter_test/flutter_test.dart';
import 'package:wlp_music/main.dart';

void main() {
  testWidgets('WLP Music inicia corretamente', (WidgetTester tester) async {
    await tester.pumpWidget(const WlpMusicApp());

    expect(find.text('WLP MUSIC'), findsWidgets);
    expect(find.text('PLAYLIST VAZIA'), findsOneWidget);
  });
}
