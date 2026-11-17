import 'package:amigos/services/transcription_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  String detect(String s) => TranscriptionService.detectLanguage(s);

  test('scripts map to their language', () {
    expect(detect('Hello, how are you doing today?'), 'en');
    expect(detect('আমি ভালো আছি'), 'bn');
    expect(detect('હું મજામાં છું'), 'gu');
    expect(detect('நான் நலமாக இருக்கிறேன்'), 'ta');
    expect(detect('میں ٹھیک ہوں'), 'ur');
    expect(detect('...'), 'auto');
  });

  test('Devanagari: Marathi and Hindi told apart by common words', () {
    expect(detect('मी आता घरी आहे, तू कधी येणार?'), 'mr');
    expect(detect('मैं अभी घर पर हूँ, तुम कब आओगे? क्या हुआ है'), 'hi');
  });
}
