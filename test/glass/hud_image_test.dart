import 'dart:convert';
import 'dart:io' show ZLibEncoder;
import 'dart:typed_data';

import 'package:even_g2_r1_poc/src/glass/g2_driver.dart';
import 'package:even_g2_r1_poc/src/glass/g2_page_plan.dart';
import 'package:even_g2_r1_poc/src/glass/glass_capabilities.dart';
import 'package:even_g2_r1_poc/src/glass/glass_driver.dart';
import 'package:even_g2_r1_poc/src/glass/hud_compiler.dart';
import 'package:even_g2_r1_poc/src/glass/hud_document.dart';
import 'package:even_g2_r1_poc/src/glass/hud_image_raster.dart';
import 'package:even_g2_r1_poc/src/glass/hud_image_source.dart';
import 'package:even_g2_r1_poc/src/glass/hud_lint.dart';
import 'package:even_g2_r1_poc/src/glass/hud_wire.dart';
import 'package:even_g2_r1_poc/src/glass/page_layout.dart';
import 'package:even_g2_r1_poc/src/protocol/g2_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

// --- synthetic images (generated in code; never a photo or a capture) ----------

/// A smooth synthetic gradient with a bright disc, as PNG.
Uint8List pngBytes({int width = 32, int height = 24, int channels = 3}) {
  final image = img.Image(width: width, height: height, numChannels: channels);
  for (final p in image) {
    final dx = p.x - width / 2;
    final dy = p.y - height / 2;
    final disc = dx * dx + dy * dy < (height / 3) * (height / 3);
    final v = disc ? 255 : (p.x * 200 ~/ width);
    p
      ..r = v
      ..g = channels > 1 ? v : 0
      ..b = channels > 2 ? v : 0;
    if (channels == 4) {
      p.a = 255;
    }
  }
  return Uint8List.fromList(img.encodePng(image));
}

Uint8List solidPng(int gray, {int width = 16, int height = 16}) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(gray, gray, gray));
  return Uint8List.fromList(img.encodePng(image));
}

Uint8List jpegBytes({int width = 32, int height = 24}) {
  final image = img.Image(width: width, height: height);
  for (final p in image) {
    p
      ..r = p.x * 255 ~/ width
      ..g = p.y * 255 ~/ height
      ..b = 128;
  }
  return Uint8List.fromList(img.encodeJpg(image, quality: 90));
}

String uri(Uint8List bytes, {String mime = 'image/png'}) =>
    'data:$mime;base64,${base64.encode(bytes)}';

/// A PNG signature and IHDR that declares [width]x[height], with a minimal
/// stream: enough for the header checks, which run before the stream check.
Uint8List pngHeaderOnly(int width, int height) {
  final b = BytesBuilder()
    ..add(const <int>[137, 80, 78, 71, 13, 10, 26, 10])
    ..add(const <int>[0, 0, 0, 13])
    ..add('IHDR'.codeUnits)
    ..add(_u32(width))
    ..add(_u32(height))
    ..add(const <int>[8, 0, 0, 0, 0])
    ..add(const <int>[0, 0, 0, 0]);
  return b.toBytes();
}

Uint8List _u32(int v) => Uint8List.fromList(<int>[
  v >> 24 & 255,
  v >> 16 & 255,
  v >> 8 & 255,
  v & 255,
]);

Uint8List _chunk(String type, List<int> data) {
  final b = BytesBuilder()
    ..add(_u32(data.length))
    ..add(type.codeUnits)
    ..add(data)
    ..add(const <int>[0, 0, 0, 0]); // The validator never checks CRCs.
  return b.toBytes();
}

/// A syntactically valid 8x8 gray PNG whose IDAT inflates to [rawBytes].
Uint8List pngBomb(int rawBytes) {
  final ihdr = BytesBuilder()
    ..add(_u32(8))
    ..add(_u32(8))
    ..add(const <int>[8, 0, 0, 0, 0]);
  final deflated = ZLibEncoder().convert(Uint8List(rawBytes));
  return (BytesBuilder()
        ..add(const <int>[137, 80, 78, 71, 13, 10, 26, 10])
        ..add(_chunk('IHDR', ihdr.toBytes()))
        ..add(_chunk('IDAT', deflated))
        ..add(_chunk('IEND', const <int>[])))
      .toBytes();
}

/// JPEG header only: SOI then one frame header [marker] declaring the size.
Uint8List jpegHeaderOnly(int width, int height, {int marker = 0xC0}) =>
    Uint8List.fromList(<int>[
      0xFF, 0xD8, 0xFF, marker, 0, 11, 8, //
      height >> 8, height & 255, width >> 8, width & 255,
      1, 1, 0x11, 0,
    ]);

// --- wire helpers --------------------------------------------------------------

Map<String, dynamic> imageEnvelope(
  Map<String, dynamic> props, {
  String id = 'pic',
}) => <String, dynamic>{
  'type': 'ui.render',
  'documentId': 'doc',
  'revision': 1,
  'doc': <String, dynamic>{
    'documentId': 'doc',
    'blocks': <Map<String, dynamic>>[
      <String, dynamic>{'id': id, 'type': 'image', 'props': props},
    ],
  },
};

