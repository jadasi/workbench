/// Runs the real VAD and speech workers on a computer to check live drafts,
/// using speech synthesised by the macOS `say` command. No microphone, phone,
/// or glasses are involved, so it says nothing about phone speed or about
/// recognition of real speech.
///
///     flutter test tool/sim/live_words.dart
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:even_g2_r1_poc/src/audio/speech_model.dart';
import 'package:even_g2_r1_poc/src/audio/transcription_worker.dart';
import 'package:even_g2_r1_poc/src/audio/vad_worker.dart';
import 'package:flutter_test/flutter_test.dart';

Future<Uint8List> _speech(Directory folder, String words) async {
  final aiff = '${folder.path}/said.aiff';
  final raw = '${folder.path}/said.pcm';
  await Process.run('say', ['-o', aiff, words]);
  await Process.run('ffmpeg', [
    '-y', '-loglevel', 'error', '-i', aiff, //
    '-ar', '16000', '-ac', '1', '-f', 's16le', raw,
  ]);
  return File(raw).readAsBytes();
}

void main() {
  test('words arrive while an utterance is still being spoken', () async {
    final folder = Directory.systemTemp.createTempSync('live-words');
    final models = Directory('assets/models/whisper').absolute.path;
    final vadModel = File('assets/models/vad/silero_vad.onnx').absolute.path;
    // The workers open the native library by name, which macOS resolves
    // against the working directory.
    final packages = jsonDecode(
      File('.dart_tool/package_config.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final root = (packages['packages'] as List).cast<Map<String, dynamic>>()
        .firstWhere((p) => p['name'] == 'sherpa_onnx_macos')['rootUri'];
    final natives = Directory.fromUri(Uri.parse('$root/macos/'));
    for (final file in natives.listSync().whereType<File>()) {
      if (file.path.endsWith('.dylib')) {
        // macOS kills a process that maps a library with a stale signature,
        // so load freshly signed copies.
        final copy = file.copySync(
          '${folder.path}/${file.uri.pathSegments.last}',
        );
        await Process.run('codesign', ['--force', '--sign', '-', copy.path]);
      }
    }
    final home = Directory.current;
    final clock = Stopwatch();
    void say(String line) =>
        stdout.writeln('${clock.elapsedMilliseconds} $line');

    final finals = Completer<String>();
    final transcription = TranscriptionSupervisor(
      model: TranscriptionModelPaths(
        definition: tinyWhisperModel,
        tokens: '$models/tiny.en-tokens.txt',
        encoder: '$models/tiny.en-encoder.onnx',
        decoder: '$models/tiny.en-decoder.onnx',
      ),
      speechPath: '${folder.path}/speech',
      providers: const ['cpu'],
      onTranscript: (result) {
        say('final: ${result.text}');
        if (!finals.isCompleted) finals.complete(result.text);
      },
      onStatus: (m, {bool isError = false}) => say(m.length > 160 ? m.substring(0, 160) : m),
    );
    final drafts = <String>[];
    late final VadSupervisor vad;
    vad = VadSupervisor(
      modelPath: vadModel,
      outputPath: '${folder.path}/speech',
      providers: const ['cpu'],
      onSegment: (segment) {
        say('utterance ended');
        transcription.transcribe(segment.id, segment.wavPath);
      },
      onStatus: (m, {bool isError = false}) => say(m.length > 160 ? m.substring(0, 160) : m),
      onDraft: (id, pcm) {
        transcription.draft(pcm, (text) {
          drafts.add(text);
          say('draft after ${pcm.length ~/ 32} ms of speech: $text');
        });
      },
    );
    addTearDown(() async {
      await vad.dispose();
      await transcription.dispose();
      Directory.current = home;
      folder.deleteSync(recursive: true);
    });
    Directory('${folder.path}/speech').createSync();
    Directory.current = folder;
    await transcription.start();
    await vad.start();

    final speech = await _speech(
      folder,
      'Hey Hermes, add milk, eggs and ham to the shopping list, '
      'and then organize it by aisle please',
    );
    final audio = Uint8List(speech.length + 32000 * 3)..setAll(0, speech);
    clock.start();
    say('speaking ${speech.length ~/ 32} ms');
    const chunk = 640; // 20 ms
    for (var at = 0; at < audio.length; at += chunk) {
      vad.acceptPcm(
        Uint8List.fromList(
          audio.sublist(at, at + chunk > audio.length ? audio.length : at + chunk),
        ),
      );
      final due = Duration(milliseconds: at ~/ 32) - clock.elapsed;
      if (due > Duration.zero) await Future<void>.delayed(due);
    }
    await finals.future.timeout(const Duration(seconds: 30));
    expect(drafts, isNotEmpty);
  });
}
