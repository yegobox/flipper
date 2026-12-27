import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flipper_ai_feature/src/widgets/ai_input_field.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:record/record.dart';

import '../../helpers/mocks.dart';

// flutter test test/src/widgets/ai_input_field_messages_test.dart

class _BrokenPicker extends FilePicker {
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async =>
      throw Exception('no file dialog');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final l10n = lookupFlipperAppLocalizations(const Locale('en'));

  setUpAll(() {
    registerFallbackValue(const RecordConfig());
    setupPathProviderMock();
  });

  Future<void> pumpField(
    WidgetTester tester, {
    AudioRecorder? recorder,
    required void Function(String) onSend,
  }) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        audioRecorderProvider
            .overrideWithValue(recorder ?? MockAudioRecorder()),
      ],
      child: MaterialApp(
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
        home: Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: AiInputField(
              controller: controller,
              isLoading: false,
              onSend: onSend,
              onAttachFile: (_) {},
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
  }

  void expectMessage(String text, IconData icon) {
    final snackBar = find.byType(SnackBar);
    expect(find.descendant(of: snackBar, matching: find.text(text)),
        findsOneWidget);
    expect(find.descendant(of: snackBar, matching: find.byIcon(icon)),
        findsOneWidget);
  }

  testWidgets('a file dialog that fails shows an error', (tester) async {
    FilePicker.platform = _BrokenPicker();
    await pumpField(tester, onSend: (_) {});
    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    expectMessage(l10n.aiFilePickError('Exception: no file dialog'),
        Icons.error_outline_rounded);
  });

  testWidgets('a voice message that is sent says so', (tester) async {
    final dir = Directory.systemTemp.createTempSync('voice_message_test');
    addTearDown(() => dir.deleteSync(recursive: true));
    // Long enough, and with the header the field checks for.
    final audio = File('${dir.path}/voice.m4a')
      ..writeAsBytesSync(
          [0, 0, 0, 0, ...'ftyp'.codeUnits, ...List.filled(2048, 0)]);
    final recorder = MockAudioRecorder();
    when(() => recorder.hasPermission()).thenAnswer((_) async => true);
    when(() => recorder.start(any(), path: any(named: 'path')))
        .thenAnswer((_) async {});
    when(() => recorder.stop()).thenAnswer((_) async => audio.path);

    final sent = <String>[];
    await pumpField(tester, recorder: recorder, onSend: sent.add);

    final hold =
        await tester.startGesture(tester.getCenter(find.byIcon(Icons.mic)));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    // The clock that counts the recording's seconds.
    await tester.pump(const Duration(milliseconds: 1100));
    await tester.runAsync(() async {
      await hold.up();
      // The field reads the file from disk before it sends.
      for (var i = 0; i < 50 && sent.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(sent, ['[voice](${audio.path})']);
    expectMessage(l10n.aiVoiceMessageSent, Icons.check_circle_rounded);
    await tester.pumpWidget(const SizedBox());
  });
}