void expectWireCode(Map<String, dynamic> message, HudWireErrorCode code) {
  expect(
    () => parseHudWireInbound(message),
    throwsA(isA<HudWireException>().having((e) => e.code, 'code', code)),
  );
}

HudDocument parseDoc(Map<String, dynamic> props) =>
    (parseHudWireInbound(imageEnvelope(props)) as UiRenderMessage).document;

// --- planner and driver helpers -----------------------------------------------

final GlassDeviceProfile rasterProfile = GlassDeviceProfile(
  deviceId: g2DriverProfile.deviceId,
  displayName: g2DriverProfile.displayName,
  metrics: g2DriverProfile.metrics,
  cellWidthPixels: g2DriverProfile.cellWidthPixels,
  cellHeightPixels: g2DriverProfile.cellHeightPixels,
  capabilities: const GlassCapabilities(
    textPages: true,
    bitmaps: true,
    choiceGestures: true,
    holdGestures: true,
    paging: true,
    leaseEnforcement: true,
    inPlaceTextUpdate: true,
    inPlaceImageUpdate: true,
    titleFooterRow: true,
    rasterFigures: true,
  ),
);

/// The same device without raster figures: a text-only driver.
final GlassDeviceProfile textProfile = GlassDeviceProfile(
  deviceId: g2DriverProfile.deviceId,
  displayName: g2DriverProfile.displayName,
  metrics: g2DriverProfile.metrics,
  cellWidthPixels: g2DriverProfile.cellWidthPixels,
  cellHeightPixels: g2DriverProfile.cellHeightPixels,
  capabilities: const GlassCapabilities(textPages: true, titleFooterRow: true),
);

HudElementId _id(String v) => HudElementId.parse(v);

HudImageBlock imageBlock(
  String id, {
  Uint8List? bytes,
  HudImageFit fit = HudImageFit.contain,
  String alt = 'Whiteboard sketch',
}) => HudImageBlock(
  elementId: _id(id),
  source: HudImageSource.fromBytes(
    bytes ?? pngBytes(width: 64, height: 48),
    HudImageFormat.png,
  ),
  alt: alt,
  fit: fit,
);

PageLayout compile(
  List<HudBlock> blocks, {
  String? title = 'Board',
  GlassDeviceProfile? profile,
}) => HudCompiler(profile: profile ?? rasterProfile).compile(
  HudDocument(documentId: 'doc', title: title, blocks: blocks),
  now: DateTime.utc(2026),
);

bool overlaps(int ax, int ay, int aw, int ah, int bx, int by, int bw, int bh) =>
    ax < bx + bw && bx < ax + aw && ay < by + bh && by < ay + ah;

void expectFirmwareValid(G2PagePlan plan) {
  G2Protocol().rebuildMultiContainerPage(
    texts: plan.texts,
    images: <G2ImageContainer>[for (final i in plan.images) i.container],
  );
  for (final image in plan.images) {
    final c = image.container;
    expect(c.width, inInclusiveRange(20, 288));
    expect(c.height, inInclusiveRange(20, 144));
    expect(c.x + c.width, lessThanOrEqualTo(576));
    expect(c.y + c.height, lessThanOrEqualTo(288));
    for (final text in plan.texts.skip(1)) {
      expect(
        overlaps(
          c.x,
          c.y,
          c.width,
          c.height,
          text.x,
          text.y,
          text.width,
          text.height,
        ),
        isFalse,
        reason: 'image ${c.name} overlaps text ${text.name}',
      );
    }
  }
}

final class _FakeSink implements G2PageSink {
  final List<G2SinkPage> pages = <G2SinkPage>[];
  final List<(G2PagePlan, List<Uint8List>)> plans =
      <(G2PagePlan, List<Uint8List>)>[];

  @override
  Future<void> showPlan(G2PagePlan plan, List<Uint8List> bitmaps) async =>
      plans.add((plan, bitmaps));

  @override
  Future<void> showPage(G2SinkPage page) async => pages.add(page);

  @override
  Future<void> showImage(G2SinkImage image) async {}

  @override
  Future<void> clearPage() async {}
}

