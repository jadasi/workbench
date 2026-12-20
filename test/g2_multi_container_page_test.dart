import 'dart:typed_data';

import 'package:even_g2_r1_poc/src/protocol/g2_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/g2_image_payload.dart';

void main() {
  group('multi-container page (C2)', () {
    test('reproduces the hardware-proven single-image rebuild bytes', () {
      // rebuildPageWithImage is the page that rendered on G2 (P10/P22);
      // the generic builder must emit the same bytes for the same layout.
      final proven = G2Protocol().rebuildPageWithImage(
        content: 'drawing',
        imageX: 144,
        imageY: 72,
        imageWidth: 288,
        imageHeight: 144,
      );
      final generic = G2Protocol().rebuildMultiContainerPage(
        texts: const <G2TextContainer>[
          G2TextContainer.eventCapture,
          G2TextContainer(
            containerId: 1,
            name: 'poc-text',
            x: 0,
            y: 0,
            width: 576,
            height: 190,
            paddingLength: 4,
            content: 'drawing',
          ),
        ],
        images: const <G2ImageContainer>[
          G2ImageContainer(
            containerId: 10,
            name: 'img-10',
            x: 144,
            y: 72,
            width: 288,
            height: 144,
          ),
        ],
      );
      expect(generic, proven);
    });

    test('reproduces the proven full-page text rebuild bytes', () {
      final proven = G2Protocol().rebuildTextPage('hello');
      final generic = G2Protocol().rebuildMultiContainerPage(
        texts: const <G2TextContainer>[
          G2TextContainer.eventCapture,
          G2TextContainer(
            containerId: 1,
            name: 'poc-text',
            x: G2Protocol.fullPageTextX,
            y: G2Protocol.fullPageTextY,
            width: G2Protocol.fullPageTextWidth,
            height: G2Protocol.fullPageTextHeight,
            borderWidth: G2Protocol.fullPageTextBorderWidth,
            borderColor: G2Protocol.fullPageTextBorderColor,
            paddingLength: G2Protocol.fullPageTextPaddingLength,
            content: 'hello',
          ),
        ],
      );
      expect(generic, proven);
    });

    test('img-10 fragments and id-1 text updates match the proven paths', () {
      final bitmap = G2Bitmap.testPattern(width: 288, height: 144);
      expect(
        G2Protocol().imageContainerFragments(
          bitmap,
          containerId: 10,
          containerName: 'img-10',
        ),
        G2Protocol().updateImageFragments(bitmap),
      );
      expect(
        G2Protocol().updateContainerText('tick', containerId: 1),
        G2Protocol().updateText('tick'),
      );
    });

    test('counts every container and addresses each image by id and name', () {
      final protocol = G2Protocol();
      final page = protocol.rebuildMultiContainerPage(
        texts: const <G2TextContainer>[
          G2TextContainer.eventCapture,
          G2TextContainer(
            containerId: 1,
            name: 'hud-t1',
            x: 0,
            y: 0,
            width: 576,
            height: 32,
          ),
        ],
        images: <G2ImageContainer>[
          for (var i = 0; i < 4; i++)
            G2ImageContainer(
              containerId: 11 + i,
              name: 'hud-i${i + 1}',
              x: (i % 2) * 288,
              y: 32 + (i ~/ 2) * 128,
              width: 288,
              height: 128,
            ),
        ],
      );
      final outer = ProtoReader(page).readFields();
      expect(outer[1], 7);
      final body = ProtoReader(outer[7]! as Uint8List).readFields();
      expect(body[1], 6, reason: 'container count = 2 text + 4 image');

      final bmp = G2Bitmap.testPattern(width: 288, height: 128);
      final fragments = protocol.imageContainerFragments(
        bmp,
        containerId: 13,
        containerName: 'hud-i3',
      );
      final update = ProtoReader(
        ProtoReader(fragments.first).readFields()[5]! as Uint8List,
      ).readFields();
      expect(update[1], 13);
      expect(update[2], 'hud-i3'.codeUnits);
      expect(decodeImageFragments(fragments).bmp, bmp);
    });

    test('rejects pages outside the firmware limits', () {
      final protocol = G2Protocol();
      const text = G2TextContainer(
        containerId: 1,
        name: 't',
        x: 0,
        y: 0,
        width: 576,
        height: 32,
      );
      G2ImageContainer image(int id, {int w = 100, int h = 100}) =>
          G2ImageContainer(
            containerId: id,
            name: 'i$id',
            x: 0,
            y: 40,
            width: w,
            height: h,
          );
      expect(
        () => protocol.rebuildMultiContainerPage(
          texts: const <G2TextContainer>[text],
          images: <G2ImageContainer>[for (var i = 0; i < 5; i++) image(10 + i)],
        ),
        throwsArgumentError,
      );
      expect(
        () => protocol.rebuildMultiContainerPage(
          texts: const <G2TextContainer>[text],
          images: <G2ImageContainer>[image(20, w: 300)],
        ),
        throwsArgumentError,
      );
      expect(
        () => protocol.rebuildMultiContainerPage(
          texts: const <G2TextContainer>[text],
          images: <G2ImageContainer>[image(1)],
        ),
        throwsArgumentError,
        reason: 'image id 1 collides with the text container',
      );
      expect(
        () => protocol.rebuildMultiContainerPage(
          texts: const <G2TextContainer>[],
        ),
        throwsArgumentError,
      );
    });
  });
}
