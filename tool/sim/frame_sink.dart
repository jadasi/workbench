/// A [G2PageSink] that keeps the last page as a framebuffer instead of
/// writing BLE, for the headless simulator. It draws what the driver sends,
/// with the same painter the previews and goldens use.
library;

import 'dart:typed_data';

import 'package:even_g2_r1_poc/src/glass/g2_driver.dart';
import 'package:even_g2_r1_poc/src/glass/g2_page_plan.dart';
import 'package:even_g2_r1_poc/src/glass/preview/g2_page_preview.dart';
import 'package:even_g2_r1_poc/src/glass/preview/hud_canvas.dart';

final class FrameSink implements G2PageSink {
  FrameSink({this.onFrame});

  final void Function()? onFrame;

  Uint8List _png = HudCanvas().toPng();
  int frames = 0;

  /// Page rebuilds and in-place image sends, to judge what a change costs on
  /// the real transport.
  int rebuilds = 0;
  int imageSends = 0;
  int textSends = 0;

  /// The words on the glasses now, one entry per text container.
  List<String> words = const <String>[];

  String? _shape;
  final Map<int, String> _texts = <int, String>{};
  final Map<int, int> _images = <int, int>{};

  Uint8List get png => _png;

  @override
  Future<void> showPage(G2SinkPage page) async {
    _shape = null;
    rebuilds++;
    words = <String>[page.text];
    _commit(renderG2SinkPage(page));
  }

  @override
  Future<void> showPlan(G2PagePlan plan, List<Uint8List> bitmaps) async {
    final same = plan.shapeKey == _shape;
    final hashes = <int, int>{
      for (var i = 0; i < plan.images.length; i++)
        plan.images[i].container.containerId: Object.hashAll(bitmaps[i]),
    };
    if (same) {
      textSends += plan.texts
          .where((t) => _texts[t.containerId] != t.content)
          .length;
      imageSends += hashes.entries
          .where((e) => _images[e.key] != e.value)
          .length;
    } else {
      rebuilds++;
      imageSends += hashes.length;
    }
    _shape = plan.shapeKey;
    _texts
      ..clear()
      ..addAll(<int, String>{
        for (final t in plan.texts) t.containerId: t.content,
      });
    _images
      ..clear()
      ..addAll(hashes);
    words = <String>[
      for (final t in plan.texts)
        if (!t.isEventCapture) t.content,
    ];
    _commit(renderG2Plan(plan, bitmaps));
  }

  @override
  Future<void> showImage(G2SinkImage image) async {}

  @override
  Future<void> clearPage() async {
    _shape = null;
    words = const <String>[];
    _commit(HudCanvas());
  }

  void _commit(HudCanvas canvas) {
    _png = canvas.toPng(scale: 2);
    frames++;
    onFrame?.call();
  }
}
