import 'package:flutter_test/flutter_test.dart';
import 'package:wlp_music/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    // O teste não executa main(); inicializa o handler antes do initState
    // da PlayerScreen registrar os comandos da sessão de mídia.
    wlpAudioHandler = WlpAudioHandler();
  });

  testWidgets('WLP Music inicia corretamente', (WidgetTester tester) async {
    await tester.pumpWidget(const WlpMusicApp());
    await tester.pump();

    expect(find.text('WLP MUSIC'), findsWidgets);
    expect(find.text('PLAYLIST VAZIA'), findsOneWidget);
  });
}
