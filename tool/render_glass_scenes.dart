// Renders the proposed G2 HUD gallery (scene_gallery.dart) for design
// review: one PNG per scene, a blueprint PNG showing each container's
// channel, lint findings, and the cold-paint transfer budget.
//
// Usage:
//   dart run tool/render_glass_scenes.dart <output-dir>
//
// Write to a scratch directory outside the repository; these are review
// renders, not goldens.
import 'dart:convert';
import 'dart:io';

import 'package:even_g2_r1_poc/src/glass/preview/glass_scene.dart';
import 'package:even_g2_r1_poc/src/glass/preview/scene_gallery.dart';

Future<void> main(List<String> arguments) async {
  if (arguments.isEmpty) {
    stderr.writeln('usage: dart run tool/render_glass_scenes.dart <dir>');
    exitCode = 64;
    return;
  }
  final directory = Directory(arguments.first)..createSync(recursive: true);
  final summary = <Map<String, Object?>>[];
  var findingsTotal = 0;
  for (final key in sceneGalleryKeys) {
    final GlassScene scene = sceneGalleryScene(key);
    final canvas = scene.render();
    File('${directory.path}/$key.png').writeAsBytesSync(canvas.toPng());
    File('${directory.path}/$key.blueprint.png')
        .writeAsBytesSync(scene.blueprintPng());
    final findings = scene.check(rendered: canvas);
    final cost = scene.cost(rendered: canvas);
    findingsTotal += findings.length;
    stdout.writeln('$key  ·  $cost  ·  lit '
        '${(canvas.litFraction() * 100).toStringAsFixed(1)}%');
    for (final finding in findings) {
      stdout.writeln('  lint $finding');
    }
    summary.add({
      'key': key,
      'summary': scene.summary,
      'textContainers': cost.textContainers,
      'imageContainers': cost.imageContainers,
      'rawImageBytes': cost.rawImageBytes,
      'imageBytes': cost.imageBytes,
      'imageMs': cost.imageMs,
      'borderFocusMoveMs': cost.borderFocusMoveMs,
      'cursorFocusMoveMs': cost.cursorFocusMoveMs,
      'litPercent': double.parse(
          (canvas.litFraction() * 100).toStringAsFixed(1)),
      'images': [
        for (final image in scene.images)
          {
            'id': image.id,
            'w': image.rect.width,
            'h': image.rect.height,
            'rawBytes': image.bmpBytes,
            'bytes': image.sentBytes(canvas),
            'ms': SceneImage.transferMsFor(image.sentBytes(canvas)),
            'fallback': image.fallback,
          }
      ],
      'findings': [for (final f in findings) f.toString()],
    });
  }
  File('${directory.path}/summary.json')
      .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(summary));
  stdout.writeln('${sceneGalleryKeys.length} scenes, $findingsTotal findings');
}