void main() {
  group('HudImageSource validation', () {
    test('accepts PNG and JPEG data URIs and reads their size', () {
      final png = HudImageSource.fromDataUri(uri(pngBytes()));
      expect(png.format, HudImageFormat.png);
      expect((png.width, png.height), (32, 24));
      final jpeg = HudImageSource.fromDataUri(
        uri(jpegBytes(), mime: 'image/jpeg'),
      );
      expect(jpeg.format, HudImageFormat.jpeg);
      expect((jpeg.width, jpeg.height), (32, 24));
      expect(png.dataUri, startsWith('data:image/png;base64,'));
      expect(
        HudImageSource.fromDataUri(png.dataUri).fingerprint,
        png.fingerprint,
      );
    });

    test('accepts a progressive JPEG header and a 4,000,000 pixel PNG', () {
      final progressive = HudImageSource.fromBytes(
        jpegHeaderOnly(64, 48, marker: 0xC2),
        HudImageFormat.jpeg,
      );
      expect((progressive.width, progressive.height), (64, 48));
      final max = HudImageSource.fromBytes(
        solidPng(0, width: 2000, height: 2000),
        HudImageFormat.png,
      );
      expect(max.width * max.height, hudImageMaxPixels);
    });

    HudImageRejection rejectionOf(String src) {
      try {
        HudImageSource.fromDataUri(src);
      } on HudImageException catch (error) {
        return error.rejection;
      }
      fail('expected a rejection');
    }

    test('rejects anything that is not a png or jpeg data URI', () {
      for (final src in <String>[
        'https://example.invalid/picture.png',
        'file:///picture.png',
        'data:image/gif;base64,R0lGODlhAQABAAAAACw=',
        'data:image/png,not-base64',
        'image/png;base64,AAAA',
        'DATA:image/png;base64,AAAA',
      ]) {
        expect(rejectionOf(src), HudImageRejection.invalidSource, reason: src);
      }
    });

    test('rejects invalid base64 without echoing it', () {
      try {
        HudImageSource.fromDataUri('data:image/png;base64,@@@secret@@@');
        fail('expected a rejection');
      } on HudImageException catch (error) {
        expect(error.rejection, HudImageRejection.invalidSource);
        expect(error.message, isNot(contains('secret')));
      }
    });

    test('rejects more than 256 KiB before and after decoding', () {
      // Over the base64 length bound: rejected without decoding anything.
      final tooLong = 'data:image/png;base64,${'A' * 400000}';
      expect(rejectionOf(tooLong), HudImageRejection.tooLarge);
      // Within the text bound but one byte over once decoded.
      final big = Uint8List(hudImageMaxEncodedBytes + 1)
        ..setRange(0, 8, const <int>[137, 80, 78, 71, 13, 10, 26, 10]);
      expect(rejectionOf(uri(big)), HudImageRejection.tooLarge);
      // Exactly at the limit is not a size rejection.
      final atLimit = Uint8List(hudImageMaxEncodedBytes);
      expect(rejectionOf(uri(atLimit)), HudImageRejection.invalidFormat);
    });

    test('rejects bytes whose header is not the declared format', () {
      final noise = Uint8List.fromList(List<int>.generate(80, (i) => i * 7));
      expect(rejectionOf(uri(noise)), HudImageRejection.invalidFormat);
      expect(
        rejectionOf(uri(noise, mime: 'image/jpeg')),
        HudImageRejection.invalidFormat,
      );
      // A real JPEG declared as PNG, and a real PNG declared as JPEG.
      expect(rejectionOf(uri(jpegBytes())), HudImageRejection.invalidFormat);
      expect(
        rejectionOf(uri(pngBytes(), mime: 'image/jpeg')),
        HudImageRejection.invalidFormat,
      );
      // Truncated PNG (no IEND), truncated JPEG, empty payload.
      final png = pngBytes();
      expect(
        rejectionOf(uri(Uint8List.sublistView(png, 0, png.length - 12))),
        HudImageRejection.invalidFormat,
      );
      final jpeg = jpegBytes();
      expect(
        rejectionOf(
          uri(Uint8List.sublistView(jpeg, 0, 12), mime: 'image/jpeg'),
        ),
        HudImageRejection.invalidFormat,
      );
      expect(
        rejectionOf('data:image/png;base64,'),
        HudImageRejection.invalidFormat,
      );
    });

    test('rejects unsupported JPEG kinds and a missing frame header', () {
      for (final marker in <int>[0xC3, 0xC9, 0xCA]) {
        expect(
          rejectionOf(
            uri(jpegHeaderOnly(8, 8, marker: marker), mime: 'image/jpeg'),
          ),
          HudImageRejection.invalidFormat,
          reason: 'SOF marker $marker',
        );
      }
      // SOI then EOI: no frame header at all.
      expect(
        rejectionOf(
          uri(
            Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xD9]),
            mime: 'image/jpeg',
          ),
        ),
        HudImageRejection.invalidFormat,
      );
      // A segment whose length runs past the buffer.
      expect(
        rejectionOf(
          uri(
            Uint8List.fromList(<int>[0xFF, 0xD8, 0xFF, 0xE0, 0xFF, 0xFF, 0, 0]),
            mime: 'image/jpeg',
          ),
        ),
        HudImageRejection.invalidFormat,
      );
    });

    test('rejects too many pixels, a side over 4096, and zero sides', () {
      expect(
        rejectionOf(uri(pngHeaderOnly(2001, 2000))),
        HudImageRejection.dimensionsExceeded,
      );
      expect(
        rejectionOf(uri(pngHeaderOnly(4097, 10))),
        HudImageRejection.dimensionsExceeded,
      );
      expect(
        rejectionOf(uri(pngHeaderOnly(10, 5000))),
        HudImageRejection.dimensionsExceeded,
      );
      expect(
        rejectionOf(uri(jpegHeaderOnly(4097, 16), mime: 'image/jpeg')),
        HudImageRejection.dimensionsExceeded,
      );
      expect(
        rejectionOf(uri(jpegHeaderOnly(3000, 3000), mime: 'image/jpeg')),
        HudImageRejection.dimensionsExceeded,
      );
      expect(
        rejectionOf(uri(pngHeaderOnly(0, 10))),
        HudImageRejection.invalidFormat,
      );
      expect(
        rejectionOf(uri(jpegHeaderOnly(0, 10), mime: 'image/jpeg')),
        HudImageRejection.invalidFormat,
      );
    });

    test('rejects a PNG whose IDAT expands beyond its declared size', () {
      // 8x8 gray needs 8 * (1 + 8) = 72 inflated bytes. This stream inflates
      // to 8 MB from a few KB: the bounded dry inflate must stop it.
      final bomb = pngBomb(8 * 1024 * 1024);
      expect(bomb.length, lessThan(hudImageMaxEncodedBytes));
      expect(rejectionOf(uri(bomb)), HudImageRejection.invalidFormat);
      // The honest stream of the same size is accepted.
      expect(
        HudImageSource.fromBytes(pngBomb(72), HudImageFormat.png).width,
        8,
      );
    });

    test('the largest honest stream stays bounded and is accepted', () {
      // 2000x2000 RGBA at 16 bits inflates to about 32 MB from a few KB.
      final raw = Uint8List(2000 * (1 + 2000 * 8));
      final ihdr = BytesBuilder()
        ..add(_u32(2000))
        ..add(_u32(2000))
        ..add(const <int>[16, 6, 0, 0, 0]);
      final png = (BytesBuilder()
            ..add(const <int>[137, 80, 78, 71, 13, 10, 26, 10])
            ..add(_chunk('IHDR', ihdr.toBytes()))
            ..add(_chunk('IDAT', ZLibEncoder(level: 9).convert(raw)))
            ..add(_chunk('IEND', const <int>[])))
          .toBytes();
      final clock = Stopwatch()..start();
      final source = HudImageSource.fromBytes(png, HudImageFormat.png);
      expect(source.width, 2000);
      expect(clock.elapsedMilliseconds, lessThan(2000));
    });

    test('rejects a PNG that is not a valid zlib stream', () {
      final bytes = BytesBuilder()
        ..add(const <int>[137, 80, 78, 71, 13, 10, 26, 10])
        ..add(
          _chunk('IHDR', <int>[
            ..._u32(8), ..._u32(8), 8, 0, 0, 0, 0, //
          ]),
        )
        ..add(_chunk('IDAT', List<int>.generate(40, (i) => i * 13 + 1)))
        ..add(_chunk('IEND', const <int>[]));
      expect(
        rejectionOf(uri(bytes.toBytes())),
        HudImageRejection.invalidFormat,
      );
    });
  });

  group('image wire parsing', () {
    final good = uri(pngBytes());

    test('parses src, alt, and fit into an HudImageBlock', () {
      final block =
          parseDoc(<String, dynamic>{
                'src': good,
                'alt': 'Site map',
                'fit': 'cover',
              }).blocks.single
              as HudImageBlock;
      expect(block.alt, 'Site map');
      expect(block.fit, HudImageFit.cover);
      expect(block.source.width, 32);
      // fit defaults to contain.
      final defaulted =
          parseDoc(<String, dynamic>{'src': good, 'alt': 'x'}).blocks.single
              as HudImageBlock;
      expect(defaulted.fit, HudImageFit.contain);
    });

    test('round-trips through the document JSON form', () {
      final doc = parseDoc(<String, dynamic>{'src': good, 'alt': 'Site map'});
      final json = hudDocumentToJson(doc);
      final blocks = json['blocks'] as List<dynamic>;
      final props = (blocks.single as Map<String, dynamic>)['props'] as Map;
      expect(props['src'], good);
      expect(props['alt'], 'Site map');
      expect(props['fit'], 'contain');
    });

    test('missing or blank alt is malformed', () {
      expectWireCode(
        imageEnvelope(<String, dynamic>{'src': good}),
        HudWireErrorCode.malformed,
      );
      expectWireCode(
        imageEnvelope(<String, dynamic>{'src': good, 'alt': '  '}),
        HudWireErrorCode.malformed,
      );
    });

    test(
      'missing src is malformed; unknown props and bad fit are rejected',
      () {
        expectWireCode(
          imageEnvelope(<String, dynamic>{'alt': 'x'}),
          HudWireErrorCode.malformed,
        );
        expectWireCode(
          imageEnvelope(<String, dynamic>{'src': good, 'alt': 'x', 'url': 'u'}),
          HudWireErrorCode.unknownProp,
        );
        expectWireCode(
          imageEnvelope(<String, dynamic>{
            'src': good,
            'alt': 'x',
            'fit': 'fill',
          }),
          HudWireErrorCode.unknownProp,
        );
      },
    );

    test('every rejection reason has its own machine-readable code', () {
      expectWireCode(
        imageEnvelope(<String, dynamic>{
          'src': 'https://example.invalid/a.png',
          'alt': 'x',
        }),
        HudWireErrorCode.invalidImageSource,
      );
      expectWireCode(
        imageEnvelope(<String, dynamic>{
          'src': uri(Uint8List(hudImageMaxEncodedBytes + 1)),
          'alt': 'x',
        }),
        HudWireErrorCode.imageTooLarge,
      );
      expectWireCode(
        imageEnvelope(<String, dynamic>{
          'src': uri(Uint8List.fromList(List<int>.filled(64, 9))),
          'alt': 'x',
        }),
        HudWireErrorCode.invalidImageFormat,
      );
      expectWireCode(
        imageEnvelope(<String, dynamic>{
          'src': uri(pngHeaderOnly(5000, 5000)),
          'alt': 'x',
        }),
        HudWireErrorCode.imageDimensionsExceeded,
      );
    });

    test('rejection messages never echo the payload', () {
      try {
        parseHudWireInbound(
          imageEnvelope(<String, dynamic>{
            'src': 'data:image/png;base64,c2VjcmV0LXRva2Vu!!',
            'alt': 'x',
          }),
        );
        fail('expected a rejection');
      } on HudWireException catch (error) {
        expect(error.message, isNot(contains('c2VjcmV0')));
      }
    });

    test('document validation: alt length and image count', () {
      expectWireCode(
        imageEnvelope(<String, dynamic>{'src': good, 'alt': 'a' * 81}),
        HudWireErrorCode.invalidDocument,
      );
      final envelope = imageEnvelope(<String, dynamic>{
        'src': good,
        'alt': 'x',
      });
      final blocks =
          (envelope['doc'] as Map<String, dynamic>)['blocks']
              as List<Map<String, dynamic>>;
      for (var i = 0; i < 4; i++) {
        blocks.add(<String, dynamic>{
          'id': 'extra$i',
          'type': 'image',
          'props': <String, dynamic>{'src': good, 'alt': 'x'},
        });
      }
      expectWireCode(envelope, HudWireErrorCode.invalidDocument);
    });

    test('image bytes do not count toward the text budget', () {
      final doc = parseDoc(<String, dynamic>{
        'src': uri(pngBytes(width: 200, height: 150)),
        'alt': 'x',
      });
      expect(doc.blocks, hasLength(1));
    });

    test('capabilities advertise the image component and its limits', () {
      final json = hudCapabilitiesJson(
        sliceMode: true,
        capabilities: const GlassCapabilities(textPages: true),
      );
      expect(json['contractRevision'], hudContractRevision);
      expect(json['components'], contains('image'));
      final limits = json['limits'] as Map<String, Object?>;
      expect(limits['maxImageBytes'], 262144);
      expect(limits['maxImagePixels'], 4000000);
      expect(limits['maxImageSidePx'], 4096);
      expect(limits['maxImageBlocks'], 4);
      expect(limits['maxImageAltCharacters'], 80);
    });
  });

  group('image lint', () {
    test('IMAGE_UNSTYLED warns on every image and never errors', () {
      final doc = HudDocument(
        documentId: 'doc',
        blocks: <HudBlock>[imageBlock('a'), imageBlock('b')],
      );
      final report = lintDocument(doc);
      final unstyled = report.findings
          .where((f) => f.code == HudLintCode.imageUnstyled)
          .toList();
      expect(unstyled, hasLength(2));
      expect(unstyled.first.severity, HudLintSeverity.warning);
      expect(unstyled.first.elementId, 'a');
      expect(unstyled.first.fix, isNull,
          reason: 'a correct picture has nothing to change');
      expect(report.hasErrors, isFalse);
      expect(HudLintCode.imageUnstyled.wireName, 'IMAGE_UNSTYLED');
    });

    test('existing figure lints do not fire for an image', () {
      final doc = HudDocument(
        documentId: 'doc',
        blocks: <HudBlock>[imageBlock('a')],
      );
      final codes = lintDocument(doc).findings.map((f) => f.code).toSet();
      expect(codes, <HudLintCode>{HudLintCode.imageUnstyled});
      final layout = compile(<HudBlock>[imageBlock('a')]);
      expect(lintLayout(doc, layout).findings, isEmpty);
    });

    test('glyph lint checks alt text', () {
      final doc = HudDocument(
        documentId: 'doc',
        blocks: <HudBlock>[imageBlock('a', alt: 'caf\u{1F600}')],
      );
      expect(
        lintDocument(doc).findings.map((f) => f.code),
        contains(HudLintCode.glyphDropped),
      );
    });

    test('images are budgeted per page, so spreading across pages is clean',
        () {
      final doc = HudDocument(
        documentId: 'doc',
        blocks: <HudBlock>[
          for (var i = 0; i < 3; i++)
            imageBlock('p$i', fit: HudImageFit.cover),
        ],
      );
      final layout = compile(doc.blocks);
      expect(layout.pageCount, greaterThan(1));
      expect(
        lintLayout(doc, layout)
            .findings
            .where((f) => f.code == HudLintCode.containerBudget),
        isEmpty,
      );
    });
  });

  group('rasterizeHudImage', () {
    LayoutImageData data(
      Uint8List bytes, {
      HudImageFit fit = HudImageFit.contain,
      HudImageFormat format = HudImageFormat.png,
    }) => LayoutImageData(
      source: HudImageSource.fromBytes(bytes, format),
      fit: fit,
    );

    test('is deterministic and stays within levels 0-15', () {
      final image = data(pngBytes(width: 90, height: 60));
      final a = rasterizeHudImage(
        image: image,
        alt: 'x',
        width: 120,
        height: 80,
      );
      final b = rasterizeHudImage(
        image: image,
        alt: 'x',
        width: 120,
        height: 80,
      );
      expect(a, hasLength(120 * 80));
      expect(a, b);
      expect(a.every((v) => v >= 0 && v <= 15), isTrue);
      expect(
        a.toSet().length,
        greaterThan(4),
        reason: 'a gradient uses many levels',
      );
    });

    test('white maps to 15, black to 0, and mid gray dithers around 7.5', () {
      final white = rasterizeHudImage(
        image: data(solidPng(255)),
        alt: 'x',
        width: 32,
        height: 32,
      );
      expect(white.every((v) => v == 15), isTrue);
      final black = rasterizeHudImage(
        image: data(solidPng(0)),
        alt: 'x',
        width: 32,
        height: 32,
      );
      expect(black.every((v) => v == 0), isTrue);
      final gray = rasterizeHudImage(
        image: data(solidPng(128)),
        alt: 'x',
        width: 64,
        height: 64,
      );
      expect(gray.toSet(), <int>{7, 8}, reason: 'error diffusion alternates');
      final mean = gray.fold<int>(0, (a, b) => a + b) / gray.length;
      expect(mean, closeTo(7.5, 0.1));
    });

    test('contain letterboxes with black; cover fills the box', () {
      final wide = data(solidPng(255, width: 40, height: 10));
      final contain = rasterizeHudImage(
        image: wide,
        alt: 'x',
        width: 40,
        height: 40,
      );
      // 40x10 fitted into 40x40: rows 15..24 are lit, the rest black.
      for (var y = 0; y < 40; y++) {
        final row = contain.sublist(y * 40, y * 40 + 40);
        expect(
          row.every((v) => v == (y >= 15 && y < 25 ? 15 : 0)),
          isTrue,
          reason: 'row $y',
        );
      }
      final cover = rasterizeHudImage(
        image: data(
          solidPng(255, width: 40, height: 10),
          fit: HudImageFit.cover,
        ),
        alt: 'x',
        width: 40,
        height: 40,
      );
      expect(cover.every((v) => v == 15), isTrue);
    });

    test('fitHudImageSize keeps the aspect ratio inside the box', () {
      final size = fitHudImageSize(
        srcWidth: 400,
        srcHeight: 300,
        boxWidth: 576,
        boxHeight: 128,
        fit: HudImageFit.contain,
      );
      expect((size.width, size.height), (171, 128));
      final cover = fitHudImageSize(
        srcWidth: 400,
        srcHeight: 300,
        boxWidth: 576,
        boxHeight: 128,
        fit: HudImageFit.cover,
      );
      expect((cover.width, cover.height), (576, 128));
    });

    test('cover center-crops: the middle of the source fills the box', () {
      // Left third black, middle third white, right third black; a square
      // box on a 3:1 image crops the middle.
      final image = img.Image(width: 90, height: 30);
      for (final p in image) {
        final lit = p.x >= 30 && p.x < 60;
        p
          ..r = lit ? 255 : 0
          ..g = lit ? 255 : 0
          ..b = lit ? 255 : 0;
      }
      final out = rasterizeHudImage(
        image: data(
          Uint8List.fromList(img.encodePng(image)),
          fit: HudImageFit.cover,
        ),
        alt: 'x',
        width: 30,
        height: 30,
      );
      expect(out.every((v) => v == 15), isTrue);
    });

    test('decodes JPEG, gray PNG, and PNG with alpha', () {
      final jpeg = rasterizeHudImage(
        image: data(jpegBytes(), format: HudImageFormat.jpeg),
        alt: 'x',
        width: 48,
        height: 36,
      );
      expect(jpeg.toSet().length, greaterThan(3));
      final gray = rasterizeHudImage(
        image: data(pngBytes(channels: 1)),
        alt: 'x',
        width: 32,
        height: 24,
      );
      expect(gray.toSet().length, greaterThan(3));
      // Fully transparent pixels composite over black.
      final clear = img.Image(width: 8, height: 8, numChannels: 4);
      for (final p in clear) {
        p
          ..r = 255
          ..g = 255
          ..b = 255
          ..a = 0;
      }
      final transparent = rasterizeHudImage(
        image: data(Uint8List.fromList(img.encodePng(clear))),
        alt: 'x',
        width: 8,
        height: 8,
      );
      expect(transparent.every((v) => v == 0), isTrue);
    });

    test('an undecodable body shows the alt text instead of a blank image', () {
      // A valid progressive JPEG header with no scan data: parse accepts it,
      // the decoder cannot produce pixels.
      final broken = data(
        jpegHeaderOnly(64, 48, marker: 0xC2),
        format: HudImageFormat.jpeg,
      );
      final out = rasterizeHudImage(
        image: broken,
        alt: 'Floor plan',
        width: 200,
        height: 40,
      );
      expect(out, hasLength(200 * 40));
      expect(out.any((v) => v > 0), isTrue, reason: 'alt label is drawn');
      expect(out.every((v) => v <= 15), isTrue);
    });

    test('a tiny valid PNG decodes into any box', () {
      final lying = pngBomb(72);
      final out = rasterizeHudImage(
        image: data(lying),
        alt: 'x',
        width: 20,
        height: 20,
      );
      expect(out, hasLength(400));
    });
  });

  group('planning image pages', () {
    test('a contain picture sizes its container to the picture', () {
      final layout = compile(<HudBlock>[
        HudTextBlock(elementId: _id('t'), text: 'Site photo'),
        imageBlock('pic'),
      ]);
      final plan = planG2Page(layout, pageIndex: 0, profile: rasterProfile)!;
      expectFirmwareValid(plan);
      // 64x48 into 576x128: height-limited, 171 px wide: one container.
      final image = plan.images.single;
      expect(image.container.width, 171);
      expect(image.container.height, 128);
      expect(image.container.x, (576 - 171) ~/ 2);
      expect(image.element.elementId, 'pic');
      final words = plan.texts.map((t) => t.content).join('\n');
      expect(words, contains('Site photo'));
      expect(
        words,
        isNot(contains('Whiteboard sketch')),
        reason: 'a rasterized picture does not repeat its alt text',
      );
    });

    test('a cover picture fills its rect and splits at 288 px', () {
      final layout = compile(<HudBlock>[
        imageBlock('pic', fit: HudImageFit.cover),
      ], title: null);
      final plan = planG2Page(layout, pageIndex: 0, profile: rasterProfile)!;
      expectFirmwareValid(plan);
      expect(plan.images, hasLength(2));
      expect(plan.images.map((i) => i.container.width), <int>[288, 288]);
      expect(plan.images.every((i) => i.container.height == 128), isTrue);
      expect(plan.images.map((i) => i.sliceX), <int>[0, 288]);
      expect(plan.images.every((i) => i.figureWidth == 576), isTrue);
    });

    test('a very wide picture stays within the 20 px minimum side', () {
      final strip = pngBytes(width: 400, height: 4);
      final layout = compile(<HudBlock>[imageBlock('pic', bytes: strip)]);
      final plan = planG2Page(layout, pageIndex: 0, profile: rasterProfile)!;
      expectFirmwareValid(plan);
      for (final image in plan.images) {
        expect(image.container.height, greaterThanOrEqualTo(20));
      }
    });

    test('pictures beyond the four-container budget fall back to alt text', () {
      final layout = compile(<HudBlock>[
        for (var i = 0; i < 4; i++)
          imageBlock('p$i', fit: HudImageFit.cover, alt: 'Frame $i'),
      ], title: null);
      expect(layout.pageCount, greaterThanOrEqualTo(1));
      var sawPlan = false;
      for (var page = 0; page < layout.pageCount; page++) {
        final plan = planG2Page(
          layout,
          pageIndex: page,
          profile: rasterProfile,
        );
        if (plan == null) {
          continue;
        }
        sawPlan = true;
        expectFirmwareValid(plan);
        expect(plan.images.length, lessThanOrEqualTo(4));
        final onPage = layout
            .elementsOnPage(page)
            .where((e) => e.kind == LayoutElementKind.image)
            .map((e) => e.elementId)
            .toSet();
        final drawn = plan.images.map((i) => i.element.elementId).toSet();
        final words = plan.texts.map((t) => t.content).join('\n');
        for (final id in onPage.difference(drawn)) {
          final index = id.substring(1);
          expect(
            words,
            contains('Frame $index'),
            reason: 'undrawn picture shows its alt text',
          );
        }
      }
      expect(sawPlan, isTrue);
    });

    test('a decision page keeps the text path and still shows alt text', () {
      final layout = compile(<HudBlock>[
        imageBlock('pic'),
        HudChoiceBlock(
          elementId: _id('ask'),
          prompt: 'Proceed?',
          options: <HudChoiceOption>[
            HudChoiceOption(optionId: _id('go'), label: 'Go'),
            HudChoiceOption(optionId: _id('halt'), label: 'Halt'),
          ],
          decisionId: 'd1',
        ),
      ]);
      for (var page = 0; page < layout.pageCount; page++) {
        final hasChoice = layout
            .elementsOnPage(page)
            .any((e) => e.kind == LayoutElementKind.choice);
        if (hasChoice) {
          expect(
            planG2Page(layout, pageIndex: page, profile: rasterProfile),
            isNull,
          );
        }
      }
    });

    test('a text-only profile renders the alt text in one row', () {
      final layout = compile(
        <HudBlock>[imageBlock('pic')],
        title: null,
        profile: textProfile,
      );
      final element = layout.elements.single;
      expect(element.kind, LayoutElementKind.image);
      expect(element.rect.rowSpan, 1);
      expect(g2ElementTextLines(element), <String>['Whiteboard sketch']);
      expect(planG2Page(layout, pageIndex: 0, profile: textProfile), isNull);
    });

    test('compiled images carry 4 rows, the alt text, and the bytes', () {
      final layout = compile(<HudBlock>[imageBlock('pic')]);
      final element = layout.elements.firstWhere(
        (e) => e.kind == LayoutElementKind.image,
      );
      expect(element.rect.rowSpan, 4);
      expect(element.rect.columnSpan, 48);
      expect(element.text, 'Whiteboard sketch');
      expect(element.image!.source.width, 64);
      expect(element.image!.fit, HudImageFit.contain);
    });

    test('bitmaps match the container sizes and are valid 4-bit BMPs', () {
      final layout = compile(<HudBlock>[
        imageBlock('a', fit: HudImageFit.cover),
      ], title: null);
      final plan = planG2Page(layout, pageIndex: 0, profile: rasterProfile)!;
      final bitmaps = buildG2PlanBitmaps(plan);
      expect(bitmaps, hasLength(plan.images.length));
      for (var i = 0; i < bitmaps.length; i++) {
        final meta = G2Bitmap.validateG2Image(bitmaps[i]);
        expect(meta.width, plan.images[i].container.width);
        expect(meta.height, plan.images[i].container.height);
      }
    });

    test('bitmapKey follows the picture content', () {
      GlassDeviceProfile p = rasterProfile;
      String key(Uint8List bytes) => planG2Page(
        compile(<HudBlock>[imageBlock('pic', bytes: bytes)]),
        pageIndex: 0,
        profile: p,
      )!.bitmapKey;
      final a = pngBytes(width: 64, height: 48);
      final b = pngBytes(width: 64, height: 48, channels: 1);
      expect(key(a), key(Uint8List.fromList(a)));
      expect(key(a), isNot(key(b)));
    });
  });

  group('G2 driver with an image page', () {
    late _FakeSink sink;
    late int rasterCalls;
    late G2GlassDriver driver;
    late String leaseId;
    final clock = DateTime.utc(2026, 1, 1);

    setUp(() async {
      sink = _FakeSink();
      rasterCalls = 0;
      driver = G2GlassDriver(
        sink: sink,
        profile: rasterProfile,
        clock: () => clock,
        rasterizePlan: (plan) async {
          rasterCalls += 1;
          return buildG2PlanBitmaps(plan);
        },
      );
      await driver.connect(const GlassTarget(driverId: 'g2'));
      leaseId = (await driver.acquireLease(
        holderId: 'test',
        duration: const Duration(minutes: 1),
      )).lease!.leaseId;
    });

    tearDown(() => driver.dispose());

    test('an image page reaches the sink as a plan, not a text page', () async {
      final layout = compile(<HudBlock>[
        HudTextBlock(elementId: _id('note'), text: 'Latest sketch'),
        imageBlock('pic'),
      ]);
      final result = await driver.renderPage(layout, leaseId: leaseId);
      expect(result.status, GlassOperationStatus.applied);
      expect(sink.pages, isEmpty);
      final (plan, bitmaps) = sink.plans.single;
      expect(plan.images.single.element.elementId, 'pic');
      expect(bitmaps, hasLength(1));
      final meta = G2Bitmap.validateG2Image(bitmaps.single);
      expect(meta.width, plan.images.single.container.width);
      expect(meta.height, plan.images.single.container.height);
    });

    test(
      'text ticks reuse the painted picture instead of decoding again',
      () async {
        final layout = compile(<HudBlock>[
          HudTextBlock(elementId: _id('note'), text: 'tick 0'),
          imageBlock('pic'),
        ]);
        await driver.renderPage(layout, leaseId: leaseId);
        expect(rasterCalls, 1);
        for (var i = 1; i <= 3; i++) {
          final result = await driver.updateText(
            'note',
            'tick $i',
            leaseId: leaseId,
          );
          expect(result.status, GlassOperationStatus.appliedInPlace);
        }
        expect(sink.plans, hasLength(4));
        expect(rasterCalls, 1, reason: 'the picture is painted once');
        expect(
          sink.plans.last.$1.texts.map((t) => t.content).join(),
          contains('tick 3'),
        );
        // The same pixels every time.
        expect(sink.plans.last.$2.single, sink.plans.first.$2.single);
      },
    );

    test('a different picture is painted again', () async {
      await driver.renderPage(
        compile(<HudBlock>[imageBlock('pic')]),
        leaseId: leaseId,
      );
      await driver.renderPage(
        compile(<HudBlock>[
          imageBlock(
            'pic',
            bytes: pngBytes(width: 64, height: 48, channels: 1),
          ),
        ]),
        leaseId: leaseId,
      );
      expect(rasterCalls, 2);
    });

    test('the default isolate rasterizer paints an image page', () async {
      final isolateSink = _FakeSink();
      final isolateDriver = G2GlassDriver(
        sink: isolateSink,
        profile: rasterProfile,
        clock: () => clock,
      );
      await isolateDriver.connect(const GlassTarget(driverId: 'g2'));
      final lease = (await isolateDriver.acquireLease(
        holderId: 'test',
        duration: const Duration(minutes: 1),
      )).lease!;
      await isolateDriver.renderPage(
        compile(<HudBlock>[imageBlock('pic')]),
        leaseId: lease.leaseId,
      );
      final (plan, bitmaps) = isolateSink.plans.single;
      expect(bitmaps, hasLength(plan.images.length));
      await isolateDriver.dispose();
    });
  });
}
