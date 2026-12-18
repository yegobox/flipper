import 'package:flipper_ai_feature/src/providers/whatsapp_message_provider.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Map<String, dynamic> row(String id, {String text = 'hi', Object? reaction}) =>
      {'_id': id, 'text': text, 'reaction': reaction, 'phoneNumberId': '321'};

  test('the inbox redraws only when a message changes', () {
    final base = inboxSignature([row('a'), row('b')]);
    // Same content, rebuilt maps and reordered keys: no redraw.
    expect(
      inboxSignature([
        {'text': 'hi', '_id': 'a', 'phoneNumberId': '321', 'reaction': null},
        row('b'),
      ]),
      base,
    );
    expect(inboxSignature([row('a'), row('b'), row('c')]), isNot(base));
    expect(inboxSignature([row('a'), row('b', text: 'edited')]), isNot(base));
    expect(inboxSignature([row('a'), row('b', reaction: '👍')]), isNot(base));
    expect(inboxSignature([row('a')]), isNot(base));
  });
}
